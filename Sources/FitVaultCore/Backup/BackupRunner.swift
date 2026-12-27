import BackupStores
import Foundation

public enum BackupEvent: Sendable, Hashable {
    case preparing
    case connecting(String)
    case copying(String, sent: Int64, total: Int64)
    case copyingFiles(String, done: Int, total: Int)
    case checking(String)
    case finished(String)
    case failed(String, BackupProblem)
}

public struct BackupOutcome: Sendable, Hashable {
    public let place: BackupPlace
    public let name: String
    public let bytes: Int64
    public let uploadedFiles: Int
    public let removed: Int
    public let heldBack: Bool
    public let checked: Bool
}

public struct BackupReport: Sendable, Hashable {
    public var outcomes: [BackupOutcome] = []
    public var problems: [String: BackupProblem] = [:]
}

enum BackupLock {
    static func take(_ paths: Paths) throws -> SyncLock {
        do {
            return try SyncLock(url: paths.backupLock)
        } catch SyncError.alreadyRunning {
            throw BackupError.busy
        }
    }
}

public struct BackupRunner: Sendable {
    public let vault: Vault
    public let database: AppDatabase
    let secrets: any SecretStore
    let connector: any BackupConnecting
    let mac: String
    let timeZone: TimeZone
    let clock: @Sendable () -> Date

    static let checkInterval: TimeInterval = 30 * 86400

    public init(vault: Vault, database: AppDatabase, secrets: (any SecretStore)? = nil) {
        let secrets = secrets ?? vault.secrets
        self.init(vault: vault, database: database, secrets: secrets, connector: BackupConnector(paths: vault.paths, secrets: secrets))
    }

    init(
        vault: Vault,
        database: AppDatabase,
        secrets: any SecretStore,
        connector: any BackupConnecting,
        mac: String = MacName.current(),
        timeZone: TimeZone = .current,
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.vault = vault
        self.database = database
        self.secrets = secrets
        self.connector = connector
        self.mac = mac
        self.timeZone = timeZone
        self.clock = clock
    }

    public func run(_ places: [String]? = nil, automatic: Bool = false, onEvent: @escaping @Sendable (BackupEvent) -> Void = { _ in }) async throws -> BackupReport {
        let lock = try BackupLock.take(vault.paths)
        defer { withExtendedLifetime(lock) {} }
        WorkFolder.removeOld()
        let settings = try vault.loadSettings()
        let chosen = settings.backupPlaces.filter { places?.contains($0.id) ?? true }
        let package = PackageCache()
        defer { package.remove() }
        var report = BackupReport()
        for place in chosen {
            try Task.checkCancellation()
            let started = clock()
            onEvent(.connecting(place.id))
            do {
                let outcome = try await backUp(to: place, settings: settings, package: package, automatic: automatic, onEvent: onEvent)
                report.outcomes.append(outcome)
                onEvent(.finished(place.id))
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                let problem = BackupProblem(error)
                report.problems[place.id] = problem
                try BackupState.update(vault.paths) {
                    $0[place.id].lastAttemptAt = started
                    $0[place.id].problem = problem
                }
                onEvent(.failed(place.id, problem))
            }
        }
        return report
    }

    final class PackageCache: @unchecked Sendable {
        private(set) var package: BackupPackage?

        func get(_ make: () async throws -> BackupPackage) async throws -> BackupPackage {
            if let package {
                return package
            }
            let made = try await make()
            package = made
            return made
        }

        func remove() {
            package?.folder.remove()
        }
    }

    func encryptionKey(_ place: BackupPlace, settings: Settings) throws -> (BackupKey, BackupKeyHeader)? {
        guard place.encrypted || vault.lock.isOn else {
            return nil
        }
        guard let header = settings.backupEncryption else {
            throw BackupError.encryptionNotSetUp
        }
        guard let key = try BackupKeyring(secrets: secrets).key(header.keyID) else {
            throw BackupError.keyMissing
        }
        return (key, header)
    }

    func ready(_ place: BackupPlace, store: any BackupStore) async throws -> BackupPlace {
        let contents = PlaceContents(store: store, place: place, timeZone: timeZone)
        guard !place.isReady else {
            try await contents.checkMarker()
            return place
        }
        let id = try BackupPlaces(vault: vault, secrets: secrets).vaultID()
        let prepared = try await contents.prepared(vaultID: id, mac: mac)
        try vault.updateSettings {
            if $0.backupPlace(prepared.id) != nil {
                $0.setBackupPlace(prepared)
            }
        }
        return prepared
    }

    private func backUp(to unprepared: BackupPlace, settings: Settings, package: PackageCache, automatic: Bool, onEvent: @escaping @Sendable (BackupEvent) -> Void) async throws -> BackupOutcome {
        let lock = try encryptionKey(unprepared, settings: settings)
        let store = try await connector.open(unprepared, automatic: automatic)
        do {
            let place = try await ready(unprepared, store: store)
            onEvent(.preparing)
            let made = try await package.get {
                try await BackupArchive.make(database: database, files: vault.activityFiles, settings: settings, date: freeDate(), mac: mac)
            }
            let outcome = try await copy(made, to: PlaceContents(store: store, place: place, timeZone: timeZone), settings: settings, lock: lock, onEvent: onEvent)
            await store.close()
            return outcome
        } catch {
            await store.close()
            throw error
        }
    }

    private func freeDate() -> Date {
        let now = clock()
        let undo = BackupState.load(vault.paths).undo.flatMap { BackupName.parse($0.name)?.date }
        guard let undo, abs(now.timeIntervalSince(undo)) < 1 else {
            return now
        }
        return undo.addingTimeInterval(1)
    }

    private func copy(_ package: BackupPackage, to contents: PlaceContents, settings: Settings, lock: (key: BackupKey, header: BackupKeyHeader)?, onEvent: @escaping @Sendable (BackupEvent) -> Void) async throws -> BackupOutcome {
        let place = contents.place
        let started = clock()
        let state = BackupState.load(vault.paths)
        let counts = BackupCounts(package.manifest)
        let heldBack = state[place.id].counts.map(counts.isFarBelow) ?? false

        let name = try await upload(package, to: contents, lock: lock, onEvent: onEvent)
        let uploaded = try await uploadActivityFiles(package.manifest.activityFiles, to: contents, key: lock, folder: package.folder, onEvent: onEvent)
        if let lock, state[place.id].keyStamp != lock.header.stamp {
            try await saveKeys(lock.header, to: contents)
        }
        let kept = try await prune(contents, settings: settings, deletes: !heldBack, protected: state.undo)
        let path = StorePath.join(place.home, name)
        let checkDue = state[place.id].checkedAt.map { started.timeIntervalSince($0) >= Self.checkInterval } ?? true
        if checkDue {
            onEvent(.checking(place.id))
            try await check(path, in: contents.store, key: lock?.key)
        }
        try BackupState.update(vault.paths) {
            var current = $0[place.id]
            current.lastSuccessAt = started
            current.lastAttemptAt = started
            current.problem = nil
            current.backups = kept.count
            current.bytes = kept.bytes
            current.heldBack = heldBack ? true : nil
            current.keyStamp = lock?.header.stamp
            if !heldBack {
                current.counts = counts
            }
            if checkDue {
                current.checkedAt = started
            }
            $0[place.id] = current
        }
        let bytes = BackupArchive.size(try file(package, lock: lock))
        return BackupOutcome(place: place, name: name, bytes: bytes, uploadedFiles: uploaded, removed: kept.removed, heldBack: heldBack, checked: checkDue)
    }

    private func file(_ package: BackupPackage, lock: (key: BackupKey, header: BackupKeyHeader)?) throws -> URL {
        guard let lock else {
            return try package.readable()
        }
        return try package.encrypted(key: lock.key, header: lock.header)
    }

    private func upload(_ package: BackupPackage, to contents: PlaceContents, lock: (key: BackupKey, header: BackupKeyHeader)?, onEvent: @escaping @Sendable (BackupEvent) -> Void) async throws -> String {
        let place = contents.place
        let file = try file(package, lock: lock)
        let total = BackupArchive.size(file)
        let name = BackupName.make(package.manifest.date ?? clock(), encrypted: lock != nil)
        onEvent(.copying(place.id, sent: 0, total: total))
        try await contents.store.upload(file, to: StorePath.join(place.home, name)) { sent in
            onEvent(.copying(place.id, sent: min(sent, total), total: total))
        }
        return name
    }

    private func uploadActivityFiles(_ files: [BackupManifest.ActivityFile], to contents: PlaceContents, key lock: (key: BackupKey, header: BackupKeyHeader)?, folder: WorkFolder, onEvent: @escaping @Sendable (BackupEvent) -> Void) async throws -> Int {
        guard !files.isEmpty else {
            return 0
        }
        let present = Set(try await contents.store.list(contents.files).map(\.name))
        let missing = files.filter { !present.contains($0.storedName(key: lock?.key)) }
        for (index, file) in missing.enumerated() {
            try Task.checkCancellation()
            onEvent(.copyingFiles(contents.place.id, done: index, total: missing.count))
            guard let lock, vault.lock.isOn else {
                try await uploadActivityFile(vault.paths.activityFile(id: file.id), file: file, to: contents, lock: lock, folder: folder)
                continue
            }
            let encrypted = folder.file("activity" + BackupName.suffix)
            try BackupCrypto.encrypt(vault.activityFiles.read(file.id), to: encrypted, key: lock.key, header: lock.header)
            try await contents.store.upload(encrypted, to: StorePath.join(contents.files, file.storedName(key: lock.key)))
        }
        return missing.count
    }

    private func uploadActivityFile(_ source: URL, file: BackupManifest.ActivityFile, to contents: PlaceContents, lock: (key: BackupKey, header: BackupKeyHeader)?, folder: WorkFolder) async throws {
        let target = StorePath.join(contents.files, file.storedName(key: lock?.key))
        guard let lock else {
            return try await contents.store.upload(source, to: target)
        }
        let encrypted = folder.file("activity" + BackupName.suffix)
        try BackupCrypto.encrypt(source, to: encrypted, key: lock.key, header: lock.header)
        try await contents.store.upload(encrypted, to: target)
    }

    private func saveKeys(_ header: BackupKeyHeader, to contents: PlaceContents) async throws {
        let others = try await contents.keyHeaders(home: contents.place.home).filter { $0.keyID != header.keyID }
        try await contents.write(KeyFile(keys: [header] + others), to: StorePath.join(contents.place.home, PlaceContents.keysName))
    }

    private func prune(_ contents: PlaceContents, settings: Settings, deletes: Bool, protected undo: RestoreUndo?) async throws -> (count: Int, bytes: Int64, removed: Int) {
        let (backups, leftovers) = try await contents.own()
        guard deletes else {
            return (backups.count, backups.reduce(0) { $0 + $1.bytes }, 0)
        }
        let keep = BackupRetention.retained(
            backups.map(\.date),
            daily: max(1, contents.place.keepDaily ?? settings.backupDailyRetention),
            weekly: max(0, contents.place.keepWeekly ?? settings.backupWeeklyRetention),
            calendar: BackupRetention.calendar(timeZone)
        )
        var kept: [StoredBackup] = []
        var removed = 0
        for (index, backup) in backups.enumerated() {
            let isUndo = contents.place.kind == .thisMac && undo?.name == backup.name && undo?.isAvailable(clock()) == true
            if keep.contains(index) || isUndo {
                kept.append(backup)
            } else {
                try await contents.store.delete(backup.path)
                removed += 1
            }
        }
        for leftover in leftovers {
            try await contents.store.delete(leftover)
        }
        if contents.place.kind == .thisMac, removed > 0, !kept.contains(where: \.isOldFormat) {
            try await removeOldFiles(contents)
        }
        return (kept.count, kept.reduce(0) { $0 + $1.bytes }, removed)
    }

    private func removeOldFiles(_ contents: PlaceContents) async throws {
        for item in try await contents.store.list(PlaceContents.oldFilesFolder) where !item.isFolder && item.name.hasSuffix(".zip") {
            try await contents.store.delete(StorePath.join(PlaceContents.oldFilesFolder, item.name))
        }
        if let settings = try await contents.store.read(BackupArchive.settings), String(decoding: settings, as: UTF8.self).contains("syncIntervalHours") {
            try await contents.store.delete(BackupArchive.settings)
        }
    }

    private func check(_ path: String, in store: any BackupStore, key: BackupKey?) async throws {
        let folder = try WorkFolder()
        defer { folder.remove() }
        let copy = folder.file("check" + BackupName.suffix)
        try await store.download(path, to: copy)
        try BackupReader.open(copy, inMemory: vault.lock.isOn) { _ in key }.discard()
    }

    func saveCurrentState(_ settings: Settings) async throws -> String {
        let place = settings.backupPlace(BackupPlace.thisMacID) ?? .thisMac
        let lock = vault.lock.isOn ? try encryptionKey(place, settings: settings) : try? encryptionKey(place, settings: settings)
        let store = try await connector.open(place, automatic: false)
        let package = try await BackupArchive.make(database: database, files: vault.activityFiles, settings: settings, date: clock(), mac: mac)
        defer { package.folder.remove() }
        let contents = PlaceContents(store: store, place: place, timeZone: timeZone)
        let name = try await upload(package, to: contents, lock: lock) { _ in }
        _ = try await uploadActivityFiles(package.manifest.activityFiles, to: contents, key: lock, folder: package.folder) { _ in }
        return name
    }

    public func saveCopy(to file: URL, encrypted: Bool) async throws {
        let settings = try vault.loadSettings()
        let package = try await BackupArchive.make(database: database, files: vault.activityFiles, settings: settings, date: clock(), mac: mac, embedsActivityFiles: true)
        defer { package.folder.remove() }
        let source: URL
        if encrypted || vault.lock.isOn {
            var place = BackupPlace.thisMac
            place.encrypted = true
            guard let lock = try encryptionKey(place, settings: settings) else {
                throw BackupError.encryptionNotSetUp
            }
            source = try package.encrypted(key: lock.0, header: lock.1)
        } else {
            source = try package.readable()
        }
        let folder = FolderStore(root: file.deletingLastPathComponent())
        try await folder.upload(source, to: file.lastPathComponent)
    }

    public func hasReadableBackups(in place: BackupPlace) async throws -> Bool {
        let store = try await connector.open(place, automatic: false)
        do {
            let contents = PlaceContents(store: store, place: place, timeZone: timeZone)
            let backups = place.isReady ? try await contents.own().backups : []
            await store.close()
            return backups.contains { !$0.isEncrypted }
        } catch {
            await store.close()
            throw error
        }
    }

    public func encryptReadableBackups(in placeID: String, onProgress: @escaping @Sendable (Int, Int) -> Void = { _, _ in }) async throws -> Int {
        let running = try BackupLock.take(vault.paths)
        defer { withExtendedLifetime(running) {} }
        let settings = try vault.loadSettings()
        guard let place = settings.backupPlace(placeID) else {
            throw BackupError.unknownPlace(placeID)
        }
        guard place.isReady, let lock = try encryptionKey(place, settings: settings) else {
            return 0
        }
        let store = try await connector.open(place, automatic: false)
        do {
            let contents = PlaceContents(store: store, place: place, timeZone: timeZone)
            try await contents.checkMarker()
            let count = try await encryptReadable(contents, lock: lock, onProgress: onProgress)
            let kept = try await contents.own().backups
            try BackupState.update(vault.paths) {
                $0[place.id].backups = kept.count
                $0[place.id].bytes = kept.reduce(0) { $0 + $1.bytes }
                if place.kind == .thisMac, let undo = $0.undo, let (date, _) = BackupName.parse(undo.name) {
                    $0.undo?.name = BackupName.make(date, encrypted: true)
                }
            }
            await store.close()
            return count
        } catch {
            await store.close()
            throw error
        }
    }

    private func encryptReadable(_ contents: PlaceContents, lock: (BackupKey, BackupKeyHeader), onProgress: @Sendable (Int, Int) -> Void) async throws -> Int {
        let store = contents.store
        let folder = try WorkFolder()
        defer { folder.remove() }
        try await saveKeys(lock.1, to: contents)
        let backups = try await contents.own().backups.filter { !$0.isEncrypted }
        let hasOld = backups.contains(where: \.isOldFormat)
        let oldFiles = hasOld ? try await store.list(PlaceContents.oldFilesFolder).filter { !$0.isFolder && Int($0.name.dropLast(4)) != nil && $0.name.hasSuffix(".zip") } : []
        let readable = try await store.list(contents.files).filter { $0.name.range(of: #"^\d+-[0-9a-f]{12}\.zip$"#, options: .regularExpression) != nil }
        var present = Set(try await store.list(contents.files).map(\.name))
        let total = backups.count + oldFiles.count + readable.count
        var done = 0
        var described: [BackupManifest.ActivityFile] = []
        let paths = oldFiles.map { (StorePath.join(PlaceContents.oldFilesFolder, $0.name), $0.name.dropLast(4)) }
            + readable.map { (StorePath.join(contents.files, $0.name), $0.name.prefix { $0 != "-" }) }
        for (index, (path, number)) in paths.enumerated() {
            try Task.checkCancellation()
            onProgress(done, total)
            let copy = folder.file("activity.zip")
            try await store.download(path, to: copy)
            let file = BackupManifest.ActivityFile(id: Int(number) ?? 0, bytes: BackupArchive.size(copy), sha256: try FileDigest.hex(copy))
            if index < oldFiles.count {
                described.append(file)
            }
            let name = file.storedName(key: lock.0)
            if !present.contains(name) {
                try await uploadActivityFile(copy, file: file, to: contents, lock: lock, folder: folder)
                present.insert(name)
            }
            done += 1
        }
        for backup in backups {
            try Task.checkCancellation()
            onProgress(done, total)
            var source = folder.file("readable")
            try await store.download(backup.path, to: source)
            if backup.isOldFormat {
                let copy = folder.file("snapshot.sqlite")
                try? FileManager.default.removeItem(at: copy)
                try FileManager.default.moveItem(at: source, to: copy)
                source = try BackupArchive.package(copy, settings: nil, activityFiles: described, sources: nil, date: backup.date, mac: mac, in: folder).readable()
            }
            let encrypted = folder.file("encrypted")
            try BackupCrypto.encrypt(source, to: encrypted, key: lock.0, header: lock.1)
            try await store.upload(encrypted, to: StorePath.join(contents.place.home, BackupName.make(backup.date, encrypted: true)))
            try await store.delete(backup.path)
            done += 1
        }
        for (path, _) in paths {
            try await store.delete(path)
        }
        if hasOld, let settings = try await store.read(BackupArchive.settings), String(decoding: settings, as: UTF8.self).contains("syncIntervalHours") {
            try await store.delete(BackupArchive.settings)
        }
        return backups.count
    }
}
