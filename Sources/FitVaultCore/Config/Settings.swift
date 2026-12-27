import Foundation
import GarminPersonalAPI

public enum HistoryChoice: String, Codable, Sendable, CaseIterable {
    case sixMonths = "6m"
    case oneYear = "1y"
    case twoYears = "2y"
    case threeYears = "3y"
    case fiveYears = "5y"
    case everything = "all"
    case custom

    public static let everythingFloor = CalendarDate(year: 2006, month: 1, day: 1)!

    public var title: String {
        switch self {
        case .sixMonths: return "Last 6 months"
        case .oneYear: return "Last year"
        case .twoYears: return "Last 2 years"
        case .threeYears: return "Last 3 years"
        case .fiveYears: return "Last 5 years"
        case .everything: return "Everything Garmin has"
        case .custom: return "From a specific date"
        }
    }

    public func startDate(today: CalendarDate) -> CalendarDate? {
        switch self {
        case .sixMonths: return today.adding(days: -182)
        case .oneYear: return today.adding(days: -365)
        case .twoYears: return today.adding(days: -730)
        case .threeYears: return today.adding(days: -1095)
        case .fiveYears: return today.adding(days: -1826)
        case .everything: return Self.everythingFloor
        case .custom: return nil
        }
    }
}

public enum AnswerPeriod: String, Codable, Sendable, CaseIterable {
    case everyTime = "always"
    case tenMinutes = "10m"
    case thirtyMinutes = "30m"
    case oneHour = "1h"
    case fourHours = "4h"
    case oneDay = "1d"

    public var title: String {
        switch self {
        case .everyTime: return "Always ask"
        case .tenMinutes: return "10 minutes"
        case .thirtyMinutes: return "30 minutes"
        case .oneHour: return "1 hour"
        case .fourHours: return "4 hours"
        case .oneDay: return "1 day"
        }
    }

    public var seconds: TimeInterval {
        switch self {
        case .everyTime: return 0
        case .tenMinutes: return 600
        case .thirtyMinutes: return 1800
        case .oneHour: return 3600
        case .fourHours: return 14400
        case .oneDay: return 86400
        }
    }
}

public struct AIPermission: Codable, Sendable, Hashable, Identifiable {
    public var client: String
    public var name: String
    public var reads: [String]
    public var changes: [String]

    public init(client: String, name: String, reads: [String] = [], changes: [String] = []) {
        self.client = client
        self.name = name
        self.reads = reads
        self.changes = changes
    }

    public var id: String { client }
}

public struct Settings: Codable, Sendable, Hashable {
    public var historyChoice: HistoryChoice?
    public var historyStart: CalendarDate?
    public var syncIntervalHours: Int
    public var datasetOverrides: [String: Bool]
    public var requestInterval: Double
    public var downloadActivityFiles: Bool
    public var backupPlaces: [BackupPlace]
    public var backupEncryption: BackupKeyHeader?
    public var recoveryWordsSavedAt: Date?
    public var vaultID: String?
    public var backupDailyRetention: Int
    public var backupWeeklyRetention: Int
    public var apiKeyExpiry: CalendarDate?
    public var shareLocationWithAI: Bool
    public var askBeforeAI: Bool
    public var aiAnswerPeriod: AnswerPeriod
    public var aiPermissions: [AIPermission]
    public var aiAskingSince: Date?
    public var confirmsAllow: Bool
    public var connectWebEnabled: Bool
    public var connectWebRequestInterval: Double
    public var connectWebRestoreArchived: Bool
    public var connectWebRestoresPerDay: Int
    public var watchConnection: Bool
    public var watchIdentifier: String?
    public var watchName: String?
    public var watchPairing: Bool
    public var watchStaysConnected: Bool
    public var watchCheckSeconds: Int
    public var watchPauseMinutes: Int

    public init(
        historyChoice: HistoryChoice? = nil,
        historyStart: CalendarDate? = nil,
        syncIntervalHours: Int = 3,
        datasetOverrides: [String: Bool] = [:],
        requestInterval: Double = 1,
        downloadActivityFiles: Bool = true,
        backupPlaces: [BackupPlace] = [.thisMac],
        backupEncryption: BackupKeyHeader? = nil,
        recoveryWordsSavedAt: Date? = nil,
        vaultID: String? = nil,
        backupDailyRetention: Int = 14,
        backupWeeklyRetention: Int = 8,
        apiKeyExpiry: CalendarDate? = nil,
        shareLocationWithAI: Bool = false,
        askBeforeAI: Bool = true,
        aiAnswerPeriod: AnswerPeriod = .tenMinutes,
        aiPermissions: [AIPermission] = [],
        aiAskingSince: Date? = nil,
        confirmsAllow: Bool = false,
        connectWebEnabled: Bool = false,
        connectWebRequestInterval: Double = 1,
        connectWebRestoreArchived: Bool = true,
        connectWebRestoresPerDay: Int = 20,
        watchConnection: Bool = false,
        watchIdentifier: String? = nil,
        watchName: String? = nil,
        watchPairing: Bool = false,
        watchStaysConnected: Bool = false,
        watchCheckSeconds: Int = 30,
        watchPauseMinutes: Int = 5
    ) {
        self.historyChoice = historyChoice
        self.historyStart = historyStart
        self.syncIntervalHours = syncIntervalHours
        self.datasetOverrides = datasetOverrides
        self.requestInterval = requestInterval
        self.downloadActivityFiles = downloadActivityFiles
        self.backupPlaces = backupPlaces
        self.backupEncryption = backupEncryption
        self.recoveryWordsSavedAt = recoveryWordsSavedAt
        self.vaultID = vaultID
        self.backupDailyRetention = backupDailyRetention
        self.backupWeeklyRetention = backupWeeklyRetention
        self.apiKeyExpiry = apiKeyExpiry
        self.shareLocationWithAI = shareLocationWithAI
        self.askBeforeAI = askBeforeAI
        self.aiAnswerPeriod = aiAnswerPeriod
        self.aiPermissions = aiPermissions
        self.aiAskingSince = aiAskingSince
        self.confirmsAllow = confirmsAllow
        self.connectWebEnabled = connectWebEnabled
        self.connectWebRequestInterval = connectWebRequestInterval
        self.connectWebRestoreArchived = connectWebRestoreArchived
        self.connectWebRestoresPerDay = connectWebRestoresPerDay
        self.watchConnection = watchConnection
        self.watchIdentifier = watchIdentifier
        self.watchName = watchName
        self.watchPairing = watchPairing
        self.watchStaysConnected = watchStaysConnected
        self.watchCheckSeconds = watchCheckSeconds
        self.watchPauseMinutes = watchPauseMinutes
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = Settings()
        historyChoice = try container.decodeIfPresent(HistoryChoice.self, forKey: .historyChoice)
        historyStart = try container.decodeIfPresent(CalendarDate.self, forKey: .historyStart)
        syncIntervalHours = try container.decodeIfPresent(Int.self, forKey: .syncIntervalHours) ?? defaults.syncIntervalHours
        datasetOverrides = try container.decodeIfPresent([String: Bool].self, forKey: .datasetOverrides) ?? [:]
        requestInterval = try container.decodeIfPresent(Double.self, forKey: .requestInterval) ?? defaults.requestInterval
        downloadActivityFiles = try container.decodeIfPresent(Bool.self, forKey: .downloadActivityFiles) ?? defaults.downloadActivityFiles
        backupPlaces = Self.places(
            (try? container.decodeIfPresent([Tolerant<BackupPlace>].self, forKey: .backupPlaces))??.compactMap(\.value) ?? [],
            oldFolder: try? decoder.container(keyedBy: OldKeys.self).decodeIfPresent(String.self, forKey: .backupFolder)
        )
        backupEncryption = try? container.decodeIfPresent(BackupKeyHeader.self, forKey: .backupEncryption)
        recoveryWordsSavedAt = try? container.decodeIfPresent(Date.self, forKey: .recoveryWordsSavedAt)
        vaultID = try container.decodeIfPresent(String.self, forKey: .vaultID)
        backupDailyRetention = try container.decodeIfPresent(Int.self, forKey: .backupDailyRetention) ?? defaults.backupDailyRetention
        backupWeeklyRetention = try container.decodeIfPresent(Int.self, forKey: .backupWeeklyRetention) ?? defaults.backupWeeklyRetention
        apiKeyExpiry = try container.decodeIfPresent(CalendarDate.self, forKey: .apiKeyExpiry)
        shareLocationWithAI = try container.decodeIfPresent(Bool.self, forKey: .shareLocationWithAI) ?? defaults.shareLocationWithAI
        askBeforeAI = try container.decodeIfPresent(Bool.self, forKey: .askBeforeAI) ?? defaults.askBeforeAI
        aiAnswerPeriod = container.contains(.aiAnswerPeriod) ? (try? container.decode(AnswerPeriod.self, forKey: .aiAnswerPeriod)) ?? .everyTime : defaults.aiAnswerPeriod
        aiPermissions = (try? container.decodeIfPresent([AIPermission].self, forKey: .aiPermissions)) ?? []
        aiAskingSince = try? container.decodeIfPresent(Date.self, forKey: .aiAskingSince)
        confirmsAllow = (try? container.decodeIfPresent(Bool.self, forKey: .confirmsAllow)) ?? defaults.confirmsAllow
        connectWebEnabled = try container.decodeIfPresent(Bool.self, forKey: .connectWebEnabled) ?? defaults.connectWebEnabled
        connectWebRequestInterval = try container.decodeIfPresent(Double.self, forKey: .connectWebRequestInterval) ?? defaults.connectWebRequestInterval
        connectWebRestoreArchived = try container.decodeIfPresent(Bool.self, forKey: .connectWebRestoreArchived) ?? defaults.connectWebRestoreArchived
        connectWebRestoresPerDay = try container.decodeIfPresent(Int.self, forKey: .connectWebRestoresPerDay) ?? defaults.connectWebRestoresPerDay
        watchConnection = try container.decodeIfPresent(Bool.self, forKey: .watchConnection) ?? defaults.watchConnection
        watchIdentifier = try container.decodeIfPresent(String.self, forKey: .watchIdentifier)
        watchName = try container.decodeIfPresent(String.self, forKey: .watchName)
        watchPairing = try container.decodeIfPresent(Bool.self, forKey: .watchPairing) ?? defaults.watchPairing
        watchStaysConnected = try container.decodeIfPresent(Bool.self, forKey: .watchStaysConnected) ?? defaults.watchStaysConnected
        watchCheckSeconds = try container.decodeIfPresent(Int.self, forKey: .watchCheckSeconds) ?? defaults.watchCheckSeconds
        watchPauseMinutes = try container.decodeIfPresent(Int.self, forKey: .watchPauseMinutes) ?? defaults.watchPauseMinutes
    }

    private enum OldKeys: String, CodingKey {
        case backupFolder
    }

    private struct Tolerant<Value: Decodable>: Decodable {
        let value: Value?

        init(from decoder: any Decoder) throws {
            value = try? Value(from: decoder)
        }
    }

    static func places(_ places: [BackupPlace], oldFolder: String?) -> [BackupPlace] {
        var result = places
        if let oldFolder, !oldFolder.isEmpty, !result.contains(where: { $0.id == BackupPlace.folderID }) {
            result.append(.folder(oldFolder))
        }
        if !result.contains(where: { $0.kind == .thisMac }) {
            result.insert(.thisMac, at: 0)
        }
        return result
    }

    public func backupPlace(_ id: String) -> BackupPlace? {
        backupPlaces.first { $0.id == id }
    }

    mutating func setBackupEncryption(_ header: BackupKeyHeader) {
        if backupEncryption?.keyID != header.keyID {
            recoveryWordsSavedAt = Date()
        }
        backupEncryption = header
    }

    public mutating func setBackupPlace(_ place: BackupPlace) {
        if let index = backupPlaces.firstIndex(where: { $0.id == place.id }) {
            backupPlaces[index] = place
        } else {
            backupPlaces.append(place)
        }
    }

    public mutating func removeBackupPlace(_ id: String) {
        backupPlaces.removeAll { $0.id == id && $0.kind != .thisMac }
    }

    func withoutThisMac() -> Settings {
        var copy = self
        copy.backupPlaces = [.thisMac]
        copy.backupEncryption = nil
        copy.recoveryWordsSavedAt = nil
        copy.vaultID = nil
        copy.watchConnection = false
        copy.watchIdentifier = nil
        copy.watchName = nil
        copy.watchPairing = false
        copy.aiPermissions = []
        copy.aiAskingSince = nil
        return copy
    }

    func restoring(_ backup: Settings) -> Settings {
        var copy = backup
        copy.backupPlaces = backupPlaces
        copy.backupEncryption = backupEncryption
        copy.recoveryWordsSavedAt = recoveryWordsSavedAt
        copy.vaultID = vaultID
        copy.watchConnection = watchConnection
        copy.watchIdentifier = watchIdentifier
        copy.watchName = watchName
        copy.watchPairing = watchPairing
        copy.watchStaysConnected = watchStaysConnected
        copy.watchCheckSeconds = watchCheckSeconds
        copy.watchPauseMinutes = watchPauseMinutes
        copy.apiKeyExpiry = apiKeyExpiry
        copy.askBeforeAI = askBeforeAI
        copy.aiAnswerPeriod = aiAnswerPeriod
        copy.aiPermissions = aiPermissions
        copy.aiAskingSince = aiAskingSince
        copy.confirmsAllow = confirmsAllow
        return copy
    }

    public var connectWebPace: TimeInterval {
        max(connectWebRequestInterval, 0.5)
    }

    public func isSourceEnabled(_ source: DataSourceKind) -> Bool {
        switch source {
        case .personalAPI:
            return true
        case .connectWeb:
            return connectWebEnabled
        }
    }

    public func isEnabled(_ dataset: Dataset) -> Bool {
        isSourceEnabled(dataset.source) && (datasetOverrides[dataset.rawValue] ?? dataset.enabledByDefault)
    }

    public mutating func setHistory(_ choice: HistoryChoice, customStart: CalendarDate? = nil, today: CalendarDate = .today()) {
        historyChoice = choice
        historyStart = choice == .custom ? customStart : choice.startDate(today: today)
    }

    public static func load(from url: URL) throws -> Settings {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return Settings()
        }
        return try JSONDecoder().decode(Settings.self, from: Data(contentsOf: url))
    }

    public func save(to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoded().write(to: url, options: .atomic)
    }

    static let sealedName = "settings"

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }

    static func load(sealed url: URL, key: VaultKey) throws -> Settings {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return Settings()
        }
        return try JSONDecoder().decode(Settings.self, from: Sealed.read(url, name: sealedName, key: key))
    }

    func save(sealed url: URL, key: VaultKey) throws {
        try Sealed.write(encoded(), to: url, name: Self.sealedName, key: key)
    }
}
