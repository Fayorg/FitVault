import Foundation
import GRDB

public struct BackupSnapshot: Sendable, Hashable {
    public let url: URL
    public let createdAt: Date
    public let bytes: Int64
}

public struct BackupResult: Sendable {
    public let snapshot: BackupSnapshot
    public let copiedActivityFiles: Int
    public let removed: [URL]
}

public enum BackupError: Error, LocalizedError {
    case integrityCheckFailed(String)
    case folderUnavailable(String)

    public var errorDescription: String? {
        switch self {
        case .integrityCheckFailed(let message):
            return "The backup failed its integrity check: \(message)"
        case .folderUnavailable(let path):
            return "The backup folder \(path) is not available. Is the disk connected?"
        }
    }
}

public struct BackupManager: Sendable {
    public let database: AppDatabase
    public let paths: Paths
    public let folder: URL
    public let dailyRetention: Int
    public let weeklyRetention: Int
    let timeZone: TimeZone
    let clock: @Sendable () -> Date

    public init(
        database: AppDatabase,
        paths: Paths,
        settings: Settings,
        timeZone: TimeZone = .current,
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.database = database
        self.paths = paths
        self.folder = BackupManager.folder(for: settings, paths: paths)
        self.dailyRetention = max(1, settings.backupDailyRetention)
        self.weeklyRetention = max(0, settings.backupWeeklyRetention)
        self.timeZone = timeZone
        self.clock = clock
    }

    public static func folder(for settings: Settings, paths: Paths) -> URL {
        guard let custom = settings.backupFolder, !custom.isEmpty else {
            return paths.backups
        }
        return URL(fileURLWithPath: (custom as NSString).expandingTildeInPath, isDirectory: true)
    }

    static let prefix = "fitvault-"
    static let suffix = ".sqlite"

    var nameFormatter: DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter
    }

    var calendar: Calendar {
        var calendar = Calendar(identifier: .iso8601)
        calendar.timeZone = timeZone
        return calendar
    }

    public func backup() async throws -> BackupResult {
        let manager = FileManager.default
        if folder != paths.backups {
            var isDirectory: ObjCBool = false
            let parent = folder.deletingLastPathComponent()
            guard manager.fileExists(atPath: parent.path, isDirectory: &isDirectory), isDirectory.boolValue else {
                throw BackupError.folderUnavailable(folder.path)
            }
        }
        try manager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])

        let now = clock()
        let name = Self.prefix + nameFormatter.string(from: now) + Self.suffix
        let final = folder.appendingPathComponent(name)
        let partial = folder.appendingPathComponent("." + name + ".partial")
        try? manager.removeItem(at: partial)
        try await database.writer.vacuum(into: partial.path)
        do {
            try verify(partial)
        } catch {
            try? manager.removeItem(at: partial)
            throw error
        }
        try? manager.removeItem(at: final)
        try manager.moveItem(at: partial, to: final)
        try? manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: final.path)

        let copied = try copyActivityFiles()
        if manager.fileExists(atPath: paths.settings.path) {
            let target = folder.appendingPathComponent("settings.json")
            try? manager.removeItem(at: target)
            try manager.copyItem(at: paths.settings, to: target)
        }
        let removed = try prune()
        let bytes = (try? manager.attributesOfItem(atPath: final.path)[.size] as? Int64) ?? 0
        return BackupResult(snapshot: BackupSnapshot(url: final, createdAt: now, bytes: bytes), copiedActivityFiles: copied, removed: removed)
    }

    func verify(_ url: URL) throws {
        var configuration = Configuration()
        configuration.readonly = true
        let queue = try DatabaseQueue(path: url.path, configuration: configuration)
        let result = try queue.read { try String.fetchAll($0, sql: "PRAGMA quick_check") }
        try queue.close()
        guard result == ["ok"] else {
            throw BackupError.integrityCheckFailed(result.prefix(3).joined(separator: "; "))
        }
    }

    func copyActivityFiles() throws -> Int {
        let manager = FileManager.default
        guard let files = try? manager.contentsOfDirectory(at: paths.activities, includingPropertiesForKeys: [.fileSizeKey]) else {
            return 0
        }
        let target = folder.appendingPathComponent("activities", isDirectory: true)
        try manager.createDirectory(at: target, withIntermediateDirectories: true)
        var copied = 0
        for file in files where file.pathExtension == "zip" {
            let destination = target.appendingPathComponent(file.lastPathComponent)
            let sourceSize = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? -1
            let existingSize = (try? destination.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? -2
            guard sourceSize != existingSize else {
                continue
            }
            try? manager.removeItem(at: destination)
            try manager.copyItem(at: file, to: destination)
            copied += 1
        }
        return copied
    }

    public func snapshots() -> [BackupSnapshot] {
        let formatter = nameFormatter
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return files.compactMap { url -> BackupSnapshot? in
            let name = url.lastPathComponent
            guard name.hasPrefix(Self.prefix), name.hasSuffix(Self.suffix) else {
                return nil
            }
            let stamp = String(name.dropFirst(Self.prefix.count).dropLast(Self.suffix.count))
            guard let date = formatter.date(from: stamp) else {
                return nil
            }
            let bytes = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            return BackupSnapshot(url: url, createdAt: date, bytes: bytes)
        }
        .sorted { $0.createdAt > $1.createdAt }
    }

    public var latest: BackupSnapshot? {
        snapshots().first
    }

    @discardableResult
    public func prune() throws -> [URL] {
        let all = snapshots()
        let keep = Self.retained(all.map(\.createdAt), daily: dailyRetention, weekly: weeklyRetention, calendar: calendar)
        var removed: [URL] = []
        for (index, snapshot) in all.enumerated() where !keep.contains(index) {
            try FileManager.default.removeItem(at: snapshot.url)
            removed.append(snapshot.url)
        }
        return removed
    }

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
}
