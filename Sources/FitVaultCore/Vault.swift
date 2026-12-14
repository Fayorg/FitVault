import Foundation
import GarminPersonalAPI
import GRDB

public struct Vault: Sendable {
    public static let version = "0.1.0"

    public let paths: Paths

    public init(paths: Paths = .default) {
        self.paths = paths
    }

    public func loadSettings() throws -> Settings {
        try Settings.load(from: paths.settings)
    }

    public func save(_ settings: Settings) throws {
        try paths.prepare()
        try settings.save(to: paths.settings)
    }

    public func openDatabase() throws -> AppDatabase {
        try paths.prepare()
        return try AppDatabase.open(at: paths.database)
    }

    public func openReadOnlyDatabase(prepare: (@Sendable (Database) throws -> Void)? = nil) throws -> any DatabaseReader {
        try AppDatabase.openReadOnly(at: paths.database, prepare: prepare)
    }

    public func makeClient(
        settings: Settings,
        keyResolver: APIKeyResolver = APIKeyResolver(),
        metricsHandler: (@Sendable (RequestMetrics) -> Void)? = nil
    ) -> GarminPersonalAPIClient {
        let configuration = GarminPersonalAPIClient.Configuration(
            minRequestInterval: settings.requestInterval,
            userAgent: "FitVault/\(Vault.version) swift-garmin-personal-api/\(GarminPersonalAPIClient.version)",
            metricsHandler: metricsHandler
        )
        return GarminPersonalAPIClient(
            apiKeyProvider: keyResolver.provider,
            configuration: configuration,
            tokenStore: FileTokenStore(url: paths.tokenCache)
        )
    }

    public func makeEngine(database: AppDatabase, source: any GarminDataSource, settings: Settings) -> SyncEngine {
        SyncEngine(database: database, source: source, paths: paths, settings: settings)
    }

    @discardableResult
    public func applyHistory(_ choice: HistoryChoice, customStart: CalendarDate? = nil, today: CalendarDate = .today()) async throws -> Settings {
        var settings = try loadSettings()
        let previous = settings.historyStart
        settings.setHistory(choice, customStart: customStart, today: today)
        try save(settings)
        if let previous, let start = settings.historyStart, start < previous {
            let database = try openDatabase()
            try await database.writer.write { db in
                try db.execute(sql: "UPDATE sync_state SET backfill_done = 0")
            }
        }
        return settings
    }
}

public struct VaultStatus: Sendable {
    public struct Table: Sendable {
        public let name: String
        public let rows: Int
    }

    public struct LastRun: Sendable {
        public let startedAt: String
        public let finishedAt: String?
        public let mode: String
        public let requests: Int
        public let records: Int
        public let outcome: String?
    }

    public let states: [String: SyncState]
    public let tables: [Table]
    public let rawPayloads: Int
    public let activityFiles: Int
    public let lastRun: LastRun?

    public static let summaryTables = [
        "daily_summary", "sleep", "hrv", "weight", "vo2max", "heart_rate_daily",
        "activity", "exercise_set", "workout_step", "nutrition_daily", "profile",
        "meal_log", "strength_log", "goal", "training_plan",
    ]

    public var dataStart: CalendarDate? {
        states.values.compactMap(\.dataFloor).min()
    }

    public func historyComplete(_ settings: Settings) -> Bool {
        Dataset.allCases.allSatisfy { dataset in
            guard settings.isEnabled(dataset), dataset.kind != .reference, dataset.source == .personalAPI else {
                return true
            }
            return states[dataset.rawValue]?.backfillDone == true
        }
    }

    public static func load(_ db: Database) throws -> VaultStatus {
        var tables: [Table] = []
        for name in summaryTables {
            let rows = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \(name)") ?? 0
            tables.append(Table(name: name, rows: rows))
        }
        let lastRun = try Row.fetchOne(db, sql: "SELECT * FROM sync_run ORDER BY id DESC LIMIT 1").map { row in
            LastRun(
                startedAt: row["started_at"],
                finishedAt: row["finished_at"],
                mode: row["mode"],
                requests: row["requests"] ?? 0,
                records: row["records"] ?? 0,
                outcome: row["outcome"]
            )
        }
        return VaultStatus(
            states: try SyncState.all(db),
            tables: tables,
            rawPayloads: try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM raw_payload") ?? 0,
            activityFiles: try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM activity_file") ?? 0,
            lastRun: lastRun
        )
    }
}
