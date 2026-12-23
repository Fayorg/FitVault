import Foundation
import GarminConnectWeb
import GarminPersonalAPI
import GRDB

public struct SyncSources: Sendable {
    public var sources: [DataSourceKind: any GarminDataSource]
    public var unavailable: [DataSourceKind: String]

    public init(sources: [DataSourceKind: any GarminDataSource], unavailable: [DataSourceKind: String] = [:]) {
        self.sources = sources
        self.unavailable = unavailable
    }
}

public struct Vault: Sendable {
    public static let version = "0.4.0"

    public let paths: Paths
    public let connectWebStore: any ConnectWebSessionStore
    public let connectWebTransport: any HTTPTransport

    public init(
        paths: Paths = .default,
        connectWebStore: any ConnectWebSessionStore = KeychainConnectWebSessionStore(),
        connectWebTransport: any HTTPTransport = URLSessionTransport()
    ) {
        self.paths = paths
        self.connectWebStore = connectWebStore
        self.connectWebTransport = connectWebTransport
    }

    public func loadSettings() throws -> Settings {
        try Settings.load(from: paths.settings)
    }

    public func save(_ settings: Settings) throws {
        try paths.prepare()
        try settings.save(to: paths.settings)
    }

    @discardableResult
    public func updateSettings(_ change: (inout Settings) throws -> Void) throws -> Settings {
        var settings = try loadSettings()
        try change(&settings)
        try save(settings)
        return settings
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

    public func makeEngine(database: AppDatabase, sources: SyncSources, settings: Settings) -> SyncEngine {
        SyncEngine(database: database, sources: sources.sources, unavailable: sources.unavailable, paths: paths, settings: settings)
    }

    public func makeConnectWebClient(settings: Settings) -> ConnectWebClient {
        var configuration = ConnectWebConfiguration()
        configuration.minRequestInterval = settings.connectWebPace
        return ConnectWebClient(store: connectWebStore, configuration: configuration, transport: connectWebTransport)
    }

    public func makeSources(
        settings: Settings,
        keyResolver: APIKeyResolver = APIKeyResolver(),
        metricsHandler: (@Sendable (RequestMetrics) -> Void)? = nil,
        now: Date = Date()
    ) async -> SyncSources {
        var result = SyncSources(sources: [.personalAPI: makeClient(settings: settings, keyResolver: keyResolver, metricsHandler: metricsHandler)])
        guard settings.connectWebEnabled else {
            result.unavailable[.connectWeb] = ConnectWebState.offReason
            return result
        }
        let state = await ConnectWebAccount(vault: self).state(settings: settings, now: now)
        if let reason = state.syncUnavailableReason {
            result.unavailable[.connectWeb] = reason
        } else {
            result.sources[.connectWeb] = makeConnectWebClient(settings: settings)
        }
        return result
    }

    public func personalAPIDisplayName() -> String? {
        guard FileManager.default.fileExists(atPath: paths.database.path), let reader = try? openReadOnlyDatabase() else {
            return nil
        }
        let name = try? reader.read { db in
            try String.fetchOne(
                db,
                sql: "SELECT json_extract(CAST(body AS TEXT), '$.displayName') FROM raw_payload WHERE dataset = 'profile' ORDER BY fetched_at DESC LIMIT 1"
            )
        }
        return name ?? nil
    }

    public func dailySteps(on day: CalendarDate) -> Int? {
        guard FileManager.default.fileExists(atPath: paths.database.path), let reader = try? openReadOnlyDatabase() else {
            return nil
        }
        let steps = try? reader.read { db in
            try Int.fetchOne(db, sql: "SELECT steps FROM daily_summary WHERE date = ?", arguments: [day.description])
        }
        return steps ?? nil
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
        "daily_summary", "sleep", "hrv", "weight", "vo2max", "heart_rate_daily", "steps_interval",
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
