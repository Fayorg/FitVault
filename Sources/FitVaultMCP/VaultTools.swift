import FitVaultCore
import Foundation
import GarminPersonalAPI
import GRDB
import MCP

public struct VaultTools: Sendable {
    let reader: any DatabaseReader
    let writer: any DatabaseWriter
    let timeZone: TimeZone
    let clock: @Sendable () -> Date
    let sqlTimeout: TimeInterval
    let activities: ActivityFiles?
    let settings: @Sendable () -> Settings
    let locationSharing: LocationSharing

    public init(
        reader: any DatabaseReader,
        writer: any DatabaseWriter,
        timeZone: TimeZone = .current,
        sqlTimeout: TimeInterval = 5,
        activities: ActivityFiles? = nil,
        locationSharing: LocationSharing = LocationSharing(),
        settings: @escaping @Sendable () -> Settings = { Settings() },
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.reader = reader
        self.writer = writer
        self.timeZone = timeZone
        self.sqlTimeout = sqlTimeout
        self.activities = activities
        self.locationSharing = locationSharing
        self.settings = settings
        self.clock = clock
    }

    public static func open(vault: Vault) throws -> VaultTools {
        let database = try vault.openDatabase()
        let sharing = LocationSharing()
        let reader = try vault.openReadOnlyDatabase { db in
            try LocationPrivacy.install(db, sharing: sharing)
        }
        return VaultTools(
            reader: reader,
            writer: database.writer,
            activities: vault.activityFiles,
            locationSharing: sharing,
            settings: { (try? vault.loadSettings()) ?? Settings() }
        )
    }

    public var today: CalendarDate {
        CalendarDate(clock(), in: timeZone)
    }

    var now: String {
        Timestamp.iso(clock())
    }

    public var tools: [Tool] {
        ToolCatalog.all
    }

    public func call(_ name: String, arguments: [String: Value]?) async -> CallTool.Result {
        await answer(name, arguments: arguments).result
    }

    func answer(_ name: String, arguments: [String: Value]?, withholding keys: [String] = []) async -> ToolAnswer {
        await ToolAnswer.catching {
            applySettings()
            var value = try await dispatch(name, Arguments(arguments))
            if case .object(var object) = value, !keys.isEmpty {
                keys.forEach { object[$0] = nil }
                object["not_shared"] = .string("Left out: \(keys.joined(separator: ", ")). The user wasn't asked about this and no question is open. Call request_access if you need it.")
                value = .object(object)
            }
            return Output.json(value)
        }
    }

    func applySettings() {
        locationSharing.isOn = settings().shareLocationWithAI
    }

    func dispatch(_ name: String, _ arguments: Arguments) async throws -> Value {
        switch name {
        case "vault_overview": return try await overview()
        case "daily_metrics": return try await dailyMetrics(arguments)
        case "weekly_summary": return try await weeklySummary(arguments)
        case "weight_trend": return try await weightTrend(arguments)
        case "list_activities": return try await listActivities(arguments)
        case "activity_detail": return try await activityDetail(arguments)
        case "activity_fit": return try await activityFIT(arguments)
        case "sleep": return try await sleep(arguments)
        case "sleep_stages": return try await sleepStages(arguments)
        case "recovery": return try await recovery(arguments)
        case "training_plan": return try await trainingPlan(arguments)
        case "nutrition_log": return try await nutritionLog(arguments)
        case "strength_log": return try await strengthLog(arguments)
        case "coaching_context": return try await coachingContext()
        case "weekly_checkin": return try weeklyCheckin(arguments)
        case "describe_schema": return try await describeSchema()
        case "run_sql": return try await runSQL(arguments)
        case "request_access": return ["allowed": true]
        case "log_meal": return try await logMeal(arguments)
        case "log_strength": return try await logStrength(arguments)
        case "set_goal": return try await setGoal(arguments)
        case "plan_training": return try await planTraining(arguments)
        case "update_training": return try await updateTraining(arguments)
        case "plan_meals": return try await planMeals(arguments)
        case "save_grocery_list": return try await saveGroceryList(arguments)
        case "add_note": return try await addNote(arguments)
        case "delete_entry": return try await deleteEntry(arguments)
        default: throw ToolError("Unknown tool '\(name)'.")
        }
    }

    func period(_ arguments: Arguments, defaultDays: Int, maxDays: Int) throws -> (from: String, to: String) {
        let end = try arguments.date("to", today: today) ?? today
        let start = try arguments.date("from", today: today) ?? end.adding(days: -(defaultDays - 1))
        guard start <= end else {
            throw ToolError("'from' must be on or before 'to'.")
        }
        guard (start...end).dayCount <= maxDays else {
            throw ToolError("Ask for at most \(maxDays) days at a time.")
        }
        return (start.description, end.description)
    }

    func withTimeout(_ seconds: TimeInterval, _ body: @escaping @Sendable () async throws -> Value) async throws -> Value {
        try await withThrowingTaskGroup(of: Value?.self) { group in
            group.addTask {
                try await body()
            }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                return nil
            }
            defer { group.cancelAll() }
            guard let first = try await group.next(), let value = first else {
                throw ToolError("The query ran longer than \(Int(seconds)) seconds and was stopped. Narrow it down or add a LIMIT.")
            }
            return value
        }
    }

    func weeklyCheckin(_ arguments: Arguments) throws -> Value {
        let start = try Prompts.weekStart(try arguments.date("week_start", today: today)?.description, today: today)
        return .object([
            "week_start": .string(start.description),
            "week_end": .string(start.adding(days: 6).description),
            "instructions": .string(Prompts.weeklyCheckin(start: start)),
        ])
    }

    public func resource(_ uri: String) async throws -> String {
        switch uri {
        case "fitvault://schema":
            return Output.json(try await describeSchema())
        case "fitvault://profile":
            return Output.json(try await profileResource())
        default:
            throw MCPError.invalidParams("Unknown resource '\(uri)'.")
        }
    }

    func limit(_ arguments: Arguments, default value: Int, max: Int) throws -> Int {
        let requested = try arguments.int("limit") ?? value
        guard requested > 0 else {
            throw ToolError("'limit' must be positive.")
        }
        return min(requested, max)
    }
}
