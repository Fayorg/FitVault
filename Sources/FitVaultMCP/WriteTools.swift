import FitVaultCore
import Foundation
import GarminPersonalAPI
import GRDB
import MCP

extension VaultTools {
    func nonNegative(_ value: Double?, _ key: String) throws -> Double? {
        if let value, value < 0 {
            throw ToolError("'\(key)' cannot be negative.")
        }
        return value
    }

    func logMeal(_ arguments: Arguments) async throws -> Value {
        let description = try arguments.requiredString("description")
        let date = (try arguments.date("date", today: today) ?? today).description
        let time = arguments.string("time")
        if let time, time.range(of: #"^\d{1,2}:\d{2}$"#, options: .regularExpression) == nil {
            throw ToolError("'time' must look like 13:30.")
        }
        let meal = arguments.string("meal")
        let kcal = try arguments.int("kcal")
        if let kcal, kcal < 0 {
            throw ToolError("'kcal' cannot be negative.")
        }
        let protein = try nonNegative(arguments.double("protein_g"), "protein_g")
        let carbs = try nonNegative(arguments.double("carbs_g"), "carbs_g")
        let fat = try nonNegative(arguments.double("fat_g"), "fat_g")
        let fiber = try nonNegative(arguments.double("fiber_g"), "fiber_g")
        let now = now
        return try await writer.write { db in
            try db.execute(
                sql: "INSERT INTO meal_log (date, time, meal, description, kcal, protein_g, carbs_g, fat_g, fiber_g, source, created_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, 'claude', ?)",
                arguments: [date, time, meal, description, kcal, protein, carbs, fat, fiber, now]
            )
            return [
                "id": .int(Int(db.lastInsertedRowID)),
                "day_totals": try Output.record(db, "SELECT date, kcal, protein_g, carbs_g, fat_g, manual_entries FROM v_nutrition_daily WHERE date = ?", [date]),
            ]
        }
    }

    func logStrength(_ arguments: Arguments) async throws -> Value {
        let exercise = try arguments.requiredString("exercise")
        let date = (try arguments.date("date", today: today) ?? today).description
        let activityId = try arguments.int("activity_id")
        let notes = arguments.string("notes")
        let sets = try arguments.list("sets").map { set -> (Int, Double, Double?) in
            guard let reps = try set.int("reps"), reps >= 0 else {
                throw ToolError("Every set needs 'reps'.")
            }
            let weight = try nonNegative(set.double("weight_kg"), "weight_kg") ?? 0
            let rpe = try set.double("rpe")
            if let rpe, !(0...10).contains(rpe) {
                throw ToolError("'rpe' must be between 0 and 10.")
            }
            return (reps, weight, rpe)
        }
        guard !sets.isEmpty else {
            throw ToolError("'sets' needs at least one set.")
        }
        let now = now
        return try await writer.write { db in
            var number = try Int.fetchOne(db, sql: "SELECT MAX(set_number) FROM strength_log WHERE date = ? AND exercise = ?", arguments: [date, exercise]) ?? 0
            var ids: [Value] = []
            for (reps, weight, rpe) in sets {
                number += 1
                try db.execute(
                    sql: "INSERT INTO strength_log (date, exercise, set_number, reps, weight_kg, rpe, activity_id, notes, created_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)",
                    arguments: [date, exercise, number, reps, weight, rpe, activityId, notes, now]
                )
                ids.append(.int(Int(db.lastInsertedRowID)))
            }
            return ["ids": .array(ids), "date": .string(date), "exercise": .string(exercise)]
        }
    }

    func setGoal(_ arguments: Arguments) async throws -> Value {
        let kind = try arguments.requiredString("kind").lowercased().replacingOccurrences(of: " ", with: "_")
        let target = try arguments.requiredString("target")
        let start = (try arguments.date("start_date", today: today) ?? today).description
        let deadline = try arguments.date("target_date", today: today)?.description
        let notes = arguments.string("notes")
        let replace = arguments.bool("replace") ?? true
        let now = now
        return try await writer.write { db in
            var retired = 0
            if replace {
                try db.execute(sql: "UPDATE goal SET active = 0 WHERE kind = ? AND active = 1", arguments: [kind])
                retired = db.changesCount
            }
            try db.execute(
                sql: "INSERT INTO goal (kind, target, start_date, target_date, notes, active, created_at) VALUES (?, ?, ?, ?, ?, 1, ?)",
                arguments: [kind, target, start, deadline, notes, now]
            )
            return ["id": .int(Int(db.lastInsertedRowID)), "kind": .string(kind), "retired_goals": .int(retired)]
        }
    }

    func planTraining(_ arguments: Arguments) async throws -> Value {
        let today = today
        let sessions = try arguments.list("sessions").map { session -> (String, String, String?, String?) in
            guard let date = try session.date("date", today: today) else {
                throw ToolError("Every session needs a 'date'.")
            }
            return (date.description, try session.requiredString("title"), session.string("focus"), session.string("details_md"))
        }
        guard !sessions.isEmpty else {
            throw ToolError("'sessions' needs at least one session.")
        }
        let replace = arguments.bool("replace_existing") ?? false
        let now = now
        return try await writer.write { db in
            var removed = 0
            if replace {
                for date in Set(sessions.map(\.0)) {
                    try db.execute(sql: "DELETE FROM training_plan WHERE date = ? AND status = 'planned'", arguments: [date])
                    removed += db.changesCount
                }
            }
            var ids: [Value] = []
            for (date, title, focus, details) in sessions {
                try db.execute(
                    sql: "INSERT INTO training_plan (date, title, focus, details_md, status, created_by, created_at, updated_at) VALUES (?, ?, ?, ?, 'planned', 'claude', ?, ?)",
                    arguments: [date, title, focus, details, now, now]
                )
                ids.append(.int(Int(db.lastInsertedRowID)))
            }
            return ["ids": .array(ids), "replaced": .int(removed)]
        }
    }

    func updateTraining(_ arguments: Arguments) async throws -> Value {
        guard let id = try arguments.int("id") else {
            throw ToolError("'id' is required.")
        }
        var changes: [(String, (any DatabaseValueConvertible)?)] = []
        if let status = arguments.string("status") {
            guard ["planned", "done", "skipped", "moved"].contains(status) else {
                throw ToolError("'status' must be planned, done, skipped or moved.")
            }
            changes.append(("status", status))
        }
        if let notes = arguments.string("status_notes") {
            changes.append(("status_notes", notes))
        }
        if let date = try arguments.date("date", today: today) {
            changes.append(("date", date.description))
        }
        if let title = arguments.string("title") {
            changes.append(("title", title))
        }
        if let details = arguments.string("details_md") {
            changes.append(("details_md", details))
        }
        guard !changes.isEmpty else {
            throw ToolError("Nothing to change.")
        }
        changes.append(("updated_at", now))
        let assignments = changes.map { "\($0.0) = ?" }.joined(separator: ", ")
        let values = StatementArguments(changes.map(\.1) + [id])
        return try await writer.write { db in
            try db.execute(sql: "UPDATE training_plan SET \(assignments) WHERE id = ?", arguments: values)
            guard db.changesCount == 1 else {
                throw ToolError("No training session with id \(id).")
            }
            return try Output.record(db, "SELECT id, date, title, focus, status, status_notes FROM training_plan WHERE id = ?", [id])
        }
    }

    struct PlannedMeal: Sendable {
        let date: String
        let meal: String
        let title: String
        let recipe: String?
        let kcal: Int?
        let protein: Double?
        let carbs: Double?
        let fat: Double?
    }

    func planMeals(_ arguments: Arguments) async throws -> Value {
        let today = today
        let meals = try arguments.list("meals").map { meal -> PlannedMeal in
            guard let date = try meal.date("date", today: today) else {
                throw ToolError("Every meal needs a 'date'.")
            }
            let kcal = try meal.int("kcal")
            if let kcal, kcal < 0 {
                throw ToolError("'kcal' cannot be negative.")
            }
            return PlannedMeal(
                date: date.description,
                meal: try meal.requiredString("meal"),
                title: try meal.requiredString("title"),
                recipe: meal.string("recipe_md"),
                kcal: kcal,
                protein: try nonNegative(meal.double("protein_g"), "protein_g"),
                carbs: try nonNegative(meal.double("carbs_g"), "carbs_g"),
                fat: try nonNegative(meal.double("fat_g"), "fat_g")
            )
        }
        guard !meals.isEmpty else {
            throw ToolError("'meals' needs at least one meal.")
        }
        let replace = arguments.bool("replace_existing") ?? false
        let now = now
        return try await writer.write { db in
            var removed = 0
            if replace {
                for date in Set(meals.map(\.date)) {
                    try db.execute(sql: "DELETE FROM meal_plan WHERE date = ?", arguments: [date])
                    removed += db.changesCount
                }
            }
            var ids: [Value] = []
            for meal in meals {
                try db.execute(
                    sql: "INSERT INTO meal_plan (date, meal, title, recipe_md, kcal, protein_g, carbs_g, fat_g, created_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)",
                    arguments: [meal.date, meal.meal, meal.title, meal.recipe, meal.kcal, meal.protein, meal.carbs, meal.fat, now]
                )
                ids.append(.int(Int(db.lastInsertedRowID)))
            }
            return ["ids": .array(ids), "replaced": .int(removed)]
        }
    }

    func saveGroceryList(_ arguments: Arguments) async throws -> Value {
        let items = try arguments.requiredString("items_md")
        let day = try arguments.date("week_start", today: today) ?? today
        let monday = day.adding(days: -((day.weekday + 5) % 7))
        let now = now
        return try await writer.write { db in
            try db.execute(sql: "INSERT INTO grocery_list (week_start, items_md, created_at) VALUES (?, ?, ?)", arguments: [monday.description, items, now])
            return ["id": .int(Int(db.lastInsertedRowID)), "week_start": .string(monday.description)]
        }
    }

    func addNote(_ arguments: Arguments) async throws -> Value {
        let text = try arguments.requiredString("text")
        let date = (try arguments.date("date", today: today) ?? today).description
        let tags = arguments.string("tags")
        let now = now
        return try await writer.write { db in
            try db.execute(sql: "INSERT INTO note (date, text, tags, created_at) VALUES (?, ?, ?, ?)", arguments: [date, text, tags, now])
            return ["id": .int(Int(db.lastInsertedRowID)), "date": .string(date)]
        }
    }

    func deleteEntry(_ arguments: Arguments) async throws -> Value {
        let table = try arguments.requiredString("table")
        guard ToolCatalog.coachTables.contains(table) else {
            throw ToolError("Only coaching tables can be edited: \(ToolCatalog.coachTables.joined(separator: ", ")).")
        }
        guard let id = try arguments.int("id") else {
            throw ToolError("'id' is required.")
        }
        return try await writer.write { db in
            try db.execute(sql: "DELETE FROM \(table) WHERE id = ?", arguments: [id])
            guard db.changesCount == 1 else {
                throw ToolError("No \(table) row with id \(id).")
            }
            return ["deleted": .object(["table": .string(table), "id": .int(id)])]
        }
    }
}
