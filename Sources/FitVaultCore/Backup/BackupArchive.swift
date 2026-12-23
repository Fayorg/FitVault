import BackupStores
import Foundation
import GRDB

public struct BackupManifest: Codable, Sendable, Hashable {
    public struct Part: Codable, Sendable, Hashable {
        public var name: String
        public var bytes: Int64
        public var sha256: String
    }

    public struct ActivityFile: Codable, Sendable, Hashable {
        public var id: Int
        public var bytes: Int64
        public var sha256: String

        func storedName(key: BackupKey?) -> String {
            guard let key else {
                return "\(id)-\(sha256.prefix(12)).zip"
            }
            return key.scrambledName("\(id)-\(sha256)") + BackupName.suffix
        }
    }

    public static let currentFormat = 1

    public var format: Int
    public var id: String
    public var createdAt: String
    public var appVersion: String
    public var databaseVersion: String
    public var mac: String
    public var firstDay: String?
    public var lastDay: String?
    public var rows: [String: Int]
    public var parts: [Part]
    public var activityFiles: [ActivityFile]

    public var date: Date? {
        Timestamp.parse(createdAt)
    }
}

public struct BackupCounts: Codable, Sendable, Hashable {
    public var days: Int
    public var activities: Int

    init(days: Int, activities: Int) {
        self.days = days
        self.activities = activities
    }

    init(_ manifest: BackupManifest) {
        self.init(days: manifest.rows["daily_summary"] ?? 0, activities: manifest.rows["activity"] ?? 0)
    }

    func isFarBelow(_ other: BackupCounts) -> Bool {
        Self.dropped(from: other.days, to: days) || Self.dropped(from: other.activities, to: activities)
    }

    private static func dropped(from old: Int, to new: Int) -> Bool {
        old - new > 10 && Double(new) < Double(old) * 0.8
    }
}

enum BackupName {
    static let suffix = ".fitvault"
    static let encryptedSuffix = "-encrypted.fitvault"
    static let oldPrefix = "fitvault-"
    static let oldSuffix = ".sqlite"

    static func formatter(_ format: String, timeZone: TimeZone) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = format
        return formatter
    }

    static func make(_ date: Date, encrypted: Bool) -> String {
        formatter("yyyy-MM-dd'T'HHmmss'Z'", timeZone: .gmt).string(from: date) + (encrypted ? encryptedSuffix : suffix)
    }

    static func parse(_ name: String) -> (date: Date, encrypted: Bool)? {
        let encrypted = name.hasSuffix(encryptedSuffix)
        guard encrypted || name.hasSuffix(suffix) else {
            return nil
        }
        let stamp = String(name.dropLast(encrypted ? encryptedSuffix.count : suffix.count))
        return formatter("yyyy-MM-dd'T'HHmmss'Z'", timeZone: .gmt).date(from: stamp).map { ($0, encrypted) }
    }

    static func parseOld(_ name: String, timeZone: TimeZone) -> Date? {
        guard name.hasPrefix(oldPrefix), name.hasSuffix(oldSuffix) else {
            return nil
        }
        return formatter("yyyyMMdd-HHmmss", timeZone: timeZone).date(from: String(name.dropFirst(oldPrefix.count).dropLast(oldSuffix.count)))
    }
}

struct WorkFolder {
    static let prefix = "fitvault-backup-"
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory.appendingPathComponent(Self.prefix + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    func file(_ name: String) -> URL {
        url.appendingPathComponent(name)
    }

    func remove() {
        try? FileManager.default.removeItem(at: url)
    }

    static func removeOld(now: Date = Date()) {
        let manager = FileManager.default
        let items = (try? manager.contentsOfDirectory(at: manager.temporaryDirectory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for item in items where item.lastPathComponent.hasPrefix(prefix) {
            let modified = (try? item.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? now
            if now.timeIntervalSince(modified) > 86400 {
                try? manager.removeItem(at: item)
            }
        }
    }
}

struct BackupPackage: Sendable {
    let folder: WorkFolder
    let manifest: BackupManifest
    let file: URL

    func encrypted(key: BackupKey, header: BackupKeyHeader) throws -> URL {
        let target = folder.file("backup-encrypted" + BackupName.suffix)
        if !FileManager.default.fileExists(atPath: target.path) {
            try BackupCrypto.encrypt(file, to: target, key: key, header: header)
        }
        return target
    }
}

enum BackupArchive {
    static let database = "fitvault.sqlite"
    static let settings = "settings.json"
    static let manifest = "manifest.json"
    static let files = "files"

    static let countedTables = VaultStatus.summaryTables + ["meal_plan", "grocery_list", "note", "hrv", "raw_payload"]

    static func size(_ file: URL) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? NSNumber)?.int64Value ?? 0
    }

    static func check(_ file: URL) throws {
        var configuration = Configuration()
        configuration.readonly = true
        let result: [String]
        do {
            let queue = try DatabaseQueue(path: file.path, configuration: configuration)
            result = try queue.read { try String.fetchAll($0, sql: "PRAGMA quick_check") }
            try queue.close()
        } catch let error as DatabaseError {
            throw BackupError.integrityCheckFailed(error.message ?? "the database can't be read")
        }
        guard result == ["ok"] else {
            throw BackupError.integrityCheckFailed(result.prefix(3).joined(separator: "; "))
        }
    }

    static func describe(_ file: URL, id: String = UUID().uuidString.lowercased(), date: Date, mac: String, parts: [BackupManifest.Part], activityFiles: [BackupManifest.ActivityFile]) throws -> BackupManifest {
        var configuration = Configuration()
        configuration.readonly = true
        let queue = try DatabaseQueue(path: file.path, configuration: configuration)
        defer { try? queue.close() }
        return try queue.read { db in
            var rows: [String: Int] = [:]
            for table in Set(countedTables) where try db.tableExists(table) {
                rows[table] = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \(table)") ?? 0
            }
            let days = try db.tableExists("daily_summary") ? Row.fetchOne(db, sql: "SELECT MIN(date) AS first, MAX(date) AS last FROM daily_summary") : nil
            let version = try db.tableExists("grdb_migrations") ? String.fetchOne(db, sql: "SELECT identifier FROM grdb_migrations ORDER BY rowid DESC LIMIT 1") : nil
            return BackupManifest(
                format: BackupManifest.currentFormat,
                id: id,
                createdAt: Timestamp.iso(date),
                appVersion: Vault.version,
                databaseVersion: version ?? "",
                mac: mac,
                firstDay: days?["first"],
                lastDay: days?["last"],
                rows: rows,
                parts: parts,
                activityFiles: activityFiles
            )
        }
    }

    static func activityFiles(in paths: Paths) throws -> [BackupManifest.ActivityFile] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: paths.activities, includingPropertiesForKeys: nil)) ?? []
        return try urls.compactMap { url -> BackupManifest.ActivityFile? in
            guard url.pathExtension == "zip", let id = Int(url.deletingPathExtension().lastPathComponent) else {
                return nil
            }
            return BackupManifest.ActivityFile(id: id, bytes: size(url), sha256: try FileDigest.hex(url))
        }
        .sorted { $0.id < $1.id }
    }

    static func make(database: AppDatabase, paths: Paths, settings: Settings, date: Date, mac: String, embedsActivityFiles: Bool = false) async throws -> BackupPackage {
        let folder = try WorkFolder()
        do {
            let copy = folder.file("snapshot.sqlite")
            try await database.writer.vacuum(into: copy.path)
            return try package(copy, settings: settings, activityFiles: activityFiles(in: paths), sources: embedsActivityFiles ? paths.activities : nil, date: date, mac: mac, in: folder)
        } catch {
            folder.remove()
            throw error
        }
    }

    static func package(_ copy: URL, settings: Settings?, activityFiles: [BackupManifest.ActivityFile], sources: URL?, date: Date, mac: String, in folder: WorkFolder) throws -> BackupPackage {
        let manager = FileManager.default
        try check(copy)
        let contents = folder.file("contents")
        try? manager.removeItem(at: contents)
        try manager.createDirectory(at: contents, withIntermediateDirectories: true)
        try manager.moveItem(at: copy, to: contents.appendingPathComponent(database))
        var names = [database]
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let settings {
            try encoder.encode(settings.withoutThisMac()).write(to: contents.appendingPathComponent(self.settings))
            names.append(self.settings)
        }
        let parts = try names.map { name in
            let file = contents.appendingPathComponent(name)
            return BackupManifest.Part(name: name, bytes: size(file), sha256: try FileDigest.hex(file))
        }
        let manifest = try describe(contents.appendingPathComponent(database), date: date, mac: mac, parts: parts, activityFiles: activityFiles)
        try encoder.encode(manifest).write(to: contents.appendingPathComponent(self.manifest))
        if let sources {
            let target = contents.appendingPathComponent(files)
            try manager.createDirectory(at: target, withIntermediateDirectories: true)
            for file in activityFiles {
                try manager.copyItem(at: sources.appendingPathComponent("\(file.id).zip"), to: target.appendingPathComponent(file.storedName(key: nil)))
            }
        }
        let zip = folder.file("backup" + BackupName.suffix)
        try Archive.zip(directory: contents, to: zip, keepParent: false)
        try manager.removeItem(at: contents)
        return BackupPackage(folder: folder, manifest: manifest, file: zip)
    }
}

public struct OpenedBackup: Sendable {
    let folder: WorkFolder
    let database: URL
    let settings: Settings?
    let embeddedFiles: URL?
    public let manifest: BackupManifest
    public let date: Date
    public let isEncrypted: Bool
    public let key: BackupKey?
    public let header: BackupKeyHeader?
    public let isOldFormat: Bool

    public func discard() {
        folder.remove()
    }
}

enum BackupReader {
    static let zipMagic = Data([0x50, 0x4B, 0x03, 0x04])
    static let databaseMagic = Data("SQLite format 3\0".utf8)

    static func open(_ file: URL, date: Date? = nil, key find: (BackupKeyHeader) throws -> BackupKey?) throws -> OpenedBackup {
        let folder = try WorkFolder()
        do {
            var archive = file
            var header: BackupKeyHeader?
            var key: BackupKey?
            if try BackupCrypto.isEncrypted(file) {
                let found = try BackupCrypto.header(of: file)
                guard let match = try find(found) else {
                    throw BackupError.locked(found)
                }
                header = found
                key = match
                archive = folder.file("decrypted.zip")
                try BackupCrypto.decrypt(file, to: archive, key: match)
            }
            let start = try BackupCrypto.start(of: archive, count: 16)
            if start == databaseMagic {
                return try openOld(archive, date: date, in: folder)
            }
            guard start.prefix(4) == zipMagic else {
                throw BackupError.notABackup
            }
            return try openArchive(archive, header: header, key: key, in: folder)
        } catch {
            folder.remove()
            throw error
        }
    }

    private static func openOld(_ file: URL, date: Date?, in folder: WorkFolder) throws -> OpenedBackup {
        let copy = folder.file(BackupArchive.database)
        try FileManager.default.copyItem(at: file, to: copy)
        do {
            try BackupArchive.check(copy)
        } catch BackupError.integrityCheckFailed(let detail) {
            throw BackupError.damaged(detail)
        }
        let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        let date = date ?? BackupName.parseOld(file.lastPathComponent, timeZone: .current) ?? modified ?? Date()
        var manifest = try BackupArchive.describe(copy, date: date, mac: "", parts: [], activityFiles: [])
        manifest.appVersion = ""
        try validate(copy, appVersion: nil)
        return OpenedBackup(folder: folder, database: copy, settings: nil, embeddedFiles: nil, manifest: manifest, date: date, isEncrypted: false, key: nil, header: nil, isOldFormat: true)
    }

    private static func openArchive(_ archive: URL, header: BackupKeyHeader?, key: BackupKey?, in folder: WorkFolder) throws -> OpenedBackup {
        let manifestFile = folder.file(BackupArchive.manifest)
        do {
            try Archive.extract(BackupArchive.manifest, from: archive, to: manifestFile)
        } catch {
            throw BackupError.notABackup
        }
        guard let manifest = try? JSONDecoder().decode(BackupManifest.self, from: Data(contentsOf: manifestFile)) else {
            struct Version: Decodable {
                var format: Int
                var appVersion: String?
            }
            if let version = try? JSONDecoder().decode(Version.self, from: Data(contentsOf: manifestFile)), version.format > BackupManifest.currentFormat {
                throw BackupError.newerVersion(version.appVersion)
            }
            throw BackupError.notABackup
        }
        guard manifest.format <= BackupManifest.currentFormat else {
            throw BackupError.newerVersion(manifest.appVersion)
        }
        guard let date = manifest.date, manifest.parts.contains(where: { $0.name == BackupArchive.database }) else {
            throw BackupError.notABackup
        }
        for name in [BackupArchive.database, BackupArchive.settings] {
            guard let part = manifest.parts.first(where: { $0.name == name }) else {
                continue
            }
            let target = folder.file(name)
            try Archive.extract(name, from: archive, to: target)
            guard BackupArchive.size(target) == part.bytes, try FileDigest.hex(target) == part.sha256 else {
                throw BackupError.damaged("\(name) doesn't match its checksum")
            }
        }
        let database = folder.file(BackupArchive.database)
        do {
            try BackupArchive.check(database)
        } catch BackupError.integrityCheckFailed(let detail) {
            throw BackupError.damaged(detail)
        }
        try validate(database, appVersion: manifest.appVersion)
        var embedded: URL?
        if try Archive.entries(archive).contains(where: { $0.hasPrefix(BackupArchive.files + "/") && !$0.hasSuffix("/") }) {
            let target = folder.file(BackupArchive.files)
            try Archive.extractFolder(BackupArchive.files, from: archive, to: target)
            embedded = target
        }
        let settings = try? JSONDecoder().decode(Settings.self, from: Data(contentsOf: folder.file(BackupArchive.settings)))
        return OpenedBackup(folder: folder, database: database, settings: settings, embeddedFiles: embedded, manifest: manifest, date: date, isEncrypted: key != nil, key: key, header: header, isOldFormat: false)
    }

    static func validate(_ file: URL, appVersion: String?) throws {
        var configuration = Configuration()
        configuration.readonly = true
        let queue = try DatabaseQueue(path: file.path, configuration: configuration)
        defer { try? queue.close() }
        try queue.read { db in
            for table in ["grdb_migrations", "raw_payload", "daily_summary", "activity", "sync_state"] {
                guard try db.tableExists(table) else {
                    throw BackupError.notABackup
                }
            }
            guard try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM sqlite_master WHERE type = 'trigger' OR sql LIKE 'CREATE VIRTUAL%'") == 0 else {
                throw BackupError.notABackup
            }
            if try Migrations.migrator.hasBeenSuperseded(db) {
                throw BackupError.newerVersion(appVersion)
            }
        }
    }
}
