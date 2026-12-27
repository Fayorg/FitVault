import FitVaultCore
import Foundation
import GarminPersonalAPI
import GRDB
import MCP

extension VaultTools {
    static let kinds: [String: DataKind] = [
        "read_sleep": .sleep,
        "read_heart_rate": .heartRate,
        "read_stress": .stress,
        "read_steps": .steps,
        "read_weight": .weight,
        "list_activities": .activities,
        "read_activity": .activityDetails,
        "read_strength": .strengthSets,
        "read_food": .food,
        "read_goals": .goals,
        "read_training_plan": .trainingPlan,
        "read_meal_plan": .mealPlan,
        "read_notes": .notes,
        "read_profile": .profile,
    ]

    static let shownLines = 5
    static let shownCharacters = 160

    public func access(to name: String, arguments values: [String: Value]?) async throws -> AccessRequest? {
        let arguments = Arguments(values)
        switch name {
        case "vault_overview", "describe_schema", "weekly_checkin":
            return nil
        case "read_sleep":
            return .read([DataNeed(.sleep, try await sleepRange(arguments))])
        case "read_activity":
            guard let id = try arguments.int("id") else {
                throw ToolError("'id' is required.")
            }
            return try await activityAccess(id, showsLocation: settings().shareLocationWithAI)
        case "read_days":
            let range = try range(of: name, arguments)
            return .read(try comparedKinds(arguments).map { DataNeed($0, range) })
        case "request_access":
            return try requestedAccess(arguments)
        case "run_sql":
            return try queryAccess(arguments)
        case "log_meal", "log_strength", "set_goal", "plan_training", "update_training", "plan_meals", "save_grocery_list", "add_note", "delete_entry":
            return .change(try await change(name, arguments, fingerprint: Self.fingerprint(name, values)))
        default:
            guard let kind = Self.kinds[name] else {
                throw Self.unknown(name)
            }
            return .read([DataNeed(kind, kind.isDated ? .days(try range(of: name, arguments)) : .undated, showsLocation: settings().shareLocationWithAI)])
        }
    }

    static func fingerprint(_ name: String, _ arguments: [String: Value]?) -> String {
        name + Output.json(.object(arguments ?? [:]))
    }

    static func shortened(_ lines: [String]) -> [String] {
        let clean = lines
            .map { $0.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .map { $0.count > shownCharacters ? $0.prefix(shownCharacters - 1) + "…" : $0 }
        guard clean.count > shownLines else {
            return clean
        }
        return clean.prefix(shownLines - 1) + ["and \(clean.count - shownLines + 1) more"]
    }

    private func requestedAccess(_ arguments: Arguments) throws -> AccessRequest {
        guard case .array(let items) = arguments.values["data"], !items.isEmpty, items.allSatisfy({ $0.objectValue != nil }) else {
            throw ToolError(#"'data' is a list like [{"kind": "sleep", "from": "2026-01-25"}, {"kind": "goals"}]."#)
        }
        var needs: [DataNeed] = []
        for item in try arguments.list("data") {
            guard item.string("kind") != DataKind.activityDetails.rawValue else {
                throw ToolError("The user is asked for the details of each activity when you call read_activity.")
            }
            guard let kind = item.string("kind").flatMap(DataKind.init), kind != .everything else {
                throw ToolError("'kind' can be \(ToolCatalog.requestable.joined(separator: ", ")).")
            }
            let need = DataNeed(kind, kind.isDated ? try requestedDays(kind, item) : .undated, showsLocation: settings().shareLocationWithAI)
            if !needs.contains(where: { $0.covers(need) }) {
                needs.removeAll { need.covers($0) }
                needs.append(need)
            }
        }
        return .read(DataKind.allCases.flatMap { kind in needs.filter { $0.kind == kind } })
    }

    private func requestedDays(_ kind: DataKind, _ arguments: Arguments) throws -> DataPeriod {
        let range = switch kind {
        case .trainingPlan: try range(of: "read_training_plan", arguments)
        case .mealPlan: try range(of: "read_meal_plan", arguments)
        default: try period(arguments, defaultDays: 7, maxDays: 3660)
        }
        return .days(range)
    }

    func access(to command: AppCommand) async throws -> AccessRequest? {
        switch command {
        case .status, .sync, .backUp, .backups, .backupPlaces:
            return nil
        case .export(let export):
            let kind: DataKind = export.format == .fit ? .activityDetails : .everything
            let subject = export.format == .fit ? "your activities" : nil
            guard export.format.supportsDateRange, export.format != .summary, let from = export.from else {
                return .read([DataNeed(kind, .any, showsLocation: true)], subject: subject, savedAs: export.format.shortTitle)
            }
            return .read([DataNeed(kind, .days(from, export.to ?? today), showsLocation: true)], subject: subject, savedAs: export.format.shortTitle)
        case .fit(let fit):
            if fit.includesLocation, !settings().shareLocationWithAI {
                throw CommandError(CommandReply.location)
            }
            return try await activityAccess(fit.id, showsLocation: fit.includesLocation)
        }
    }

    private func activityAccess(_ id: Int, showsLocation: Bool) async throws -> AccessRequest {
        let row = try await reader.read { db in
            try Row.fetchOne(db, sql: "SELECT date, name, type_key FROM activity WHERE id = ?", arguments: [id]).map { row in
                (date: row["date"] as String?, name: row["name"] as String? ?? row["type_key"] as String?)
            }
        }
        guard let row, let date = row.date.flatMap(CalendarDate.init) else {
            throw ToolError("No activity with id \(id).")
        }
        let name = Self.shortened([row.name ?? "activity"]).first ?? "activity"
        return .read([DataNeed(.activityDetails, .activity(OneActivity(id: id, name: name, date: date)), showsLocation: showsLocation)])
    }

    private func queryAccess(_ arguments: Arguments) throws -> AccessRequest? {
        let query = try query(arguments)
        let needs = query.needs(showsLocation: settings().shareLocationWithAI)
        return needs.isEmpty ? nil : .read(needs, query: query.sql)
    }

    private func change(_ name: String, _ arguments: Arguments, fingerprint: String) async throws -> DataChange {
        let text = AccessText(today: today)
        let replaces = arguments.bool("replace_existing") ?? false
        func change(_ kind: DataKind, _ title: String, _ lines: [String], deletes: Bool = false) -> DataChange {
            DataChange(kind: kind, deletes: deletes, title: title, lines: Self.shortened(lines), fingerprint: fingerprint)
        }
        switch name {
        case "log_meal":
            let date = try arguments.date("date", today: today) ?? today
            let amounts = [
                try arguments.int("kcal").map { "\($0) kcal" },
                try arguments.double("protein_g").map { "\(Self.number($0)) g protein" },
                try arguments.double("carbs_g").map { "\(Self.number($0)) g carbs" },
                try arguments.double("fat_g").map { "\(Self.number($0)) g fat" },
                try arguments.double("fiber_g").map { "\(Self.number($0)) g fiber" },
            ].compactMap { $0 }.joined(separator: ", ")
            let when = [arguments.string("meal")?.replacingOccurrences(of: "_", with: " "), text.day(date), arguments.string("time")].compactMap { $0 }.joined(separator: ", ")
            return change(.food, "log a meal", [try arguments.requiredString("description"), amounts, when])
        case "log_strength":
            let date = try arguments.date("date", today: today) ?? today
            let sets = try arguments.list("sets").map { set in
                "\(try set.int("reps") ?? 0) × \(Self.number(try set.double("weight_kg") ?? 0)) kg"
            }
            return change(.strengthSets, "log strength sets", [
                "\(try arguments.requiredString("exercise")), \(text.day(date))",
                sets.joined(separator: ", "),
                arguments.string("notes") ?? "",
            ])
        case "set_goal":
            let kind = try arguments.requiredString("kind").lowercased().replacingOccurrences(of: " ", with: "_")
            let deadline = try arguments.date("target_date", today: today).map { " by \(text.day($0))" } ?? ""
            var lines = ["\(kind.replacingOccurrences(of: "_", with: " ")): \(try arguments.requiredString("target"))\(deadline)", arguments.string("notes") ?? ""]
            if arguments.bool("replace") ?? true {
                let old = try await reader.read { try String.fetchAll($0, sql: "SELECT target FROM goal WHERE kind = ? AND active = 1", arguments: [kind]) }
                lines += old.map { "Replaces \($0)" }
            }
            return change(.goals, "set a goal", lines)
        case "plan_training":
            let sessions = try arguments.list("sessions")
            var lines = try sessions.map { "\(try dayText($0, text)): \(try $0.requiredString("title"))" }
            if replaces {
                lines.insert("Deletes what is still planned on these days", at: 0)
            }
            return change(.trainingPlan, sessions.count == 1 ? "plan a training session" : "plan \(sessions.count) training sessions", lines, deletes: replaces)
        case "plan_meals":
            let meals = try arguments.list("meals")
            var lines = try meals.map { "\(try dayText($0, text)), \(try $0.requiredString("meal").replacingOccurrences(of: "_", with: " ")): \(try $0.requiredString("title"))" }
            if replaces {
                lines.insert("Deletes the meals already planned on these days", at: 0)
            }
            return change(.mealPlan, meals.count == 1 ? "plan a meal" : "plan \(meals.count) meals", lines, deletes: replaces)
        case "update_training":
            guard let id = try arguments.int("id") else {
                throw ToolError("'id' is required.")
            }
            let session = try await row("training_plan", id: id, text)
            return change(.trainingPlan, "change a training session", [
                session,
                arguments.string("status").map { "Status: \($0)" } ?? "",
                arguments.string("status_notes") ?? "",
                try arguments.date("date", today: today).map { "New day: \(text.day($0))" } ?? "",
                arguments.string("title").map { "New title: \($0)" } ?? "",
                arguments.string("details_md").map { "New details: \($0)" } ?? "",
            ])
        case "save_grocery_list":
            let day = try arguments.date("week_start", today: today) ?? today
            let items = try arguments.requiredString("items_md").split(whereSeparator: \.isNewline).map(String.init)
            return change(.mealPlan, "save a grocery list", ["Week of \(text.calendarDay(day.monday))"] + items)
        case "add_note":
            let date = try arguments.date("date", today: today) ?? today
            return change(.notes, "add a note", [try arguments.requiredString("text"), text.day(date)])
        case "delete_entry":
            let table = try arguments.requiredString("table")
            guard let entry = Self.entries[table] else {
                throw Self.notDeletable
            }
            guard let id = try arguments.int("id") else {
                throw ToolError("'id' is required.")
            }
            return change(entry.kind, "delete \(entry.name)", [try await row(table, id: id, text)], deletes: true)
        default:
            throw Self.unknown(name)
        }
    }

    static let notDeletable = ToolError("Only your own entries can be deleted: \(ToolCatalog.coachTables.joined(separator: ", ")).")

    static let entries: [String: (kind: DataKind, name: String, date: String, label: String)] = [
        "goal": (.goals, "a goal", "start_date", "REPLACE(kind, '_', ' ') || ': ' || target"),
        "training_plan": (.trainingPlan, "a training session", "date", "title"),
        "meal_plan": (.mealPlan, "a planned meal", "date", "title"),
        "grocery_list": (.mealPlan, "a grocery list", "week_start", "items_md"),
        "note": (.notes, "a note", "date", "text"),
        "meal_log": (.food, "a logged meal", "date", "description"),
        "strength_log": (.strengthSets, "a strength set", "date", "exercise || ', ' || reps || ' × ' || weight_kg || ' kg'"),
    ]

    private func row(_ table: String, id: Int, _ text: AccessText) async throws -> String {
        guard let entry = Self.entries[table] else {
            throw ToolError("Unknown table '\(table)'.")
        }
        let found = try await reader.read { db in
            try Row.fetchOne(db, sql: "SELECT \(entry.date) AS day, \(entry.label) AS label FROM \(table) WHERE id = ?", arguments: [id]).map { row in
                (day: row["day"] as String?, label: row["label"] as String?)
            }
        }
        guard let found else {
            throw ToolError(table == "training_plan" ? "No training session with id \(id)." : "No \(table) row with id \(id).")
        }
        let day = found.day.flatMap(CalendarDate.init).map { "\(text.day($0)): " } ?? ""
        return day + (found.label ?? "")
    }

    private func dayText(_ item: Arguments, _ text: AccessText) throws -> String {
        guard let date = try item.date("date", today: today) else {
            throw ToolError("Every item needs a 'date'.")
        }
        return text.day(date)
    }

    static func number(_ value: Double) -> String {
        value.rounded() == value ? String(Int(value)) : String((value * 10).rounded() / 10)
    }
}

extension DataNeed {
    init(_ kind: DataKind, _ range: DayRange) {
        self.init(kind, .days(range))
    }
}

extension DataPeriod {
    static func days(_ range: DayRange) -> DataPeriod {
        .days(range.first, range.last)
    }
}

extension ExportFormat {
    var shortTitle: String {
        switch self {
        case .csv: return "CSV files"
        case .json: return "a JSON file"
        case .raw: return "raw JSON files"
        case .sqlite: return "a SQLite file"
        case .fit: return "FIT files"
        case .summary: return "a summary"
        }
    }
}
