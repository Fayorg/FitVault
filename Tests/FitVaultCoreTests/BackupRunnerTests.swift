import BackupStores
import Foundation
import GarminPersonalAPI
import GRDB
import Testing
@testable import FitVaultCore

@Suite("Backups")
struct BackupRunnerTests {
    @Test("Retention keeps 14 daily and 8 weekly backups")
    func retention() {
        let calendar = BackupRetention.calendar(BackupBench.utc)
        let start = TestVault.noon("2026-12-14")
        var dates: [Date] = []
        for day in 0..<120 {
            dates.append(start.addingTimeInterval(Double(-day) * 86400))
            dates.append(start.addingTimeInterval(Double(-day) * 86400 - 3600))
        }
        let keep = BackupRetention.retained(dates, daily: 14, weekly: 8, calendar: calendar)
        let kept = keep.map { dates[$0] }.sorted(by: >)
        #expect(kept.first == start)
        #expect(kept.count == 14 + 5)
        #expect(kept.last! > start.addingTimeInterval(-8 * 7 * 86400))
        #expect(BackupRetention.retained([], daily: 14, weekly: 8, calendar: calendar).isEmpty)
    }

    @Test("File names carry the date and whether the backup is encrypted")
    func names() throws {
        let date = TestVault.noon("2026-12-14")
        #expect(BackupName.make(date, encrypted: false) == "2026-12-14T120000Z.fitvault")
        #expect(BackupName.make(date, encrypted: true) == "2026-12-14T120000Z-encrypted.fitvault")
        #expect(BackupName.parse("2026-12-14T120000Z.fitvault")?.date == date)
        #expect(BackupName.parse("2026-12-14T120000Z-encrypted.fitvault")?.encrypted == true)
        #expect(BackupName.parse("notes.fitvault") == nil)
        #expect(BackupName.parseOld("fitvault-20261214-120000.sqlite", timeZone: BackupBench.utc) == date)
        #expect(MacName.clean("Zoë's MacBook Pro (2)") == "Zoes MacBook Pro 2")
        #expect(MacName.clean("🏃") == "Mac")
    }

    @Test("One backup goes to every place, with each activity file once")
    func severalPlaces() async throws {
        let bench = try BackupBench()
        try await bench.seed()
        try bench.addRemote()
        let first = try await bench.runner.run()
        #expect(first.problems.isEmpty)
        #expect(first.outcomes.map(\.place.id) == ["this-mac", "nas"])
        #expect(first.outcomes.allSatisfy { $0.uploadedFiles == 2 && $0.checked })
        #expect(bench.files(bench.paths.backups) == ["2026-12-14T120000Z.fitvault", "files"])
        #expect(bench.remoteFiles() == ["2026-12-14T120000Z.fitvault", "files", "mac.json"])
        #expect(bench.remoteFiles("FitVault") == ["Test Mac", "fitvault.json"])
        #expect(bench.remoteFiles("FitVault/Test Mac/files").count == 2)

        bench.setToday("2026-12-15")
        try await bench.addActivityFile(9, Data("new".utf8))
        let second = try await bench.runner.run()
        #expect(second.outcomes.allSatisfy { $0.uploadedFiles == 1 && !$0.checked })
        #expect(bench.state["nas"].backups == 2)
        #expect(bench.state["nas"].lastSuccessAt == TestVault.noon("2026-12-15"))
        #expect(bench.state["nas"].checkedAt == TestVault.noon("2026-12-14"))

        bench.setToday("2027-01-20")
        #expect(try await bench.runner.run(["nas"]).outcomes.map(\.checked) == [true])
    }

    @Test("A readable backup is a normal zip whose settings leave out this Mac's places")
    func contents() async throws {
        let bench = try BackupBench()
        try await bench.seed()
        try bench.addRemote()
        try bench.vault.updateSettings { $0.watchName = "My watch" }
        _ = try await bench.runner.run(["this-mac"])
        let zip = bench.paths.backups.appendingPathComponent("2026-12-14T120000Z.fitvault")
        #expect(Set(try Archive.entries(zip)) == ["fitvault.sqlite", "manifest.json", "settings.json"])
        let opened = try BackupReader.open(zip) { _ in nil }
        defer { opened.discard() }
        #expect(opened.manifest.rows["daily_summary"] == 20)
        #expect(opened.manifest.firstDay == "2026-11-25")
        #expect(opened.manifest.lastDay == "2026-12-14")
        #expect(opened.manifest.activityFiles.map(\.id) == [7, 8])
        #expect(opened.manifest.databaseVersion == "v4-sleep-stage")
        #expect(opened.settings?.historyStart == CalendarDate("2026-01-01"))
        #expect(opened.settings?.backupPlaces == [.thisMac])
        #expect(opened.settings?.watchName == nil)
    }

    @Test("Encrypted places hold nothing readable")
    func encrypted() async throws {
        let bench = try BackupBench()
        try await bench.seed()
        try bench.addRemote(encrypted: true)
        #expect(try await bench.runner.run(["nas"]).problems["nas"]?.kind == .needsYou)
        let key = BackupKey.random()
        try bench.encryption.turnOn(key, password: .password("correct horse battery"))
        let report = try await bench.runner.run(["nas"])
        #expect(report.problems.isEmpty)
        #expect(bench.remoteFiles() == ["2026-12-14T120000Z-encrypted.fitvault", "files", "keys.json", "mac.json"])
        for name in bench.remoteFiles("FitVault/Test Mac/files") {
            #expect(!name.hasPrefix("7") || name.count > 20)
            #expect(try BackupCrypto.isEncrypted(bench.remote.appendingPathComponent("FitVault/Test Mac/files/\(name)")))
        }
        let file = bench.remote.appendingPathComponent("FitVault/Test Mac/2026-12-14T120000Z-encrypted.fitvault")
        #expect(throws: BackupError.self) {
            _ = try BackupReader.open(file) { _ in nil }
        }
        let opened = try BackupReader.open(file) { try $0.unlock(passphrase: "correct horse battery") }
        #expect(opened.key == key)
        opened.discard()
        let text = try String(contentsOf: bench.paths.settings, encoding: .utf8)
        #expect(!text.contains(key.secret.base64EncodedString()))
    }

    @Test("Old backups are removed after a new one, but not when the vault suddenly shrinks")
    func pruning() async throws {
        let bench = try BackupBench()
        try await bench.seed()
        try bench.vault.updateSettings {
            $0.backupDailyRetention = 2
            $0.backupWeeklyRetention = 0
        }
        for day in ["2026-12-14", "2026-12-15", "2026-12-16"] {
            bench.setToday(day)
            _ = try await bench.runner.run()
        }
        #expect(bench.files(bench.paths.backups) == ["2026-12-15T120000Z.fitvault", "2026-12-16T120000Z.fitvault", "files"])

        try await bench.database.writer.write { try $0.execute(sql: "DELETE FROM daily_summary WHERE date > '2026-11-26'") }
        bench.setToday("2026-12-17")
        let held = try await bench.runner.run()
        #expect(held.outcomes.first?.heldBack == true)
        #expect(bench.state["this-mac"].backups == 3)
        #expect(BackupPlanner.notices(try bench.vault.loadSettings(), state: bench.state, now: bench.clock.current).map(\.kind) == [.heldBack])
        bench.setToday("2026-12-18")
        #expect(try await bench.runner.run().outcomes.first?.heldBack == true)

        try bench.places.acceptSmallerVault()
        bench.setToday("2026-12-19")
        #expect(try await bench.runner.run().outcomes.first?.removed == 3)
        #expect(bench.state["this-mac"].backups == 2)
    }

    @Test("Each place can keep its own number of backups")
    func ownRetention() async throws {
        let bench = try BackupBench()
        try await bench.seed()
        try bench.addRemote()
        try bench.vault.updateSettings {
            var place = $0.backupPlace("nas")!
            place.keepDaily = 1
            place.keepWeekly = 0
            $0.setBackupPlace(place)
        }
        for day in ["2026-12-14", "2026-12-15", "2026-12-16"] {
            bench.setToday(day)
            _ = try await bench.runner.run()
        }
        #expect(bench.state["this-mac"].backups == 3)
        #expect(bench.state["nas"].backups == 1)
    }

    @Test("A place that fails doesn't stop the others")
    func failingPlace() async throws {
        let bench = try BackupBench()
        try await bench.seed()
        try bench.addRemote()
        bench.connector.failure.withValue { $0 = BackupStoreError.unreachable("nas.local can't be reached right now.") }
        let report = try await bench.runner.run()
        #expect(report.outcomes.map(\.place.id) == ["this-mac"])
        #expect(report.problems["nas"] == BackupProblem(kind: .waiting, message: "nas.local can't be reached right now."))
        #expect(bench.state["nas"].lastSuccessAt == nil)
        bench.connector.failure.withValue { $0 = nil }
        _ = try await bench.runner.run(["nas"])
        #expect(bench.state["nas"].problem == nil)
        #expect(bench.remoteFiles().contains("2026-12-14T120000Z.fitvault"))
    }

    @Test("Nothing is written to a device that isn't the place that was added")
    func wrongDevice() async throws {
        let bench = try BackupBench()
        try await bench.seed()
        try bench.addRemote()
        _ = try await bench.runner.run(["nas"])
        let marker = bench.remote.appendingPathComponent("FitVault/fitvault.json")
        try Data(#"{"format":1,"id":"someone-else"}"#.utf8).write(to: marker)
        bench.setToday("2026-12-15")
        let report = try await bench.runner.run(["nas"])
        #expect(report.problems["nas"]?.kind == .needsYou)
        #expect(bench.remoteFiles().filter { $0.hasSuffix(".fitvault") }.count == 1)
        try FileManager.default.removeItem(at: marker)
        #expect(try await bench.runner.run(["nas"]).problems["nas"]?.message.contains("any more") == true)
        let place = try #require(try bench.vault.loadSettings().backupPlace("nas"))
        try await bench.places.save(place, secret: nil, startsOver: true)
        #expect(try await bench.runner.run(["nas"]).problems.isEmpty)
        #expect(bench.remoteFiles().filter { $0.hasSuffix(".fitvault") }.count == 2)
    }

    @Test("Two Macs with the same name keep separate folders")
    func sameName() async throws {
        let first = try BackupBench()
        let second = try BackupBench(remote: first.remote)
        for bench in [first, second] {
            try await bench.seed()
            try bench.addRemote()
            _ = try await bench.runner.run(["nas"])
        }
        #expect(first.remoteFiles("FitVault") == ["Test Mac", "Test Mac 2", "fitvault.json"])
        let place = try #require(try second.vault.loadSettings().backupPlace("nas"))
        let backups = try await second.places.backups(in: place)
        #expect(backups.map(\.mac).sorted { ($0 ?? "") < ($1 ?? "") } == [nil, "Test Mac"])
    }

    @Test("The old backup folder becomes a place, and its backups stay listed and are cleaned up")
    func oldFolder() async throws {
        let bench = try BackupBench()
        try await bench.seed()
        let folder = bench.remote.appendingPathComponent("Disk")
        for day in ["2026-12-01", "2026-12-02"] {
            _ = try await bench.oldBackup(in: folder, day: day)
        }
        try Data(#"{"backupFolder":"\#(folder.path)","backupDailyRetention":2,"backupWeeklyRetention":0}"#.utf8).write(to: bench.paths.settings)
        let settings = try bench.vault.loadSettings()
        #expect(settings.backupPlaces.map(\.id) == ["this-mac", "folder"])
        let place = try #require(settings.backupPlace("folder"))
        #expect(place.name == "Disk")
        #expect(!place.encrypted)
        #expect(try await bench.places.backups(in: place).count == 2)
        let report = try await bench.runner.run()
        #expect(report.problems.isEmpty)
        #expect(report.outcomes.last?.removed == 1)
        #expect(bench.files(folder).contains("fitvault-20261202-120000.sqlite"))
        #expect(!bench.files(folder).contains("fitvault-20261201-120000.sqlite"))
        #expect(bench.files(folder.appendingPathComponent("FitVault/Test Mac")).contains("2026-12-14T120000Z.fitvault"))
        #expect(try !String(contentsOf: bench.paths.settings, encoding: .utf8).contains("backupFolder"))
    }

    @Test("Turning encryption on for a place can replace its readable backups")
    func encryptExisting() async throws {
        let bench = try BackupBench()
        try await bench.seed()
        let folder = bench.remote.appendingPathComponent("Disk")
        _ = try await bench.oldBackup(in: folder, day: "2026-12-10")
        try bench.vault.updateSettings { $0.setBackupPlace(.folder(folder.path)) }
        _ = try await bench.runner.run(["folder"])
        try bench.encryption.turnOn(.random(), password: .password("correct horse battery"))
        try bench.vault.updateSettings {
            var place = $0.backupPlace("folder")!
            place.encrypted = true
            $0.setBackupPlace(place)
        }
        let place = try #require(try bench.vault.loadSettings().backupPlace("folder"))
        #expect(try await bench.runner.hasReadableBackups(in: place))
        #expect(try await bench.runner.encryptReadableBackups(in: "folder") == 2)
        #expect(try await !bench.runner.hasReadableBackups(in: place))
        #expect(bench.files(folder) == ["FitVault", "activities"])
        #expect(bench.files(folder.appendingPathComponent("activities")).isEmpty)
        let home = folder.appendingPathComponent("FitVault/Test Mac")
        #expect(bench.files(home) == ["2026-12-10T120000Z-encrypted.fitvault", "2026-12-14T120000Z-encrypted.fitvault", "files", "keys.json", "mac.json"])
        #expect(bench.files(home.appendingPathComponent("files")).count == 2)
        #expect(try bench.files(home.appendingPathComponent("files")).allSatisfy { try BackupCrypto.isEncrypted(home.appendingPathComponent("files/\($0)")) })

        let old = try await bench.places.backups(in: place).last!
        let opened = try await bench.restorer.open(.place(place, old), unlock: .passphrase("correct horse battery"))
        #expect(opened.date == TestVault.noon("2026-12-10"))
        #expect(opened.manifest.activityFiles.map(\.id) == [7, 8])
        opened.discard()
    }

    @Test("Only one backup runs at a time")
    func busy() async throws {
        let bench = try BackupBench()
        let lock = try BackupLock.take(bench.paths)
        await #expect(throws: BackupError.busy) {
            _ = try await bench.runner.run()
        }
        withExtendedLifetime(lock) {}
    }

    @Test("Adding a place tests it, keeps the password out of the settings and can be undone")
    func places() async throws {
        let bench = try BackupBench()
        var place = BackupPlace(id: "new", kind: .webdav, name: "Cloud")
        place.user = "someone"
        let saved = try await bench.places.save(place, secret: "hunter2 hunter2")
        #expect(saved.isReady)
        #expect(saved.mac == "Test Mac")
        #expect(saved.addedAt != nil)
        #expect(bench.remoteFiles("FitVault") == ["Test Mac", "fitvault.json"])
        #expect(try bench.secrets.read("backup-place-new") == "hunter2 hunter2")
        #expect(try !String(contentsOf: bench.paths.settings, encoding: .utf8).contains("hunter2"))
        #expect(try bench.places.find("cloud").id == "new")
        #expect(throws: BackupError.unknownPlace("nowhere")) {
            _ = try bench.places.find("nowhere")
        }
        try bench.places.remove("new")
        try bench.places.remove("this-mac")
        #expect(try bench.vault.loadSettings().backupPlaces.map(\.id) == ["this-mac"])
        #expect(bench.keychain.accounts.isEmpty)
        #expect(bench.remoteFiles("FitVault") == ["Test Mac", "fitvault.json"])
    }

    @Test("Changing the passphrase opens older backups too, and starting over keeps the old key")
    func changePassphrase() async throws {
        let bench = try BackupBench()
        try await bench.seed()
        try bench.addRemote(encrypted: true)
        let key = BackupKey.random()
        try bench.encryption.turnOn(key, password: .password("the first passphrase"))
        _ = try await bench.runner.run(["nas"])
        try bench.encryption.change(.password("the second passphrase"))
        #expect(try bench.encryption.currentKey() == key)
        bench.setToday("2026-12-15")
        _ = try await bench.runner.run(["nas"])
        let place = try #require(try bench.vault.loadSettings().backupPlace("nas"))
        let oldest = try await bench.places.backups(in: place).last!
        for passphrase in ["the first passphrase", "the second passphrase"] {
            try await bench.restorer.open(.place(place, oldest), unlock: .passphrase(passphrase)).discard()
        }
        await #expect(throws: BackupError.wrongPassphrase) {
            _ = try await bench.restorer.open(.place(place, oldest), unlock: .passphrase("something else"))
        }

        try bench.encryption.turnOn(.random(), password: .password("the third passphrase"))
        bench.setToday("2026-12-16")
        _ = try await bench.runner.run(["nas"])
        let backups = try await bench.places.backups(in: place)
        #expect(backups.count == 3)
        for backup in backups {
            try await bench.restorer.open(.place(place, backup)).discard()
        }
        await #expect(throws: BackupError.wrongWords) {
            _ = try await bench.restorer.open(.place(place, backups[0]), unlock: .words(key.words))
        }
        try await bench.restorer.open(.place(place, backups[1]), unlock: .words(key.words)).discard()
    }
}

@Suite("Backup planning")
struct BackupPlannerTests {
    let now = TestVault.noon("2026-12-14")

    func state(success hours: Double? = nil, problem: BackupProblem.Kind? = nil, attempt minutes: Double = 0) -> BackupPlaceState {
        var state = BackupPlaceState()
        state.lastSuccessAt = hours.map { now.addingTimeInterval(-$0 * 3600) }
        if let problem {
            state.problem = BackupProblem(kind: problem, message: "x")
            state.lastAttemptAt = now.addingTimeInterval(-minutes * 60)
        }
        return state
    }

    func isDue(_ schedule: BackupSchedule, _ state: BackupPlaceState) -> Bool {
        BackupPlanner.isDue(BackupPlace(kind: .smb, schedule: schedule), state: state, now: now)
    }

    @Test("Places are due by schedule, and by how the last try ended")
    func due() {
        #expect(isDue(.daily, state()))
        #expect(isDue(.daily, state(success: 21)))
        #expect(!isDue(.daily, state(success: 19)))
        #expect(!isDue(.weekly, state(success: 100)))
        #expect(isDue(.weekly, state(success: 160)))
        #expect(!isDue(.manual, state()))
        #expect(isDue(.daily, state(success: 30, problem: .waiting, attempt: 1)))
        #expect(!isDue(.daily, state(success: 30, problem: .retrying, attempt: 10)))
        #expect(isDue(.daily, state(success: 30, problem: .retrying, attempt: 40)))
        #expect(!isDue(.daily, state(success: 30, problem: .needsYou, attempt: 60)))
        #expect(isDue(.daily, state(success: 30, problem: .needsYou, attempt: 400)))
        #expect(isDue(.daily, state(success: -48)))
    }

    @Test("Being away is quiet for a week, then said once")
    func notices() {
        var settings = Settings()
        var place = BackupPlace(id: "nas", kind: .smb, name: "Home NAS")
        place.addedAt = now.addingTimeInterval(-30 * 86400)
        settings.setBackupPlace(place)
        var state = BackupState(places: ["this-mac": self.state(success: 1), "nas": self.state(success: 6 * 24, problem: .waiting)])
        #expect(BackupPlanner.notices(settings, state: state, now: now).isEmpty)
        state["nas"] = self.state(success: 8 * 24, problem: .waiting)
        let overdue = BackupPlanner.notices(settings, state: state, now: now)
        #expect(overdue.map(\.kind) == [.overdue])
        #expect(BackupPlanner.unannounced(overdue, state: state) == overdue)
        BackupPlanner.announced(overdue, in: &state)
        #expect(BackupPlanner.unannounced(BackupPlanner.notices(settings, state: state, now: now), state: state).isEmpty)

        state["nas"].problem = BackupProblem(kind: .needsYou, message: "Wrong password")
        let problem = BackupPlanner.notices(settings, state: state, now: now)
        #expect(BackupPlanner.unannounced(problem, state: state).map(\.kind) == [.needsYou])
        BackupPlanner.announced(problem, in: &state)
        #expect(BackupPlanner.unannounced(problem, state: state).isEmpty)
        state["nas"] = self.state(success: 1)
        BackupPlanner.announced(BackupPlanner.notices(settings, state: state, now: now), in: &state)
        #expect(state["nas"].notified == nil)
    }

    @Test("Errors are sorted into waiting, trying again and needing the user")
    func problems() {
        #expect(BackupProblem(BackupStoreError.unreachable("a")).kind == .waiting)
        #expect(BackupProblem(BackupStoreError.signIn("a")).kind == .needsYou)
        #expect(BackupProblem(BackupStoreError.full("a")).kind == .needsYou)
        #expect(BackupProblem(BackupStoreError.failed("a")) == BackupProblem(kind: .retrying, message: "a"))
        #expect(BackupProblem(BackupError.keyMissing).kind == .needsYou)
    }

    @Test("Settings keep unknown places from breaking the rest")
    func tolerantSettings() throws {
        let json = #"{"syncIntervalHours":5,"backupPlaces":[{"id":"x","kind":"moonBase","name":"M","schedule":"daily","encrypted":true},{"id":"nas","kind":"smb","name":"NAS","schedule":"weekly","encrypted":true}]}"#
        let settings = try JSONDecoder().decode(Settings.self, from: Data(json.utf8))
        #expect(settings.syncIntervalHours == 5)
        #expect(settings.backupPlaces.map(\.id) == ["this-mac", "nas"])
        #expect(settings.backupPlaces.last?.schedule == .weekly)
        let again = try JSONDecoder().decode(Settings.self, from: JSONEncoder().encode(settings))
        #expect(again == settings)
    }

    @Test("Settings files from before the watch options check in every 30 seconds")
    func watchDefaults() throws {
        let settings = try JSONDecoder().decode(Settings.self, from: Data(#"{"watchName":"Test Watch"}"#.utf8))
        #expect(!settings.watchStaysConnected)
        #expect(settings.watchCheckSeconds == 30)
        #expect(settings.watchPauseMinutes == 5)
    }

    @Test("Only changes to the connection need a new test")
    func connection() {
        var place = BackupPlace(id: "nas", kind: .smb, name: "NAS")
        place.address = "smb://nas.local/backups"
        var changed = place
        changed.name = "Home"
        changed.schedule = .weekly
        changed.keepDaily = 3
        #expect(changed.connects(like: place))
        changed.address = "smb://nas.local/other"
        #expect(!changed.connects(like: place))
    }

    @Test("Server addresses are split into host and port")
    func addresses() throws {
        #expect(try BackupConnector.hostAndPort("sftp://me@nas.local:2222/data") == ("nas.local", 2222))
        #expect(try BackupConnector.hostAndPort("192.168.1.20") == ("192.168.1.20", nil))
        #expect(try BackupConnector.hostAndPort("fd12::1") == ("fd12::1", nil))
        #expect(throws: BackupStoreError.self) {
            _ = try BackupConnector.hostAndPort("https://nas.local")
        }
        #expect(S3Provider.backblaze.endpoint(region: "eu-central-003") == "https://s3.eu-central-003.backblazeb2.com")
        #expect(S3Provider.google.signingRegion("") == "auto")
    }
}
