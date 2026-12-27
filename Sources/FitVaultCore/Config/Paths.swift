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
        return standard
    }

    public static var standard: Paths {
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
    public var lockFile: URL { root.appendingPathComponent("lock.json") }
    var sealedSettings: URL { root.appendingPathComponent("settings.sealed") }
    var sealedSecrets: URL { root.appendingPathComponent("secrets.sealed") }
    var lockSwitch: URL { root.appendingPathComponent("lock-switch", isDirectory: true) }

    static let socketPathLimit = 103

    public var aiSocket: URL {
        let socket = root.appendingPathComponent("ai.sock")
        guard socket.path.utf8.count > Self.socketPathLimit else {
            return socket
        }
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        let length = confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, buffer.count)
        let folder = length > 0 ? String(decoding: buffer.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self) : NSTemporaryDirectory()
        let name = sha256Hex(Data(root.standardizedFileURL.path.utf8)).prefix(16)
        return URL(fileURLWithPath: folder, isDirectory: true).appendingPathComponent("fitvault-\(name).sock")
    }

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
