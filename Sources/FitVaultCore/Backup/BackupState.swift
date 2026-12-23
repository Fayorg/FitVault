import BackupStores
import Foundation

public struct BackupProblem: Codable, Sendable, Hashable {
    public enum Kind: String, Codable, Sendable {
        case waiting
        case retrying
        case needsYou
    }

    public var kind: Kind
    public var message: String

    public init(kind: Kind, message: String) {
        self.kind = kind
        self.message = message
    }

    init(_ error: any Error) {
        message = error.localizedDescription
        switch error {
        case BackupStoreError.unreachable:
            kind = .waiting
        case BackupStoreError.signIn, BackupStoreError.serverChanged, BackupStoreError.refused, BackupStoreError.full:
            kind = .needsYou
        case BackupError.integrityCheckFailed, BackupError.keyMissing, BackupError.encryptionNotSetUp, BackupError.damaged:
            kind = .needsYou
        default:
            kind = .retrying
        }
    }
}

public struct BackupPlaceState: Codable, Sendable, Hashable {
    public var lastSuccessAt: Date?
    public var lastAttemptAt: Date?
    public var backups: Int?
    public var bytes: Int64?
    public var checkedAt: Date?
    public var problem: BackupProblem?
    public var heldBack: Bool?
    public var counts: BackupCounts?
    public var keyStamp: String?
    public var notified: [String]?

    public init() {}
}

public struct RestoreUndo: Codable, Sendable, Hashable {
    public var name: String
    public var restoredAt: Date
    public var backupDate: Date
    public var restoredSettings: Bool

    public static let lifetime: TimeInterval = 7 * 86400

    public func isAvailable(_ now: Date = Date()) -> Bool {
        now.timeIntervalSince(restoredAt) < Self.lifetime
    }
}

public struct BackupState: Codable, Sendable, Hashable {
    public var places: [String: BackupPlaceState]
    public var undo: RestoreUndo?

    public init(places: [String: BackupPlaceState] = [:], undo: RestoreUndo? = nil) {
        self.places = places
        self.undo = undo
    }

    public subscript(_ place: String) -> BackupPlaceState {
        get { places[place] ?? BackupPlaceState() }
        set { places[place] = newValue }
    }

    private static let lock = NSLock()

    public static func load(_ paths: Paths) -> BackupState {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: paths.backupState) else {
            return BackupState()
        }
        return (try? decoder.decode(BackupState.self, from: data)) ?? BackupState()
    }

    @discardableResult
    public static func update(_ paths: Paths, _ change: (inout BackupState) -> Void) throws -> BackupState {
        try lock.withLock {
            var state = load(paths)
            change(&state)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try FileManager.default.createDirectory(at: paths.root, withIntermediateDirectories: true)
            try encoder.encode(state).write(to: paths.backupState, options: .atomic)
            return state
        }
    }
}

public struct BackupNotice: Sendable, Hashable, Identifiable {
    public enum Kind: String, Sendable {
        case needsYou
        case overdue
        case heldBack
    }

    public var kind: Kind
    public var placeID: String
    public var title: String
    public var message: String

    public var id: String {
        "\(placeID)-\(kind.rawValue)"
    }

    var stamp: String {
        kind == .needsYou ? "\(kind.rawValue): \(message)" : kind.rawValue
    }
}

public enum BackupPlanner {
    static let retryAfterProblem: TimeInterval = 6 * 3600
    static let retryAfterFailure: TimeInterval = 1800

    public static func due(_ settings: Settings, state: BackupState, now: Date) -> [BackupPlace] {
        settings.backupPlaces.filter { isDue($0, state: state[$0.id], now: now) }
    }

    static func isDue(_ place: BackupPlace, state: BackupPlaceState, now: Date) -> Bool {
        guard let interval = place.schedule.interval else {
            return false
        }
        if let last = state.lastSuccessAt, now.timeIntervalSince(last) < interval, last <= now {
            return false
        }
        guard let problem = state.problem, let attempt = state.lastAttemptAt, attempt <= now else {
            return true
        }
        switch problem.kind {
        case .waiting: return true
        case .retrying: return now.timeIntervalSince(attempt) >= retryAfterFailure
        case .needsYou: return now.timeIntervalSince(attempt) >= retryAfterProblem
        }
    }

    public static func isOverdue(_ place: BackupPlace, state: BackupPlaceState, now: Date) -> Bool {
        guard let limit = place.schedule.overdueAfter, let since = state.lastSuccessAt ?? place.addedAt else {
            return false
        }
        return now.timeIntervalSince(since) > limit
    }

    public static func notices(_ settings: Settings, state: BackupState, now: Date) -> [BackupNotice] {
        settings.backupPlaces.flatMap { place -> [BackupNotice] in
            let current = state[place.id]
            var notices: [BackupNotice] = []
            if let problem = current.problem, problem.kind == .needsYou {
                notices.append(BackupNotice(kind: .needsYou, placeID: place.id, title: "Backups to \(place.name) need your attention", message: problem.message))
            } else if isOverdue(place, state: current, now: now) {
                let since = current.lastSuccessAt.map { "The last backup there was \($0.formatted(date: .abbreviated, time: .omitted))." } ?? "There's no backup there yet."
                notices.append(BackupNotice(kind: .overdue, placeID: place.id, title: "No recent backup in \(place.name)", message: [since, current.problem?.message].compactMap { $0 }.joined(separator: " ")))
            }
            if current.heldBack == true {
                notices.append(BackupNotice(kind: .heldBack, placeID: place.id, title: "Your vault got a lot smaller", message: "The newest backup in \(place.name) holds far less data than the one before. FitVault keeps all older backups there until you say it's fine."))
            }
            return notices
        }
    }

    public static func unannounced(_ notices: [BackupNotice], state: BackupState) -> [BackupNotice] {
        notices.filter { state[$0.placeID].notified?.contains($0.stamp) != true }
    }

    public static func announced(_ notices: [BackupNotice], in state: inout BackupState) {
        let current = Dictionary(grouping: notices, by: \.placeID)
        for id in Set(state.places.keys).union(current.keys) {
            let stamps = (current[id] ?? []).map(\.stamp)
            if state[id].notified ?? [] != stamps {
                state[id].notified = stamps.isEmpty ? nil : stamps
            }
        }
    }
}

public enum BackupRetention {
    static func retained(_ dates: [Date], daily: Int, weekly: Int, calendar: Calendar) -> Set<Int> {
        let order = dates.indices.sorted { dates[$0] > dates[$1] }
        var keep = Set<Int>()
        if let newest = order.first {
            keep.insert(newest)
        }
        var days = Set<Date>()
        var weeks = Set<Date>()
        for index in order {
            let day = calendar.startOfDay(for: dates[index])
            if !days.contains(day), days.count < daily {
                days.insert(day)
                keep.insert(index)
            }
            let week = calendar.dateInterval(of: .weekOfYear, for: dates[index])?.start ?? day
            if !weeks.contains(week), weeks.count < weekly {
                weeks.insert(week)
                keep.insert(index)
            }
        }
        return keep
    }

    static func calendar(_ timeZone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .iso8601)
        calendar.timeZone = timeZone
        return calendar
    }
}
