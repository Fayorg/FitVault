import BackupStores
import Darwin
import Foundation
import GarminConnectWeb
import GarminFIT
import GarminPersonalAPI
import GRDB
import MCP
import Testing
@testable import FitVaultCore
@testable import FitVaultMCP

private final class FakeDoor: PresenceGuard, @unchecked Sendable {
    enum Reply {
        case yes
        case no
        case never
    }

    private let lock = NSLock()
    private var keys: [Data: VaultKey] = [:]
    private var storedReply = Reply.yes
    private var storedReasons: [String] = []

    var isAvailable: Bool { true }

    var reply: Reply {
        get { lock.withLock { storedReply } }
        set { lock.withLock { storedReply = newValue } }
    }

    var reasons: [String] {
        lock.withLock { storedReasons }
    }

    func wrap(_ key: VaultKey) throws -> PresenceLock {
        let name = Data(UUID().uuidString.utf8)
        lock.withLock { keys[name] = key }
        return PresenceLock(key: name, ephemeral: Data(), wrapped: Data())
    }

    func unwrap(_ wrapped: PresenceLock, reason: String) async throws -> VaultKey {
        lock.withLock { storedReasons.append(reason) }
        while reply == .never {
            try await Task.sleep(for: .milliseconds(10))
        }
        guard reply == .yes else {
            throw VaultLockError.cancelled
        }
        guard let key = lock.withLock({ keys[wrapped.key] }) else {
            throw VaultLockError.touchIDChanged
        }
        return key
    }
}

private final class Printed: @unchecked Sendable {
    private let lock = NSLock()
    private var outputs: [CommandOutput] = []

    var all: [CommandOutput] {
        lock.withLock { outputs }
    }

    var text: String {
        all.map { output in
            switch output {
            case .line(let text), .progress(let text), .problem(let text): return text
            case .exported(let url, _, _): return url.path
            case .finished: return ""
            }
        }.joined(separator: "\n")
    }

    func add(_ output: CommandOutput) {
        lock.withLock { outputs.append(output) }
    }
}

@MainActor
private final class Moment {
    var now = Date(timeIntervalSince1970: 1_800_000_000)
}

@MainActor
private final class LockedHarness {
    static let words = BackupKey.random()
    static let password = "correct horse battery"

    let presence = FakeDoor()
    let app: Vault
    let outside: Vault
    let desk = ApprovalDesk(patience: .ample)
    let door: UnlockDesk
    private(set) var opened = 0
    private var listener: AppListener?

    init(patience: Duration = .ample) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("fv-lock-\(UUID().uuidString.prefix(8))", isDirectory: true)
        let paths = Paths(root: root)
        let first = Self.vault(paths)
        try first.updateSettings {
            $0.historyStart = CalendarDate("2026-01-01")
            $0.historyChoice = .custom
        }
        let database = try first.openDatabase()
        try await database.writer.write { db in
            try db.execute(sql: "INSERT INTO sleep (date, duration_s, score) VALUES (?, 27000, 81)", arguments: [CalendarDate.today().description])
            try db.execute(sql: "INSERT INTO activity (id, date, start_local, type_key, name) VALUES (5, '2026-12-01', '2026-12-01T08:00:00', 'running', 'Morning run')")
            try db.execute(sql: "INSERT INTO activity_file (activity_id, path, bytes, sha256, downloaded_at) VALUES (5, '5.zip', 1, 'x', 'x')")
        }
        var writer = FITWriter()
        writer.define(local: 0, global: 0, fields: [FITWriter.Field(0, .enumeration), FITWriter.Field(4, .uint32)])
        writer.write(local: 0, [.int(4), .int(1_165_042_800)])
        try first.activityFiles.write(FITWriter.zip(name: "5_ACTIVITY.fit", contents: writer.data()), id: 5)
        try BackupEncryption(vault: first, secrets: first.secrets, iterations: 1000).turnOn(Self.words, password: .password(Self.password))
        try await LockSwitch(vault: first, guards: LockGuards(presence: presence), keyFile: root.appendingPathComponent("no-key")).turnOn(LockSetup(password: .password(Self.password), touchID: true), database: database)
        app = Self.vault(paths)
        outside = Self.vault(paths)
        door = UnlockDesk(vault: app, guards: LockGuards(presence: presence), patience: patience)
        door.opened = { [weak self] in self?.opened += 1 }
        let guarded = GuardedVault(desk: desk, vault: app, door: door, patience: patience)
        listener = try AppListener(at: paths.aiSocket) { command, request, pid, print in
            await guarded.run(command, from: Caller(client: request.client, pid: pid), print: print)
        } handler: { request, pid in
            await guarded.handle(request, from: Caller(client: request.client, pid: pid))
        }
    }

    static func vault(_ paths: Paths) -> Vault {
        Vault(paths: paths, keychain: MemorySecretStore(), connectWebStore: InMemoryConnectWebSessionStore())
    }

    func remove() {
        listener?.stop()
        try? FileManager.default.removeItem(at: app.paths.aiSocket)
        try? FileManager.default.removeItem(at: app.paths.root)
    }

    func run(_ command: AppCommand) async throws -> (code: Int32, printed: Printed) {
        let printed = Printed()
        let request = AppRequest(client: .commandLine, command: command)
        let code = try await AppClient.run(request, on: app.paths.aiSocket) { printed.add($0) }
        return (code, printed)
    }

    func question() async throws -> PendingApproval {
        guard await eventually({ !desk.pending.isEmpty }), let first = desk.pending.first else {
            throw ToolError("No question appeared.")
        }
        return first
    }

    func ask(_ tool: String = "read_sleep") async throws -> ToolAnswer {
        try await ToolRunner(vault: outside).call(tool, arguments: ["from": "today"], client: ClientInfo(name: "claude-code"))
    }
}

@MainActor
@Suite("Reaching a locked vault through the app", .timeLimit(.minutes(1)))
struct LockedVaultTests {
    @Test("Only the app can open the vault, and one touch opens it for every request")
    func oneTouch() async throws {
        let harness = try await LockedHarness()
        defer { harness.remove() }
        #expect(harness.outside.asksBeforeAI)
        #expect(throws: VaultLockError.locked) { try harness.outside.openDatabase() }
        #expect(throws: VaultLockError.locked) { try harness.outside.loadSettings() }
        let both = [Task { try await harness.ask("vault_overview") }, Task { try await harness.ask("vault_overview") }]
        for call in both {
            #expect(try await !call.value.isError)
        }
        #expect(try await harness.run(.status).code == 0)
        #expect(harness.presence.reasons.count == 2)
        #expect(harness.presence.reasons.last?.hasPrefix("unlock FitVault, because Claude Code") == true)
        #expect(harness.opened == 1)
        #expect(!harness.door.isLocked)
    }

    @Test("A query reads an encrypted vault once it is open and allowed")
    func query() async throws {
        let harness = try await LockedHarness()
        defer { harness.remove() }
        let outside = harness.outside
        let call = Task {
            try await ToolRunner(vault: outside).call("run_sql", arguments: ["sql": "SELECT score FROM sleep", "from": "today"], client: ClientInfo(name: "claude-code"))
        }
        let question = try await harness.question()
        #expect(AccessText(today: .today()).headline(question.request) == "run its own query on your sleep from last night")
        harness.desk.answer([question.id], with: .allow)
        let answer = try await call.value
        #expect(!answer.isError)
        #expect(answer.text.contains("[[81]]"), "\(answer.text)")
    }

    @Test("After a cancelled unlock, requests are refused without asking again for a while")
    func cancelled() async throws {
        let harness = try await LockedHarness()
        defer { harness.remove() }
        harness.presence.reply = .no
        #expect(try await harness.ask() == .failure(ApprovalReply.locked))
        #expect(try await harness.ask() == .failure(ApprovalReply.locked))
        let status = try await harness.run(.status)
        #expect(status.code == 1)
        #expect(status.printed.text.contains(CommandReply.locked))
        #expect(harness.presence.reasons.count == 2)
        harness.presence.reply = .yes
        await harness.door.unlock()
        #expect(harness.presence.reasons.last == "unlock FitVault")
        #expect(try await harness.run(.status).code == 0)
    }

    @Test("While the unlock question is open, a call ends in time and says what to do")
    func unlocking() async throws {
        let harness = try await LockedHarness(patience: .milliseconds(200))
        defer { harness.remove() }
        harness.presence.reply = .never
        #expect(try await harness.ask() == .failure(ApprovalReply.unlocking))
        #expect(harness.door.isAsking)
        harness.presence.reply = .yes
        #expect(await eventually { !harness.door.isLocked })
    }

    @Test("When Touch ID is cancelled, the app asks for the password, and closing that window refuses")
    func passwordWindow() async throws {
        let harness = try await LockedHarness()
        defer { harness.remove() }
        var windows = 0
        harness.door.askForPassword = { windows += 1 }
        harness.presence.reply = .no
        let waiting = Task { try await harness.ask() }
        #expect(await eventually { windows > 0 })
        #expect(windows == 1)
        #expect(harness.door.isAsking)
        #expect(harness.door.caller != nil)
        harness.door.refuse()
        #expect(try await waiting.value == .failure(ApprovalReply.locked))
        #expect(!harness.door.isAsking)

        await harness.door.unlock()
        #expect(windows == 2)
        try await harness.door.unlock(with: .password(LockedHarness.password))
        #expect(!harness.door.isLocked)
        #expect(!harness.door.isAsking)
        #expect(harness.opened == 1)
    }

    @Test("After five wrong passwords, each new try has to wait longer")
    func wrongTries() async throws {
        let harness = try await LockedHarness()
        defer { harness.remove() }
        let clock = Moment()
        let door = UnlockDesk(vault: harness.app, guards: LockGuards(presence: harness.presence), now: { clock.now })
        func attempt(_ text: String) async -> VaultLockError? {
            do {
                try await door.unlock(with: .password(text))
                return nil
            } catch {
                return error as? VaultLockError
            }
        }
        for _ in 0..<5 {
            #expect(await attempt("wrong") == .wrongPassword)
        }
        #expect(await attempt(LockedHarness.password) == .tooManyTries(seconds: 30))
        clock.now += 31
        #expect(await attempt("wrong") == .wrongPassword)
        #expect(await attempt(LockedHarness.password) == .tooManyTries(seconds: 60))
        clock.now += 61
        #expect(await attempt(LockedHarness.password) == nil)
        await #expect(throws: VaultLockError.wrongPassword) { try await door.confirm(.password("wrong")) }
        try await door.confirm(.password(LockedHarness.password))
        #expect(UnlockDesk.pause(9) == 900)
    }

    @Test("Recovery words open the vault in the app, wrong ones don't")
    func words() async throws {
        let harness = try await LockedHarness()
        defer { harness.remove() }
        await #expect(throws: (any Error).self) { try await harness.door.unlock(with: .words(BackupKey.random().words)) }
        #expect(harness.door.isLocked)
        try await harness.door.unlock(with: .words(LockedHarness.words.words))
        #expect(!harness.door.isLocked)
        #expect(harness.opened == 1)
    }

    @Test("Status, backups and places need no question")
    func quietCommands() async throws {
        let harness = try await LockedHarness()
        defer { harness.remove() }
        let status = try await harness.run(.status)
        #expect(status.printed.text.contains("Lock: on"))
        #expect(status.printed.text.contains("sleep"))
        let backup = try await harness.run(.backUp(places: []))
        #expect(backup.code == 0)
        let list = try await harness.run(.backups(place: BackupPlace.thisMacID))
        #expect(list.printed.text.contains("  encrypted  "))
        #expect(try await harness.run(.backupPlaces).printed.text.contains("This Mac"))
        #expect(try await harness.run(.backups(place: "nowhere")).code == 1)
        #expect(harness.desk.pending.isEmpty)
    }

    @Test("Sync streams its progress and uses only the key in the vault")
    func sync() async throws {
        let harness = try await LockedHarness()
        defer { harness.remove() }
        try #require(harness.app.keyResolver().providers.map(\.0) == [.vault])
        let result = try await harness.run(.sync(AppCommand.Sync(backfill: false, datasets: [.sleep])))
        #expect(result.code == 2, "\(result.printed.text)")
        #expect(result.printed.all.contains { if case .progress = $0 { return true } else { return false } })
        #expect(result.printed.text.contains("Stopped early"))
    }

    @Test("An export waits for Allow and hands the file over")
    func export() async throws {
        let harness = try await LockedHarness()
        defer { harness.remove() }
        let target = URL(fileURLWithPath: "/nowhere/data.json")
        let export = AppCommand.export(AppCommand.Export(format: .json, destination: target))
        let refused = Task { try await harness.run(export) }
        let question = try await harness.question()
        #expect(question.caller.name.hasPrefix("The fitvault command"))
        #expect(AccessText(today: .today()).headline(question.request) == "save everything in your vault as a JSON file")
        harness.desk.answer([question.id], with: .refuse)
        let answer = try await refused.value
        #expect(answer.code == 1)
        #expect(answer.printed.text.contains(CommandReply.refused))
        #expect(!FileManager.default.fileExists(atPath: harness.app.paths.exports.appendingPathComponent("data.json").path))
        harness.desk.forgetAnswers()
        let allowed = Task { try await harness.run(export) }
        harness.desk.answer([try await harness.question().id], with: .allow)
        let output = try await allowed.value.printed.all
        guard case .exported(let file, let bytes, _) = output.first else {
            Issue.record("No file was handed over.")
            return
        }
        #expect(file.lastPathComponent == "data.json")
        #expect(file.path.hasPrefix(harness.app.paths.exports.path))
        #expect(try Data(contentsOf: file).count == Int(bytes))
        let reads = try await harness.app.openDatabase().writer.read { try ReadHistory.reads($0) }
        #expect(reads.map(\.allowed) == [.clicked])
        #expect(reads.map(ReadHistoryText().headline) == ["Everything in your vault"])
        #expect(reads.map(ReadHistoryText().detail) == ["Any date, saved as a JSON file"])
    }

    @Test("What an export question says", arguments: [
        (AppCommand.Export(format: .csv), "save everything in your vault as CSV files"),
        (AppCommand.Export(format: .fit), "save your activities as FIT files"),
        (AppCommand.Export(format: .csv, from: CalendarDate("2026-01-01"), to: CalendarDate("2026-01-31")), "save everything in your vault from 1 Jan to 31 Jan as CSV files"),
        (AppCommand.Export(format: .csv, to: CalendarDate("2026-01-31")), "save everything in your vault as CSV files"),
        (AppCommand.Export(format: .sqlite, from: CalendarDate("2026-01-01")), "save everything in your vault as a SQLite file"),
        (AppCommand.Export(format: .summary, from: CalendarDate("2026-01-01")), "save everything in your vault as a summary"),
    ])
    func exportQuestions(export: AppCommand.Export, expected: String) async throws {
        let database = try AppDatabase.inMemory()
        let clock = CalendarDate("2026-06-01")!.startOfDay(in: TimeZone(identifier: "UTC")!)
        let tools = VaultTools(reader: database.writer, writer: database.writer, timeZone: TimeZone(identifier: "UTC")!, clock: { clock })
        let access = try #require(try await tools.access(to: .export(export)))
        let text = AccessText(today: tools.today, locale: Locale(identifier: "en_GB"))
        #expect(text.headline(access) == expected)
        #expect(text.lines(access).first?.text.contains("isn't encrypted") == true)
    }

    @Test("Reading one activity file asks for that activity, and GPS follows the setting")
    func fit() async throws {
        let harness = try await LockedHarness()
        defer { harness.remove() }
        let call = Task { try await harness.run(.fit(AppCommand.Fit(id: 5))) }
        let question = try await harness.question()
        #expect(AccessText(today: .today()).headline(question.request).contains("“Morning run”"))
        harness.desk.answer([question.id], with: .allow)
        let answer = try await call.value
        #expect(answer.code == 0)
        #expect(answer.printed.text.contains("\"activity\""))
        let gps = try await harness.run(.fit(AppCommand.Fit(id: 5, includesLocation: true)))
        #expect(gps.code == 1)
        #expect(gps.printed.text.contains(CommandReply.location))
        #expect(try await harness.run(.fit(AppCommand.Fit(id: 99))).code == 1)
    }

    @Test("Stopping the command closes its question")
    func stopped() async throws {
        let harness = try await LockedHarness()
        defer { harness.remove() }
        let call = Task { try await harness.run(.export(AppCommand.Export(format: .json))) }
        _ = try await harness.question()
        call.cancel()
        _ = try? await call.value
        #expect(await eventually { harness.desk.pending.isEmpty })
    }

    @Test("Without the app, a command says so")
    func noApp() async throws {
        let socket = FileManager.default.temporaryDirectory.appendingPathComponent("fv-\(UUID().uuidString.prefix(8)).sock")
        await #expect(throws: AppSocketError.notListening) {
            try await AppClient.run(AppRequest(client: .commandLine, command: .status), on: socket) { _ in }
        }
    }

    @Test("Unlocked, the same command prints the same without the app")
    func unlocked() async throws {
        let vault = LockedHarness.vault(Paths(root: FileManager.default.temporaryDirectory.appendingPathComponent("fv-open-\(UUID().uuidString.prefix(8))", isDirectory: true)))
        defer { try? FileManager.default.removeItem(at: vault.paths.root) }
        try vault.updateSettings { $0.historyStart = CalendarDate("2026-01-01") }
        _ = try vault.openDatabase()
        let printed = Printed()
        let commands = VaultCommands(vault: vault) { printed.add($0) }
        #expect(try await commands.run(.status) == 0)
        #expect(!printed.text.contains("Lock: on"))
        #expect(printed.text.contains("History: since 2026-01-01"))
        let target = vault.paths.root.appendingPathComponent("out/data.json")
        #expect(try await commands.run(.export(AppCommand.Export(format: .json, destination: target))) == 0)
        #expect(FileManager.default.fileExists(atPath: target.path))
    }
}
