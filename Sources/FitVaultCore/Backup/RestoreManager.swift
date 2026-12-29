import BackupStores
import Foundation
import GRDB

public enum BackupLogKind: String, Sendable, Hashable, CaseIterable {
    case meals = "meal_log"
    case strengthSets = "strength_log"
    case notes = "note"
    case goals = "goal"
    case plannedWorkouts = "training_plan"
    case plannedMeals = "meal_plan"
    case groceryLists = "grocery_list"

    public func described(_ count: Int) -> String {
        let (one, many): (String, String)
        switch self {
        case .meals: (one, many) = ("meal", "meals")
        case .strengthSets: (one, many) = ("strength set", "strength sets")
        case .notes: (one, many) = ("note", "notes")
        case .goals: (one, many) = ("goal", "goals")
        case .plannedWorkouts: (one, many) = ("planned workout", "planned workouts")
        case .plannedMeals: (one, many) = ("planned meal", "planned meals")
        case .groceryLists: (one, many) = ("grocery list", "grocery lists")
        }
        return "\(count.formatted()) \(count == 1 ? one : many)"
    }
}

public struct BackupLogCount: Sendable, Hashable {
    public let kind: BackupLogKind
    public let count: Int

    public var text: String {
        kind.described(count)
    }
}

public struct RestorePreview: Sendable, Hashable {
    public let date: Date
    public let mac: String
    public let isFromThisMac: Bool
    public let appVersion: String
    public let isEncrypted: Bool
    public let hasSettings: Bool
    public let firstDay: String?
    public let lastDay: String?
    public let activities: Int
    public let activityFiles: Int
    public let logs: [BackupLogCount]
    public let newerEntries: [BackupLogCount]

    public var newerCount: Int {
        newerEntries.reduce(0) { $0 + $1.count }
    }
}

public struct RestoreOptions: Sendable, Hashable {
    public var keepsNewerEntries: Bool
    public var restoresSettings: Bool

    public init(keepsNewerEntries: Bool = true, restoresSettings: Bool = false) {
        self.keepsNewerEntries = keepsNewerEntries
        self.restoresSettings = restoresSettings
    }
}

public enum RestoreEvent: Sendable, Hashable {
    case waitingForSync
    case savingCurrentState
    case restoring
    case copyingFiles(done: Int, total: Int)
}

public struct RestoreResult: Sendable, Hashable {
    public var keptEntries = 0
    public var restoredFiles = 0
    public var missingFiles = 0
    public var canUndo = false
    public var damagedVault: URL?
}

public enum RestoreOrigin: Sendable, Hashable {
    case place(BackupPlace, StoredBackup)
    case file(URL)
}

public struct RestoreManager: Sendable {
    static let damagedPrefix = "damaged-"

    public let vault: Vault
    let secrets: any SecretStore
    let connector: any BackupConnecting
    let mac: String
    let timeZone: TimeZone
    let clock: @Sendable () -> Date

    public init(vault: Vault, secrets: (any SecretStore)? = nil) {
        let secrets = secrets ?? vault.secrets
        self.init(vault: vault, secrets: secrets, connector: BackupConnector(paths: vault.paths, secrets: secrets))
    }

    init(
        vault: Vault,
        secrets: any SecretStore,
        connector: any BackupConnecting,
        mac: String = MacName.current(),
        timeZone: TimeZone = .current,
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.vault = vault
        self.secrets = secrets
        self.connector = connector
        self.mac = mac
        self.timeZone = timeZone
        self.clock = clock
    }

    private func withStore<Value: Sendable>(_ place: BackupPlace, _ body: (PlaceContents) async throws -> Value) async throws -> Value {
        let store = try await connector.open(place, automatic: false)
        do {
            let value = try await body(PlaceContents(store: store, place: place, timeZone: timeZone))
            await store.close()
            return value
        } catch {
            await store.close()
            throw error
        }
    }

    public func open(_ origin: RestoreOrigin, unlock: BackupUnlock = .keychain, onProgress: @escaping @Sendable (Int64, Int64) -> Void = { _, _ in }) async throws -> OpenedBackup {
        let keyring = BackupKeyring(secrets: secrets)
        switch origin {
        case .file(let url):
            let others = try? await PlaceContents(store: FolderStore(root: url.deletingLastPathComponent()), place: .thisMac, timeZone: timeZone).keyHeaders(home: "")
            return try BackupReader.open(url, inMemory: vault.lock.isOn) { try unlock.key(for: $0, others: others ?? [], keyring: keyring) }
        case .place(let place, let backup):
            return try await withStore(place) { contents in
                let folder = try WorkFolder()
                defer { folder.remove() }
                let copy = folder.file(backup.name)
                try await contents.store.download(backup.path, to: copy) { onProgress(min($0, backup.bytes), backup.bytes) }
                var others: [BackupKeyHeader] = []
                if case .passphrase = unlock {
                    others = (try? await contents.keyHeaders(home: backup.home)) ?? []
                }
                return try BackupReader.open(copy, date: backup.date, inMemory: vault.lock.isOn) { try unlock.key(for: $0, others: others, keyring: keyring) }
            }
        }
    }

    public func preview(_ backup: OpenedBackup, database: AppDatabase?) async throws -> RestorePreview {
        let rows = backup.manifest.rows
        let queue = try backup.openDatabase()
        defer { try? queue.close() }
        var newer: [BackupLogCount] = []
        if let database, let entries = try? await newerEntries(in: database, than: queue, date: backup.date) {
            newer = entries.compactMap { $0.rows.isEmpty ? nil : BackupLogCount(kind: $0.kind, count: $0.rows.count) }
        }
        let files = try await queue.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM activity_file") ?? 0 }
        return RestorePreview(
            date: backup.date,
            mac: backup.manifest.mac,
            isFromThisMac: backup.manifest.mac == mac,
            appVersion: backup.manifest.appVersion,
            isEncrypted: backup.isEncrypted,
            hasSettings: backup.settings != nil,
            firstDay: backup.manifest.firstDay,
            lastDay: backup.manifest.lastDay,
            activities: rows["activity"] ?? 0,
            activityFiles: files,
            logs: BackupLogKind.allCases.compactMap { kind in
                let count = rows[kind.rawValue] ?? 0
                return count == 0 ? nil : BackupLogCount(kind: kind, count: count)
            },
            newerEntries: newer
        )
    }

    public func undoInfo() -> RestoreUndo? {
        BackupState.load(vault.paths).undo.flatMap { $0.isAvailable(clock()) ? $0 : nil }
    }

    public func restore(_ backup: OpenedBackup, from origin: RestoreOrigin, options: RestoreOptions = RestoreOptions(), database: AppDatabase?, onEvent: @escaping @Sendable (RestoreEvent) -> Void = { _ in }) async throws -> RestoreResult {
        let sync = try await waitForSync(onEvent)
        let running = try BackupLock.take(vault.paths)
        defer { withExtendedLifetime((sync, running)) {} }
        return try await replace(with: backup, from: origin, options: options, database: database, savesUndo: true, onEvent: onEvent)
    }

    public func undo(database: AppDatabase?, onEvent: @escaping @Sendable (RestoreEvent) -> Void = { _ in }) async throws -> RestoreResult {
        guard let undo = undoInfo() else {
            throw BackupError.nothingToUndo
        }
        let place = try vault.loadSettings().backupPlace(BackupPlace.thisMacID) ?? .thisMac
        let stored = try await withStore(place) { try await $0.own().backups.first { $0.name == undo.name } }
        guard let stored else {
            throw BackupError.nothingToUndo
        }
        let origin = RestoreOrigin.place(place, stored)
        let backup = try await open(origin)
        defer { backup.discard() }
        let sync = try await waitForSync(onEvent)
        let running = try BackupLock.take(vault.paths)
        defer { withExtendedLifetime((sync, running)) {} }
        let options = RestoreOptions(keepsNewerEntries: true, restoresSettings: undo.restoredSettings)
        let result = try await replace(with: backup, from: origin, options: options, database: database, savesUndo: false, onEvent: onEvent)
        try BackupState.update(vault.paths) { $0.undo = nil }
        return result
    }

    private func waitForSync(_ onEvent: @Sendable (RestoreEvent) -> Void) async throws -> SyncLock {
        var told = false
        while true {
            do {
                return try SyncLock(url: vault.paths.syncLock)
            } catch SyncError.alreadyRunning {
                if !told {
                    onEvent(.waitingForSync)
                    told = true
                }
                try await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func replace(with backup: OpenedBackup, from origin: RestoreOrigin, options: RestoreOptions, database: AppDatabase?, savesUndo: Bool, onEvent: @escaping @Sendable (RestoreEvent) -> Void) async throws -> RestoreResult {
        let settings = try vault.loadSettings()
        let isFresh = settings.historyStart == nil
        let staged = backup.folder.file("staged.sqlite")
        try? FileManager.default.removeItem(at: staged)
        try FileManager.default.copyItem(at: backup.database, to: staged)
        let queue = try DatabaseQueue(path: staged.path, configuration: Configuration(key: backup.databaseKey))
        defer { try? queue.close() }
        try Migrations.migrator.migrate(queue)
        try await queue.write { db in
            try db.execute(sql: "UPDATE activity_file SET path = activity_id || '.zip'")
        }

        var result = RestoreResult()
        let live = database ?? (try? vault.openDatabase())
        var undoName: String?
        if let live, savesUndo, !isFresh {
            onEvent(.savingCurrentState)
            undoName = try await saveCurrentState(live, settings: settings)
        }
        if let live, options.keepsNewerEntries {
            let isDamaged = savesUndo && !isFresh && undoName == nil
            do {
                result.keptEntries = try await keepNewerEntries(from: live, in: queue, after: backup.date)
            } catch where isDamaged {
                result.keptEntries = 0
            }
        }
        if let live, !isFresh {
            let isDamaged = savesUndo && undoName == nil
            do {
                try await keepReadHistory(from: live, in: queue)
            } catch where isDamaged {}
        }
        try Task.checkCancellation()
        onEvent(.restoring)
        if let live {
            try await match(pageSizeOf: live, in: queue)
            try await copy(queue, into: live)
        } else {
            result.damagedVault = try await replaceDamagedVault(with: queue)
        }
        if savesUndo {
            let undo = undoName.map { RestoreUndo(name: $0, restoredAt: clock(), backupDate: backup.date, restoredSettings: options.restoresSettings) }
            try BackupState.update(vault.paths) {
                $0.undo = undo
                for id in $0.places.keys {
                    $0[id].counts = nil
                    $0[id].heldBack = nil
                }
            }
            result.canUndo = undo != nil
        }
        if isFresh || options.restoresSettings {
            try restoreSettings(backup, isFresh: isFresh)
        }
        if isFresh, let key = backup.key, let header = backup.header, settings.backupEncryption == nil {
            try BackupKeyring(secrets: secrets).save(key)
            try vault.updateSettings { $0.backupEncryption = header }
        }
        let target = try live ?? vault.openDatabase()
        try await restoreFiles(backup, from: origin, database: target, result: &result, onEvent: onEvent)
        return result
    }

    private func copy(_ staged: DatabaseQueue, into live: AppDatabase) async throws {
        var attempt = 0
        while true {
            do {
                try staged.backup(to: live.writer)
                break
            } catch let error as DatabaseError where [.SQLITE_BUSY, .SQLITE_LOCKED].contains(error.resultCode) && attempt < 10 {
                attempt += 1
                try await Task.sleep(for: .seconds(1))
            }
        }
        _ = try? await live.writer.writeWithoutTransaction { try $0.checkpoint(.truncate) }
    }

    private func saveCurrentState(_ live: AppDatabase, settings: Settings) async throws -> String? {
        let runner = BackupRunner(vault: vault, database: live, secrets: secrets, connector: connector, mac: mac, timeZone: timeZone, clock: clock)
        do {
            return try await runner.saveCurrentState(settings)
        } catch BackupError.integrityCheckFailed {
            return nil
        } catch let error as DatabaseError where error.resultCode == .SQLITE_CORRUPT || error.resultCode == .SQLITE_NOTADB {
            return nil
        }
    }

    private struct NewerEntries: Sendable {
        let kind: BackupLogKind
        let columns: [String]
        let rows: [[DatabaseValue]]
    }

    private static func entries(_ kind: BackupLogKind, columns: [String], since cutoff: String, in db: Database) throws -> [[DatabaseValue]] {
        try Row.fetchAll(db, sql: "SELECT \(columns.joined(separator: ", ")) FROM \(kind.rawValue) WHERE created_at >= ? ORDER BY id", arguments: [cutoff])
            .map { Array($0.databaseValues) }
    }

    private static func columns(_ kind: BackupLogKind, in db: Database) throws -> [String] {
        guard try db.tableExists(kind.rawValue) else {
            return []
        }
        return try db.columns(in: kind.rawValue).map(\.name).filter { $0 != "id" }
    }

    private func newerEntries(in live: AppDatabase, than saved: DatabaseQueue, date: Date) async throws -> [NewerEntries] {
        let cutoff = Timestamp.iso(date)
        let known = try await saved.read { db in
            try BackupLogKind.allCases.map { kind in
                let columns = try Self.columns(kind, in: db)
                return NewerEntries(kind: kind, columns: columns, rows: columns.isEmpty ? [] : try Self.entries(kind, columns: columns, since: cutoff, in: db))
            }
        }
        return try await live.writer.read { db in
            try known.map { saved in
                let columns = try Self.columns(saved.kind, in: db)
                var remaining = saved.rows
                let shared = saved.columns.compactMap { columns.firstIndex(of: $0) }
                let rows = try Self.entries(saved.kind, columns: columns, since: cutoff, in: db).filter { row in
                    guard shared.count == saved.columns.count, let match = remaining.firstIndex(of: shared.map { row[$0] }) else {
                        return true
                    }
                    remaining.remove(at: match)
                    return false
                }
                return NewerEntries(kind: saved.kind, columns: columns, rows: rows)
            }
        }
    }

    private func keepNewerEntries(from live: AppDatabase, in staged: DatabaseQueue, after date: Date) async throws -> Int {
        let newer = try await newerEntries(in: live, than: staged, date: date)
        return try await staged.write { db in
            var kept = 0
            for entries in newer {
                let marks = Array(repeating: "?", count: entries.columns.count).joined(separator: ", ")
                for row in entries.rows {
                    try db.execute(sql: "INSERT INTO \(entries.kind.rawValue) (\(entries.columns.joined(separator: ", "))) VALUES (\(marks))", arguments: StatementArguments(row))
                    kept += 1
                }
            }
            return kept
        }
    }

    private func keepReadHistory(from live: AppDatabase, in staged: DatabaseQueue) async throws {
        let (columns, rows) = try await live.writer.read { db in
            let columns = try db.columns(in: "ai_read").map(\.name).joined(separator: ", ")
            return (columns, try Row.fetchAll(db, sql: "SELECT \(columns) FROM ai_read").map { Array($0.databaseValues) })
        }
        try await staged.write { db in
            try db.execute(sql: "DELETE FROM ai_read")
            for row in rows {
                let marks = Array(repeating: "?", count: row.count).joined(separator: ", ")
                try db.execute(sql: "INSERT INTO ai_read (\(columns)) VALUES (\(marks))", arguments: StatementArguments(row))
            }
        }
    }

    private func match(pageSizeOf live: AppDatabase, in staged: DatabaseQueue) async throws {
        let wanted = try await live.writer.read { try Int.fetchOne($0, sql: "PRAGMA page_size") ?? 4096 }
        try await staged.writeWithoutTransaction { db in
            if try Int.fetchOne(db, sql: "PRAGMA page_size") != wanted {
                try db.execute(sql: "PRAGMA page_size = \(wanted)")
                try db.execute(sql: "VACUUM")
            }
        }
    }

    private func replaceDamagedVault(with staged: DatabaseQueue) async throws -> URL? {
        let manager = FileManager.default
        let paths = vault.paths
        try paths.prepare()
        var kept: URL?
        let files = ["", "-wal", "-shm"].map { URL(fileURLWithPath: paths.database.path + $0) }.filter { manager.fileExists(atPath: $0.path) }
        if !files.isEmpty {
            let folder = paths.root.appendingPathComponent(Self.damagedPrefix + BackupName.make(clock(), encrypted: false).dropLast(BackupName.suffix.count), isDirectory: true)
            try manager.createDirectory(at: folder, withIntermediateDirectories: true)
            for file in files {
                try manager.moveItem(at: file, to: folder.appendingPathComponent(file.lastPathComponent))
            }
            kept = folder
        }
        try await staged.writeCopy(to: paths.database, key: vault.lock.key())
        return kept
    }

    private func restoreSettings(_ backup: OpenedBackup, isFresh: Bool) throws {
        try vault.updateSettings { settings in
            if let saved = backup.settings {
                settings = settings.restoring(saved)
            }
            if isFresh, settings.historyStart == nil {
                settings.setHistory(.everything)
            }
        }
    }

    private struct NeededFile: Sendable {
        let id: Int
        let bytes: Int64
        let sha256: String
    }

    private func restoreFiles(_ backup: OpenedBackup, from origin: RestoreOrigin, database: AppDatabase, result: inout RestoreResult, onEvent: @escaping @Sendable (RestoreEvent) -> Void) async throws {
        let rows = try await database.writer.read { db in
            try Row.fetchAll(db, sql: "SELECT activity_id, bytes, sha256 FROM activity_file").map {
                NeededFile(id: $0["activity_id"], bytes: $0["bytes"], sha256: $0["sha256"])
            }
        }
        let saved = vault.activityFiles
        let missing = rows.filter { row in
            saved.size(row.id) != row.bytes
        }
        guard !missing.isEmpty else {
            return
        }
        let copied = await copyFiles(missing, backup: backup, origin: origin, onEvent: onEvent)
        let lost = missing.map(\.id).filter { !copied.contains($0) }
        try await database.writer.write { db in
            for id in lost {
                try db.execute(sql: "DELETE FROM activity_file WHERE activity_id = ?", arguments: [id])
            }
        }
        result.restoredFiles = copied.count
        result.missingFiles = lost.count
    }

    private func copyFiles(_ files: [NeededFile], backup: OpenedBackup, origin: RestoreOrigin, onEvent: @escaping @Sendable (RestoreEvent) -> Void) async -> Set<Int> {
        do {
            if let embedded = backup.embeddedFiles {
                return await copyFiles(files, backup: backup, key: nil, onEvent: onEvent) { try embedded.read($0) }
            }
            let folder = backup.isOldFormat ? PlaceContents.oldFilesFolder : PlaceContents.filesFolder
            switch origin {
            case .file(let url):
                let store = FolderStore(root: url.deletingLastPathComponent())
                return await copyFiles(files, backup: backup, key: backup.key, onEvent: onEvent) {
                    try await fetch(StorePath.join(folder, $0), from: store, backup: backup)
                }
            case .place(let place, let stored):
                return try await withStore(place) { contents in
                    await copyFiles(files, backup: backup, key: backup.key, onEvent: onEvent) {
                        try await fetch(StorePath.join(stored.home, folder, $0), from: contents.store, backup: backup)
                    }
                }
            }
        } catch {
            return []
        }
    }

    private func fetch(_ path: String, from store: any BackupStore, backup: OpenedBackup) async throws -> Data? {
        let download = backup.folder.file("activity-download")
        defer { try? FileManager.default.removeItem(at: download) }
        try await store.download(path, to: download)
        guard let key = backup.key else {
            return try Data(contentsOf: download)
        }
        return try BackupCrypto.isEncrypted(download) ? BackupCrypto.decrypt(download, key: key) : nil
    }

    private func copyFiles(_ files: [NeededFile], backup: OpenedBackup, key: BackupKey?, onEvent: @escaping @Sendable (RestoreEvent) -> Void, fetch: (String) async throws -> Data?) async -> Set<Int> {
        let known = Dictionary(backup.manifest.activityFiles.map { ($0.id, $0) }) { first, _ in first }
        let saved = vault.activityFiles
        var copied = Set<Int>()
        for (index, file) in files.enumerated() {
            guard !Task.isCancelled else {
                break
            }
            onEvent(.copyingFiles(done: index, total: files.count))
            let name = backup.isOldFormat ? "\(file.id).zip" : known[file.id]?.storedName(key: key)
            guard let name else {
                continue
            }
            do {
                guard let data = try await fetch(name), sha256Hex(data) == known[file.id]?.sha256 ?? file.sha256 else {
                    continue
                }
                try saved.write(data, id: file.id)
                copied.insert(file.id)
            } catch BackupStoreError.unreachable {
                break
            } catch {
                continue
            }
        }
        return copied
    }
}
