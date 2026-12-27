import FitVaultCore
import Foundation
import GarminPersonalAPI
import GRDB
import MCP

extension VaultTools {
    static let currentPlans = (before: 14, after: 21)
    static let shownLines = 5
    static let shownCharacters = 160

    public func access(to name: String, arguments values: [String: Value]?) async throws -> AccessRequest? {
        let arguments = Arguments(values)
        switch name {
        case "vault_overview", "describe_schema", "weekly_checkin":
            return nil
        case "daily_metrics":
            return try .read(needs([.sleep, .health, .weight, .activities, .food], period(arguments, defaultDays: 14, maxDays: 366)))
        case "weekly_summary":
            let weeks = min(max(try arguments.int("weeks") ?? 12, 1), 260)
            let end = try arguments.date("to", today: today) ?? today
            let start = end.adding(days: -7 * (weeks - 1) - (end.weekday + 5) % 7)
            return .read(needs([.sleep, .health, .weight, .activities, .strength, .food], (start.description, end.description)))
        case "weight_trend":
            return try .read(needs([.weight], period(arguments, defaultDays: 180, maxDays: 3660)))
        case "list_activities":
            return try .read(needs([.activities], period(arguments, defaultDays: 30, maxDays: 36600)))
        case "activity_detail", "activity_fit":
            guard let id = try arguments.int("id") else {
                throw ToolError("'id' is required.")
            }
            return try await activityAccess(id)
        case "sleep":
            return try .read(needs([.sleep], period(arguments, defaultDays: 30, maxDays: 366)))
        case "sleep_stages":
            return try await sleepStagesAccess(arguments)
        case "recovery":
            return try .read(needs([.sleep, .health], period(arguments, defaultDays: 14, maxDays: 366)))
        case "training_plan":
            let from = try arguments.date("from", today: today) ?? today.adding(days: -7)
            let to = try arguments.date("to", today: today) ?? today.adding(days: 14)
            guard from <= to else {
                throw ToolError("'from' must be on or before 'to'.")
            }
            let isCurrent = from >= today.adding(days: -Self.currentPlans.before) && to <= today.adding(days: Self.currentPlans.after)
            return .read([DataNeed(.plans, isCurrent ? .current : .days(from, to))])
        case "nutrition_log":
            return try .read(needs([.food], period(arguments, defaultDays: 7, maxDays: 366)))
        case "strength_log":
            return try .read(needs([.strength], period(arguments, defaultDays: 90, maxDays: 3660)))
        case "coaching_context":
            return .read([DataNeed(.plans, .current), DataNeed(.weight, .current), DataNeed(.profile, .current)])
        case "request_access":
            return try requestedAccess(arguments)
        case "run_sql":
            return try await queryAccess(arguments)
        case "log_meal", "log_strength", "set_goal", "plan_training", "update_training", "plan_meals", "save_grocery_list", "add_note", "delete_entry":
            let (title, lines) = try await change(name, arguments)
            return .change(DataChange(title: title, lines: Self.shortened(lines), fingerprint: Self.fingerprint(name, values)))
        default:
            throw ToolError("Unknown tool '\(name)'.")
        }
    }

    public func access(toResource uri: String) -> AccessRequest? {
        guard uri == "fitvault://profile" else {
            return nil
        }
        return .read([DataNeed(.plans, .current), DataNeed(.weight, .current), DataNeed(.profile, .current)])
    }

    func extras(of name: String, arguments values: [String: Value]?) -> [(need: DataNeed, keys: [String])] {
        switch name {
        case "vault_overview":
            return [(DataNeed(.plans, .current), ["active_goals"]), (DataNeed(.profile, .current), ["profile"])]
        case "weight_trend":
            return [(DataNeed(.plans, .current), ["goals"])]
        case "nutrition_log":
            return [(DataNeed(.plans, .current), ["targets"])]
        case "log_meal":
            let day = (try? Arguments(values).date("date", today: today)) ?? today
            return [(DataNeed(.food, .days(day, day)), ["day_totals"])]
        case "update_training":
            return [(DataNeed(.plans, .current), ["focus", "status_notes", "title"])]
        default:
            return []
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

    private func needs(_ kinds: [DataKind], _ range: (from: String, to: String)) -> [DataNeed] {
        let from = CalendarDate(range.from) ?? today
        let to = CalendarDate(range.to) ?? today
        return kinds.map { DataNeed($0, .days(from, to)) }
    }

    private func requestedAccess(_ arguments: Arguments) throws -> AccessRequest {
        let names = try arguments.strings("data")
        let kinds = try names.map { name -> DataKind in
            guard let kind = DataKind(rawValue: name), kind != .everything else {
                throw ToolError("'data' can list \(ToolCatalog.requestable.joined(separator: ", ")).")
            }
            return kind
        }
        guard !kinds.isEmpty else {
            throw ToolError("'data' needs at least one kind of data.")
        }
        let range = try period(arguments, defaultDays: 14, maxDays: 3660)
        return .read(DataKind.allCases.filter(kinds.contains).map { kind in
            [.plans, .profile].contains(kind) ? DataNeed(kind, .current) : needs([kind], range)[0]
        })
    }

    func access(to command: AppCommand) async throws -> AccessRequest? {
        switch command {
        case .status, .sync, .backUp, .backups, .backupPlaces:
            return nil
        case .export(let export):
            let kind: DataKind = export.format == .fit ? .activities : .everything
            guard export.format.supportsDateRange, export.format != .summary, let from = export.from else {
                return .read([DataNeed(kind, .any)], savedAs: export.format.shortTitle)
            }
            return .read([DataNeed(kind, .days(from, export.to ?? today))], savedAs: export.format.shortTitle)
        case .fit(let fit):
            if fit.includesLocation, !settings().shareLocationWithAI {
                throw CommandError(CommandReply.location)
            }
            return try await activityAccess(fit.id)
        }
    }

    private func activityAccess(_ id: Int) async throws -> AccessRequest {
        let row = try await reader.read { db in
            try Row.fetchOne(db, sql: "SELECT date, name, type_key FROM activity WHERE id = ?", arguments: [id]).map { row in
                (date: row["date"] as String?, name: row["name"] as String? ?? row["type_key"] as String?)
            }
        }
        guard let row, let date = row.date.flatMap(CalendarDate.init) else {
            throw ToolError("No activity with id \(id).")
        }
        let name = Self.shortened([row.name ?? "activity"]).first ?? "activity"
        return .read([DataNeed(.activities, .days(date, date))], subject: "“\(name)” from \(AccessText(today: today).day(date))")
    }

    private func sleepStagesAccess(_ arguments: Arguments) async throws -> AccessRequest? {
        if let night = try arguments.date("date", today: today) {
            return .read([DataNeed(.sleep, .days(night, night))])
        }
        if arguments.string("from") != nil || arguments.string("to") != nil {
            return try .read(needs([.sleep], period(arguments, defaultDays: 7, maxDays: Self.maxTimelineNights)))
        }
        let latest = try await reader.read { try String.fetchOne($0, sql: "SELECT MAX(date) FROM sleep") }
        return latest.flatMap(CalendarDate.init).map { .read([DataNeed(.sleep, .days($0, $0))]) }
    }

    private func queryAccess(_ arguments: Arguments) async throws -> AccessRequest? {
        let sql = try checkedSQL(arguments)
        let kinds = try await reader.read { db in
            QueryTables.kinds(of: try db.makeStatement(sql: sql))
        }
        guard !kinds.isEmpty else {
            return nil
        }
        return .read(kinds.map { DataNeed($0, .any) }, query: sql)
    }

    private func change(_ name: String, _ arguments: Arguments) async throws -> (String, [String]) {
        let text = AccessText(today: today)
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
            return ("log a meal", [try arguments.requiredString("description"), amounts, when])
        case "log_strength":
            let date = try arguments.date("date", today: today) ?? today
            let sets = try arguments.list("sets").map { set in
                "\(try set.int("reps") ?? 0) × \(Self.number(try set.double("weight_kg") ?? 0)) kg"
            }
            return ("log strength sets", [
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
            return ("set a goal", lines)
        case "plan_training":
            let sessions = try arguments.list("sessions")
            var lines = try sessions.map { "\(try dayText($0, text)): \(try $0.requiredString("title"))" }
            if arguments.bool("replace_existing") ?? false {
                lines.insert("Deletes what is still planned on these days", at: 0)
            }
            return (sessions.count == 1 ? "plan a training session" : "plan \(sessions.count) training sessions", lines)
        case "plan_meals":
            let meals = try arguments.list("meals")
            var lines = try meals.map { "\(try dayText($0, text)): \(try $0.requiredString("title"))" }
            if arguments.bool("replace_existing") ?? false {
                lines.insert("Deletes the meals already planned on these days", at: 0)
            }
            return (meals.count == 1 ? "plan a meal" : "plan \(meals.count) meals", lines)
        case "update_training":
            guard let id = try arguments.int("id") else {
                throw ToolError("'id' is required.")
            }
            let session = try await row("training_plan", id: id, text)
            return ("change a training session", [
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
            return ("save a grocery list", ["Week of \(text.calendarDay(day.adding(days: -((day.weekday + 5) % 7))))"] + items)
        case "add_note":
            let date = try arguments.date("date", today: today) ?? today
            return ("add a note", [try arguments.requiredString("text"), text.day(date)])
        case "delete_entry":
            let table = try arguments.requiredString("table")
            guard let entry = Self.entries[table] else {
                throw ToolError("Only coaching tables can be edited: \(ToolCatalog.coachTables.joined(separator: ", ")).")
            }
            guard let id = try arguments.int("id") else {
                throw ToolError("'id' is required.")
            }
            return ("delete \(entry.name)", [try await row(table, id: id, text)])
        default:
            throw ToolError("Unknown tool '\(name)'.")
        }
    }

    static let entries: [String: (name: String, date: String, label: String)] = [
        "goal": ("a goal", "start_date", "REPLACE(kind, '_', ' ') || ': ' || target"),
        "training_plan": ("a training session", "date", "title"),
        "meal_plan": ("a planned meal", "date", "title"),
        "grocery_list": ("a grocery list", "week_start", "items_md"),
        "note": ("a note", "date", "text"),
        "meal_log": ("a logged meal", "date", "description"),
        "strength_log": ("a strength set", "date", "exercise || ', ' || reps || ' × ' || weight_kg || ' kg'"),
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
