import Foundation

public struct Paths: Sendable, Hashable {
    public static let bundleIdentifier = "ch.eliebaier.fitvault"

    public let root: URL

    public init(root: URL) {
        self.root = root
    }

    public static var `default`: Paths {
        if let override = ProcessInfo.processInfo.environment["FITVAULT_HOME"], !override.isEmpty {
            return Paths(root: URL(fileURLWithPath: (override as NSString).expandingTildeInPath, isDirectory: true))
        }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
        return Paths(root: support.appendingPathComponent("FitVault", isDirectory: true))
    }

    public var database: URL { root.appendingPathComponent("fitvault.sqlite") }
    public var activities: URL { root.appendingPathComponent("activities", isDirectory: true) }
    public var backups: URL { root.appendingPathComponent("backups", isDirectory: true) }
    public var exports: URL { root.appendingPathComponent("exports", isDirectory: true) }
    public var settings: URL { root.appendingPathComponent("settings.json") }
    public var tokenCache: URL { root.appendingPathComponent("token.json") }
    public var syncLock: URL { root.appendingPathComponent("sync.lock") }
    public var backupLock: URL { root.appendingPathComponent("backup.lock") }
    public var backupState: URL { root.appendingPathComponent("backup-state.json") }
    public var apiKeyFile: URL { root.appendingPathComponent("api-key") }

    public func activityFile(id: Int) -> URL {
        activities.appendingPathComponent("\(id).zip")
    }

    public func prepare() throws {
        let manager = FileManager.default
        for directory in [root, activities, backups, exports] {
            try manager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
    }
}
