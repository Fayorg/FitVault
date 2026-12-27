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

    func answer(_ name: String, arguments: [String: Value]?) async -> ToolAnswer {
        await ToolAnswer.catching {
            applySettings()
            return Output.json(try await dispatch(name, Arguments(arguments)))
        }
    }

    func applySettings() {
        locationSharing.isOn = settings().shareLocationWithAI
    }

    func dispatch(_ name: String, _ arguments: Arguments) async throws -> Value {
        switch name {
        case "vault_overview": return try await overview()
        case "read_sleep": return try await readSleep(arguments)
        case "read_heart_rate": return try await readHeartRate(arguments)
        case "read_stress": return try await readStress(arguments)
        case "read_steps": return try await readSteps(arguments)
        case "read_weight": return try await readWeight(arguments)
        case "list_activities": return try await listActivities(arguments)
        case "read_activity": return try await readActivity(arguments)
        case "read_strength": return try await readStrength(arguments)
        case "read_food": return try await readFood(arguments)
        case "read_goals": return try await readGoals(arguments)
        case "read_training_plan": return try await readTrainingPlan(arguments)
        case "read_meal_plan": return try await readMealPlan(arguments)
        case "read_notes": return try await readNotes(arguments)
        case "read_profile": return try await readProfile()
        case "read_days": return try await readDays(arguments)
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
        default: throw Self.unknown(name)
        }
    }

    static func unknown(_ name: String) -> ToolError {
        ToolError("Unknown tool '\(name)'. FitVault's tools change with updates. If yours are from an older version, ask the user to restart this app, then use the new ones.")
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
            "instructions": .string(Prompts.weeklyCheckin(start: start, today: today)),
        ])
    }

    public func resource(_ uri: String) async throws -> String {
        switch uri {
        case "fitvault://schema":
            return Output.json(try await describeSchema())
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
