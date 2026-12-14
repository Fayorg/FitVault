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

public struct Settings: Codable, Sendable, Hashable {
    public var historyChoice: HistoryChoice?
    public var historyStart: CalendarDate?
    public var syncIntervalHours: Int
    public var datasetOverrides: [String: Bool]
    public var requestInterval: Double
    public var downloadActivityFiles: Bool
    public var backupFolder: String?
    public var backupDailyRetention: Int
    public var backupWeeklyRetention: Int
    public var apiKeyExpiry: CalendarDate?
    public var shareLocationWithAI: Bool
    public var connectWebEnabled: Bool
    public var connectWebRequestInterval: Double
    public var connectWebRestoreArchived: Bool
    public var connectWebRestoresPerDay: Int
    public var watchConnection: Bool
    public var watchIdentifier: String?
    public var watchName: String?
    public var watchPairing: Bool

    public init(
        historyChoice: HistoryChoice? = nil,
        historyStart: CalendarDate? = nil,
        syncIntervalHours: Int = 3,
        datasetOverrides: [String: Bool] = [:],
        requestInterval: Double = 1,
        downloadActivityFiles: Bool = true,
        backupFolder: String? = nil,
        backupDailyRetention: Int = 14,
        backupWeeklyRetention: Int = 8,
        apiKeyExpiry: CalendarDate? = nil,
        shareLocationWithAI: Bool = false,
        connectWebEnabled: Bool = false,
        connectWebRequestInterval: Double = 1,
        connectWebRestoreArchived: Bool = true,
        connectWebRestoresPerDay: Int = 20,
        watchConnection: Bool = false,
        watchIdentifier: String? = nil,
        watchName: String? = nil,
        watchPairing: Bool = false
    ) {
        self.historyChoice = historyChoice
        self.historyStart = historyStart
        self.syncIntervalHours = syncIntervalHours
        self.datasetOverrides = datasetOverrides
        self.requestInterval = requestInterval
        self.downloadActivityFiles = downloadActivityFiles
        self.backupFolder = backupFolder
        self.backupDailyRetention = backupDailyRetention
        self.backupWeeklyRetention = backupWeeklyRetention
        self.apiKeyExpiry = apiKeyExpiry
        self.shareLocationWithAI = shareLocationWithAI
        self.connectWebEnabled = connectWebEnabled
        self.connectWebRequestInterval = connectWebRequestInterval
        self.connectWebRestoreArchived = connectWebRestoreArchived
        self.connectWebRestoresPerDay = connectWebRestoresPerDay
        self.watchConnection = watchConnection
        self.watchIdentifier = watchIdentifier
        self.watchName = watchName
        self.watchPairing = watchPairing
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
        backupFolder = try container.decodeIfPresent(String.self, forKey: .backupFolder)
        backupDailyRetention = try container.decodeIfPresent(Int.self, forKey: .backupDailyRetention) ?? defaults.backupDailyRetention
        backupWeeklyRetention = try container.decodeIfPresent(Int.self, forKey: .backupWeeklyRetention) ?? defaults.backupWeeklyRetention
        apiKeyExpiry = try container.decodeIfPresent(CalendarDate.self, forKey: .apiKeyExpiry)
        shareLocationWithAI = try container.decodeIfPresent(Bool.self, forKey: .shareLocationWithAI) ?? defaults.shareLocationWithAI
        connectWebEnabled = try container.decodeIfPresent(Bool.self, forKey: .connectWebEnabled) ?? defaults.connectWebEnabled
        connectWebRequestInterval = try container.decodeIfPresent(Double.self, forKey: .connectWebRequestInterval) ?? defaults.connectWebRequestInterval
        connectWebRestoreArchived = try container.decodeIfPresent(Bool.self, forKey: .connectWebRestoreArchived) ?? defaults.connectWebRestoreArchived
        connectWebRestoresPerDay = try container.decodeIfPresent(Int.self, forKey: .connectWebRestoresPerDay) ?? defaults.connectWebRestoresPerDay
        watchConnection = try container.decodeIfPresent(Bool.self, forKey: .watchConnection) ?? defaults.watchConnection
        watchIdentifier = try container.decodeIfPresent(String.self, forKey: .watchIdentifier)
        watchName = try container.decodeIfPresent(String.self, forKey: .watchName)
        watchPairing = try container.decodeIfPresent(Bool.self, forKey: .watchPairing) ?? defaults.watchPairing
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
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(self).write(to: url, options: .atomic)
    }
}
