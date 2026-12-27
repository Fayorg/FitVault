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
    enum Contents: Sendable {
        case file(URL)
        case memory(parts: [Part], activityFiles: ActivityFiles?)
    }

    struct Part: Sendable {
        let name: String
        let data: Data
    }

    let folder: WorkFolder
    let manifest: BackupManifest
    let contents: Contents

    func readable() throws -> URL {
        guard case .file(let file) = contents else {
            throw BackupError.encryptionNotSetUp
        }
        return file
    }

    func encrypted(key: BackupKey, header: BackupKeyHeader) throws -> URL {
        let target = folder.file("backup-encrypted" + BackupName.suffix)
        guard !FileManager.default.fileExists(atPath: target.path) else {
            return target
        }
        do {
            switch contents {
            case .file(let file):
                try BackupCrypto.encrypt(file, to: target, key: key, header: header)
            case .memory(let parts, let activityFiles):
                try BackupCrypto.encrypt(to: target, key: key, header: header) { stream in
                    var zip = ZipWriter { try BackupCrypto.write($0, to: stream) }
                    for part in parts {
                        try zip.add(part.name, part.data)
                    }
                    if let activityFiles {
                        for file in manifest.activityFiles {
                            try zip.add("\(BackupArchive.files)/\(file.storedName(key: nil))", activityFiles.read(file.id))
                        }
                    }
                    try zip.finish()
                }
            }
            return target
        } catch {
            try? FileManager.default.removeItem(at: target)
            throw error
        }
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

    static func open(_ file: URL, key: VaultKey? = nil) throws -> DatabaseQueue {
        do {
            return try DatabaseQueue(path: file.path, configuration: Configuration(key: key, readonly: true))
        } catch let error as DatabaseError {
            throw BackupError.integrityCheckFailed(error.message ?? "the database can't be read")
        }
    }

    static func check(_ file: URL) throws {
        let queue = try open(file)
        defer { try? queue.close() }
        try check(queue)
    }

    static func check(_ queue: DatabaseQueue) throws {
        let result: [String]
        do {
            result = try queue.read { try String.fetchAll($0, sql: "PRAGMA quick_check") }
        } catch let error as DatabaseError {
            throw BackupError.integrityCheckFailed(error.message ?? "the database can't be read")
        }
        guard result == ["ok"] else {
            throw BackupError.integrityCheckFailed(result.prefix(3).joined(separator: "; "))
        }
    }

    static func describe(_ queue: DatabaseQueue, id: String = UUID().uuidString.lowercased(), date: Date, mac: String, parts: [BackupManifest.Part], activityFiles: [BackupManifest.ActivityFile]) throws -> BackupManifest {
        try queue.read { db in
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

    static func activityFiles(in files: ActivityFiles) throws -> [BackupManifest.ActivityFile] {
        try files.ids.map { id in
            guard files.lock?.isOn == true else {
                return BackupManifest.ActivityFile(id: id, bytes: size(files.url(id)), sha256: try FileDigest.hex(files.url(id)))
            }
            let data = try files.read(id)
            return BackupManifest.ActivityFile(id: id, bytes: Int64(data.count), sha256: sha256Hex(data))
        }
    }

    static func make(database: AppDatabase, files: ActivityFiles, settings: Settings, date: Date, mac: String, embedsActivityFiles: Bool = false) async throws -> BackupPackage {
        let folder = try WorkFolder()
        do {
            if files.lock?.isOn == true {
                let image = try await database.writer.writeWithoutTransaction { try $0.plainImage() }
                return try package(image, settings: settings, files: files, embedsActivityFiles: embedsActivityFiles, date: date, mac: mac, in: folder)
            }
            let copy = folder.file("snapshot.sqlite")
            try await database.writer.vacuum(into: copy.path)
            return try package(copy, settings: settings, activityFiles: activityFiles(in: files), sources: embedsActivityFiles ? files.folder : nil, date: date, mac: mac, in: folder)
        } catch {
            folder.remove()
            throw error
        }
    }

    private static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }

    static func package(_ image: Data, settings: Settings, files: ActivityFiles, embedsActivityFiles: Bool, date: Date, mac: String, in folder: WorkFolder) throws -> BackupPackage {
        let queue = try DatabaseQueue.inMemory(image: image)
        defer { try? queue.close() }
        try check(queue)
        var parts = [
            BackupPackage.Part(name: database, data: image),
            BackupPackage.Part(name: self.settings, data: try encoder.encode(settings.withoutThisMac())),
        ]
        let described = parts.map { BackupManifest.Part(name: $0.name, bytes: Int64($0.data.count), sha256: sha256Hex($0.data)) }
        let manifest = try describe(queue, date: date, mac: mac, parts: described, activityFiles: activityFiles(in: files))
        parts.append(BackupPackage.Part(name: self.manifest, data: try encoder.encode(manifest)))
        return BackupPackage(folder: folder, manifest: manifest, contents: .memory(parts: parts, activityFiles: embedsActivityFiles ? files : nil))
    }

    static func package(_ copy: URL, settings: Settings?, activityFiles: [BackupManifest.ActivityFile], sources: URL?, date: Date, mac: String, in folder: WorkFolder) throws -> BackupPackage {
        let manager = FileManager.default
        try check(copy)
        let contents = folder.file("contents")
        try? manager.removeItem(at: contents)
        try manager.createDirectory(at: contents, withIntermediateDirectories: true)
        try manager.moveItem(at: copy, to: contents.appendingPathComponent(database))
        var names = [database]
        if let settings {
            try encoder.encode(settings.withoutThisMac()).write(to: contents.appendingPathComponent(self.settings))
            names.append(self.settings)
        }
        let parts = try names.map { name in
            let file = contents.appendingPathComponent(name)
            return BackupManifest.Part(name: name, bytes: size(file), sha256: try FileDigest.hex(file))
        }
        let queue = try open(contents.appendingPathComponent(database))
        defer { try? queue.close() }
        let manifest = try describe(queue, date: date, mac: mac, parts: parts, activityFiles: activityFiles)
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
        return BackupPackage(folder: folder, manifest: manifest, contents: .file(zip))
    }
}

public struct OpenedBackup: Sendable {
    enum EmbeddedFiles: Sendable {
        case folder(URL)
        case archive(ZipReader)

        func read(_ name: String) throws -> Data? {
            switch self {
            case .folder(let folder):
                let file = folder.appendingPathComponent(name)
                return FileManager.default.fileExists(atPath: file.path) ? try Data(contentsOf: file) : nil
            case .archive(let archive):
                return try archive.contents("\(BackupArchive.files)/\(name)")
            }
        }
    }

    let folder: WorkFolder
    let database: URL
    let databaseKey: VaultKey?
    let settings: Settings?
    let embeddedFiles: EmbeddedFiles?
    public let manifest: BackupManifest
    public let date: Date
    public let isEncrypted: Bool
    public let key: BackupKey?
    public let header: BackupKeyHeader?
    public let isOldFormat: Bool

    func openDatabase() throws -> DatabaseQueue {
        try DatabaseQueue(path: database.path, configuration: Configuration(key: databaseKey, readonly: true))
    }

    public func discard() {
        folder.remove()
    }
}

enum BackupReader {
    static let zipMagic = Data([0x50, 0x4B, 0x03, 0x04])
    static let databaseMagic = Data("SQLite format 3\0".utf8)

    static func open(_ file: URL, date: Date? = nil, inMemory: Bool = false, key find: (BackupKeyHeader) throws -> BackupKey?) throws -> OpenedBackup {
        let folder = try WorkFolder()
        do {
            var header: BackupKeyHeader?
            var key: BackupKey?
            if try BackupCrypto.isEncrypted(file) {
                let found = try BackupCrypto.header(of: file)
                guard let match = try find(found) else {
                    throw BackupError.locked(found)
                }
                header = found
                key = match
            }
            if inMemory {
                let data = try key.map { try BackupCrypto.decrypt(file, key: $0) } ?? Data(contentsOf: file, options: .mappedIfSafe)
                return try open(data, from: file, date: date, header: header, key: key, in: folder)
            }
            var archive = file
            if let key {
                archive = folder.file("decrypted.zip")
                try BackupCrypto.decrypt(file, to: archive, key: key)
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

    private static func open(_ data: Data, from file: URL, date: Date?, header: BackupKeyHeader?, key: BackupKey?, in folder: WorkFolder) throws -> OpenedBackup {
        let databaseKey = VaultKey.random()
        let copy = folder.file(BackupArchive.database)
        func stage(_ image: Data, appVersion: String?) throws -> DatabaseQueue {
            let queue: DatabaseQueue
            do {
                queue = try DatabaseQueue.inMemory(image: image)
                try BackupArchive.check(queue)
            } catch BackupError.integrityCheckFailed(let detail) {
                throw BackupError.damaged(detail)
            } catch let error as DatabaseError {
                throw BackupError.damaged(error.message ?? "the database can't be read")
            }
            try validate(queue, appVersion: appVersion)
            try queue.writeWithoutTransaction { db in
                try db.copyEverything(to: copy.path, key: databaseKey) { _, _ in }
            }
            return queue
        }
        if data.prefix(16) == databaseMagic {
            let queue = try stage(data, appVersion: nil)
            defer { try? queue.close() }
            let date = oldDate(file, date)
            let manifest = try describeOld(queue, date: date)
            return OpenedBackup(folder: folder, database: copy, databaseKey: databaseKey, settings: nil, embeddedFiles: nil, manifest: manifest, date: date, isEncrypted: false, key: nil, header: nil, isOldFormat: true)
        }
        guard data.prefix(4) == zipMagic, let archive = try? ZipReader(data), let encoded = try archive.contents(BackupArchive.manifest) else {
            throw BackupError.notABackup
        }
        let (manifest, date) = try decodeManifest(encoded)
        func part(_ name: String) throws -> Data? {
            guard let part = manifest.parts.first(where: { $0.name == name }) else {
                return nil
            }
            guard let data = try archive.contents(name), Int64(data.count) == part.bytes, sha256Hex(data) == part.sha256 else {
                throw BackupError.damaged("\(name) doesn't match its checksum")
            }
            return data
        }
        guard let image = try part(BackupArchive.database) else {
            throw BackupError.notABackup
        }
        try stage(image, appVersion: manifest.appVersion).close()
        let settings = try part(BackupArchive.settings).flatMap { try? JSONDecoder().decode(Settings.self, from: $0) }
        let embeds = archive.names.contains { $0.hasPrefix(BackupArchive.files + "/") && !$0.hasSuffix("/") }
        return OpenedBackup(folder: folder, database: copy, databaseKey: databaseKey, settings: settings, embeddedFiles: embeds ? .archive(archive) : nil, manifest: manifest, date: date, isEncrypted: key != nil, key: key, header: header, isOldFormat: false)
    }

    private static func oldDate(_ file: URL, _ date: Date?) -> Date {
        let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        return date ?? BackupName.parseOld(file.lastPathComponent, timeZone: .current) ?? modified ?? Date()
    }

    private static func describeOld(_ queue: DatabaseQueue, date: Date) throws -> BackupManifest {
        var manifest = try BackupArchive.describe(queue, date: date, mac: "", parts: [], activityFiles: [])
        manifest.appVersion = ""
        return manifest
    }

    private static func openOld(_ file: URL, date: Date?, in folder: WorkFolder) throws -> OpenedBackup {
        let copy = folder.file(BackupArchive.database)
        try FileManager.default.copyItem(at: file, to: copy)
        let date = oldDate(file, date)
        let queue = try openChecked(copy)
        defer { try? queue.close() }
        let manifest = try describeOld(queue, date: date)
        try validate(queue, appVersion: nil)
        return OpenedBackup(folder: folder, database: copy, databaseKey: nil, settings: nil, embeddedFiles: nil, manifest: manifest, date: date, isEncrypted: false, key: nil, header: nil, isOldFormat: true)
    }

    private static func openChecked(_ file: URL) throws -> DatabaseQueue {
        do {
            let queue = try BackupArchive.open(file)
            try BackupArchive.check(queue)
            return queue
        } catch BackupError.integrityCheckFailed(let detail) {
            throw BackupError.damaged(detail)
        }
    }

    private static func decodeManifest(_ data: Data) throws -> (BackupManifest, Date) {
        guard let manifest = try? JSONDecoder().decode(BackupManifest.self, from: data) else {
            struct Version: Decodable {
                var format: Int
                var appVersion: String?
            }
            if let version = try? JSONDecoder().decode(Version.self, from: data), version.format > BackupManifest.currentFormat {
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
        return (manifest, date)
    }

    private static func openArchive(_ archive: URL, header: BackupKeyHeader?, key: BackupKey?, in folder: WorkFolder) throws -> OpenedBackup {
        let manifestFile = folder.file(BackupArchive.manifest)
        do {
            try Archive.extract(BackupArchive.manifest, from: archive, to: manifestFile)
        } catch {
            throw BackupError.notABackup
        }
        let (manifest, date) = try decodeManifest(Data(contentsOf: manifestFile))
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
        let queue = try openChecked(database)
        defer { try? queue.close() }
        try validate(queue, appVersion: manifest.appVersion)
        var embedded: OpenedBackup.EmbeddedFiles?
        if try Archive.entries(archive).contains(where: { $0.hasPrefix(BackupArchive.files + "/") && !$0.hasSuffix("/") }) {
            let target = folder.file(BackupArchive.files)
            try Archive.extractFolder(BackupArchive.files, from: archive, to: target)
            embedded = .folder(target)
        }
        let settings = try? JSONDecoder().decode(Settings.self, from: Data(contentsOf: folder.file(BackupArchive.settings)))
        return OpenedBackup(folder: folder, database: database, databaseKey: nil, settings: settings, embeddedFiles: embedded, manifest: manifest, date: date, isEncrypted: key != nil, key: key, header: header, isOldFormat: false)
    }

    static func validate(_ queue: DatabaseQueue, appVersion: String?) throws {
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
