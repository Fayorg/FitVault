import BackupStores
import Foundation
import GarminConnectWeb
import GarminPersonalAPI
import GRDB
@testable import FitVaultCore

struct FakeConnector: BackupConnecting {
    let paths: Paths
    let root: URL
    let failure = Locked<(any Error)?>(nil)
    let opened = Locked<[String]>([])

    func open(_ place: BackupPlace, automatic: Bool) async throws -> any BackupStore {
        opened.withValue { $0.append(place.id) }
        switch place.kind {
        case .thisMac:
            return FolderStore(root: paths.backups)
        case .folder:
            return FolderStore(root: URL(fileURLWithPath: place.path ?? "", isDirectory: true))
        default:
            if let failure = failure.current {
                throw failure
            }
            return FolderStore(root: root)
        }
    }
}

struct BackupBench {
    static let utc = TimeZone(identifier: "UTC")!
    static let testIterations = 1000

    let vault: Vault
    let database: AppDatabase
    let keychain: MemorySecretStore
    let clock: Locked<Date>
    let remote: URL
    let connector: FakeConnector
    let mac: String

    init(mac: String = "Test Mac", today: String = "2026-12-14", remote: URL? = nil, history: Bool = true) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("fitvault-tests-\(UUID().uuidString)", isDirectory: true)
        keychain = MemorySecretStore()
        vault = Vault(paths: Paths(root: root), keychain: keychain, connectWebStore: InMemoryConnectWebSessionStore())
        database = try vault.openDatabase()
        clock = Locked(TestVault.noon(today))
        self.mac = mac
        self.remote = remote ?? root.appendingPathComponent("remote", isDirectory: true)
        try FileManager.default.createDirectory(at: self.remote, withIntermediateDirectories: true)
        connector = FakeConnector(paths: vault.paths, root: self.remote)
        if history {
            try vault.updateSettings {
                $0.historyStart = CalendarDate("2026-01-01")
                $0.historyChoice = .custom
            }
        }
    }

    var paths: Paths { vault.paths }

    var secrets: any SecretStore { vault.secrets }

    func setToday(_ day: String) {
        clock.withValue { $0 = TestVault.noon(day) }
    }

    func advance(_ seconds: TimeInterval) {
        clock.withValue { $0 += seconds }
    }

    var runner: BackupRunner {
        let clock = clock
        return BackupRunner(vault: vault, database: database, secrets: secrets, connector: connector, mac: mac, timeZone: Self.utc, clock: { clock.current })
    }

    var restorer: RestoreManager {
        let clock = clock
        return RestoreManager(vault: vault, secrets: secrets, connector: connector, mac: mac, timeZone: Self.utc, clock: { clock.current })
    }

    var places: BackupPlaces {
        let connector = connector
        return BackupPlaces(vault: vault, secrets: secrets, mac: mac) { _ in connector }
    }

    var encryption: BackupEncryption {
        BackupEncryption(vault: vault, secrets: secrets, iterations: Self.testIterations)
    }

    func addRemote(id: String = "nas", encrypted: Bool = false, schedule: BackupSchedule = .daily) throws {
        var place = BackupPlace(id: id, kind: .smb, name: "Home NAS", schedule: schedule, encrypted: encrypted)
        place.addedAt = clock.current
        let added = place
        try vault.updateSettings { $0.setBackupPlace(added) }
    }

    func files(_ folder: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
    }

    func remoteFiles(_ path: String = "FitVault/Test Mac") -> [String] {
        files(remote.appendingPathComponent(path))
    }

    var state: BackupState {
        BackupState.load(paths)
    }

    func seed(days: Int = 20) async throws {
        try await database.writer.write { db in
            for offset in 0..<days {
                let day = CalendarDate("2026-11-25")!.adding(days: offset).description
                try db.execute(sql: "INSERT INTO daily_summary (date, steps, total_kcal, resting_hr) VALUES (?, ?, 2500, 52)", arguments: [day, 9000 + offset])
            }
            for id in [7, 8] {
                try db.execute(sql: "INSERT INTO activity (id, date, start_local, type_key, name, duration_s) VALUES (?, '2026-12-10', '2026-12-10T18:00:00', 'running', 'Run', 1800)", arguments: [id])
            }
            try db.execute(sql: "INSERT INTO meal_log (date, description, kcal, created_at) VALUES ('2026-12-10', 'Rice', 700, '2026-12-10T12:00:00Z')")
        }
        for id in [7, 8] {
            try await addActivityFile(id, Data("activity file \(id)".utf8))
        }
    }

    func addActivityFile(_ id: Int, _ data: Data) async throws {
        try data.write(to: paths.activityFile(id: id))
        try await database.writer.write { db in
            try db.execute(sql: "INSERT INTO activity_file (activity_id, path, bytes, sha256, downloaded_at) VALUES (?, ?, ?, ?, 'now')", arguments: [id, "\(id).zip", data.count, sha256Hex(data)])
        }
    }

    func count(_ table: String) async throws -> Int {
        try await database.writer.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM \(table)") ?? 0 }
    }

    func newest(_ id: String = BackupPlace.thisMacID) async throws -> RestoreOrigin {
        let place = try vault.loadSettings().backupPlace(id)!
        return .place(place, try await places.backups(in: place).first!)
    }

    func oldBackup(in folder: URL, day: String) async throws -> URL {
        let file = folder.appendingPathComponent("fitvault-\(day.replacingOccurrences(of: "-", with: ""))-120000.sqlite")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("activities"), withIntermediateDirectories: true)
        try await database.writer.vacuum(into: file.path)
        for id in [7, 8] {
            let target = folder.appendingPathComponent("activities/\(id).zip")
            try? FileManager.default.removeItem(at: target)
            try FileManager.default.copyItem(at: paths.activityFile(id: id), to: target)
        }
        try Data("{\"syncIntervalHours\":3}".utf8).write(to: folder.appendingPathComponent("settings.json"))
        return file
    }
}
