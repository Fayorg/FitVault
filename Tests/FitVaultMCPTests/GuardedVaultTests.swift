import Darwin
import FitVaultCore
import Foundation
import GarminPersonalAPI
import GRDB
import MCP
import Testing
@testable import FitVaultMCP

@MainActor
private final class GuardedHarness {
    let vault: Vault
    let desk: ApprovalDesk
    let patience: Duration
    private(set) var listener: AppListener?
    let client = ClientInfo(name: "claude-code")

    init(asking: Bool = true, patience: Duration = .ample, folder: String = "fv-ask-\(UUID().uuidString.prefix(8))") throws {
        vault = Vault(paths: Paths(root: FileManager.default.temporaryDirectory.appendingPathComponent(folder, isDirectory: true)))
        desk = ApprovalDesk(patience: patience)
        self.patience = patience
        try vault.save(Settings(askBeforeAI: asking))
        let database = try vault.openDatabase()
        try database.writer.write { db in
            let today = CalendarDate.today().description
            try db.execute(sql: "INSERT INTO sleep (date, duration_s, score) VALUES (?, 27000, 81)", arguments: [today])
            try db.execute(sql: "INSERT INTO goal (kind, target, start_date, active, created_at) VALUES ('bodyweight', '75 kg', ?, 1, '')", arguments: [today])
            try db.execute(sql: "INSERT INTO profile (key, value, source, updated_at) VALUES ('height_cm', '180', 'test', '')")
        }
    }

    func listen() throws {
        let guarded = GuardedVault(desk: desk, vault: vault, patience: patience)
        listener = try AppListener(at: vault.paths.aiSocket) { request, pid in
            await guarded.handle(request, from: Caller(client: request.client, pid: pid))
        }
    }

    func runner(launchTimeout: Duration = .ample, launch: AppClient.Launcher? = nil) -> ToolRunner {
        ToolRunner(vault: vault, launchTimeout: launchTimeout, launch: launch)
    }

    func remove() {
        listener?.stop()
        try? FileManager.default.removeItem(at: vault.paths.aiSocket)
        try? FileManager.default.removeItem(at: vault.paths.root)
    }

    func question() async throws -> PendingApproval {
        guard await eventually({ !desk.pending.isEmpty }), let first = desk.pending.first else {
            throw ToolError("No question appeared.")
        }
        return first
    }

    func isQuiet() async -> Bool {
        await eventually { desk.pending.isEmpty }
    }

    func reads() throws -> [AIRead] {
        try vault.openDatabase().writer.read { try ReadHistory.reads($0) }
    }

    func meals() throws -> Int {
        try vault.openDatabase().writer.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM meal_log") ?? 0 }
    }
}

@MainActor
@Suite("Asking before an AI app gets data", .timeLimit(.minutes(1)))
struct GuardedVaultTests {
    @Test("With asking off nothing is asked and the app isn't needed")
    func off() async throws {
        let harness = try GuardedHarness(asking: false)
        defer { harness.remove() }
        let answer = try await harness.runner().call("vault_overview", arguments: nil, client: harness.client)
        #expect(!answer.isError)
        #expect(try await harness.runner().call("read_goals", arguments: nil, client: harness.client).text.contains("75 kg"))
        #expect(try await !harness.runner().call("log_meal", arguments: ["description": "Oats", "kcal": 500], client: harness.client).isError)
        #expect(try harness.meals() == 1)
    }

    @Test("A read waits for the answer")
    func read() async throws {
        let harness = try GuardedHarness()
        defer { harness.remove() }
        try harness.listen()
        let runner = harness.runner()
        let call = Task { try await runner.call("read_sleep", arguments: ["from": "today"], client: harness.client) }
        let question = try await harness.question()
        #expect(question.caller.name.hasPrefix("Claude Code"))
        #expect(AccessText(today: .today()).headline(question.request) == "see your sleep from last night")
        harness.desk.answer([question.id], with: .allow)
        let answer = try await call.value
        #expect(!answer.isError)
        #expect(answer.text.contains("81"))
        let again = try await runner.call("read_sleep", arguments: ["from": "today"], client: harness.client)
        #expect(again == answer)
    }

    @Test("When FitVault always asks, nothing can be allowed in advance")
    func everyTime() async throws {
        let harness = try GuardedHarness()
        defer { harness.remove() }
        harness.desk.period = .everyTime
        try harness.listen()
        let runner = harness.runner()
        let ahead = try await runner.call("request_access", arguments: ["data": [["kind": "sleep", "from": "today"]]], client: harness.client)
        #expect(ahead == ToolAnswer(text: ApprovalReply.eachRequest, isError: false))
        #expect(harness.desk.pending.isEmpty)
        #expect(try await runner.call("request_access", arguments: ["data": []], client: harness.client).isError)
        for choice in [ApprovalChoice.allow, .refuse] {
            let call = Task { try await runner.call("read_sleep", arguments: ["from": "today"], client: harness.client) }
            harness.desk.answer([try await harness.question().id], with: choice)
            #expect(try await call.value.isError == (choice == .refuse))
        }
    }

    @Test("A refused read returns no data")
    func refused() async throws {
        let harness = try GuardedHarness()
        defer { harness.remove() }
        try harness.listen()
        let runner = harness.runner()
        let call = Task { try await runner.call("read_sleep", arguments: ["from": "today"], client: harness.client) }
        harness.desk.answer([try await harness.question().id], with: .refuse)
        #expect(try await call.value == .failure(ApprovalReply.refused))
    }

    @Test("A write happens only after Allow, and once")
    func write() async throws {
        let harness = try GuardedHarness()
        defer { harness.remove() }
        try harness.listen()
        let runner = harness.runner()
        let meal: [String: Value] = ["description": "Oats", "kcal": 500]
        let first = Task { try await runner.call("log_meal", arguments: meal, client: harness.client) }
        let question = try await harness.question()
        #expect(question.request.isChange)
        #expect(try harness.meals() == 0)
        harness.desk.answer([question.id], with: .allow)
        let answer = try await first.value
        #expect(!answer.isError)
        #expect(!answer.text.contains("500"))
        #expect(try harness.meals() == 1)
        let second = Task { try await runner.call("log_meal", arguments: meal, client: harness.client) }
        harness.desk.answer([try await harness.question().id], with: .refuse)
        #expect(try await second.value.isError)
        #expect(try harness.meals() == 1)
    }

    @Test("Every deletion is asked again, also after Always")
    func deleting() async throws {
        let harness = try GuardedHarness()
        defer { harness.remove() }
        try harness.listen()
        try await harness.vault.openDatabase().writer.write { db in
            for id in 1...2 {
                try db.execute(sql: "INSERT INTO meal_log (id, date, description, created_at) VALUES (?, '2026-12-16', 'Oats', '')", arguments: [id])
            }
        }
        let runner = harness.runner()
        let log = Task { try await runner.call("log_meal", arguments: ["description": "Rice"], client: harness.client) }
        harness.desk.answer([try await harness.question().id], with: .allowAlways)
        #expect(try await !log.value.isError)
        #expect(try await !runner.call("log_meal", arguments: ["description": "Soup"], client: harness.client).isError)
        #expect(try harness.meals() == 4)
        for (id, choice) in [(1, ApprovalChoice.allowAlways), (2, .refuse)] {
            let call = Task { try await runner.call("delete_entry", arguments: ["table": "meal_log", "id": .int(id)], client: harness.client) }
            let question = try await harness.question()
            #expect(ApprovalQuestion.questions([question])[0].longer(.tenMinutes) == nil)
            harness.desk.answer([question.id], with: choice)
            #expect(try await call.value.isError == (choice == .refuse))
        }
        #expect(try harness.meals() == 3)
    }

    @Test("A tool name from an older version tells the app to restart, without a question")
    func oldNames() async throws {
        let harness = try GuardedHarness()
        defer { harness.remove() }
        try harness.listen()
        for name in ["sleep", "daily_metrics", "coaching_context", "activity_fit"] {
            let answer = try await harness.runner().call(name, arguments: nil, client: harness.client)
            #expect(answer.isError)
            #expect(answer.text.contains("restart this app"), "\(answer.text)")
        }
        #expect(harness.desk.pending.isEmpty)
    }

    @Test("The overview comes without personal details and without a question")
    func overview() async throws {
        let harness = try GuardedHarness()
        defer { harness.remove() }
        try harness.listen()
        let answer = try await harness.runner().call("vault_overview", arguments: nil, client: harness.client)
        #expect(!answer.isError)
        #expect(answer.text.contains("last_sync"))
        #expect(!answer.text.contains("75 kg"))
        #expect(!answer.text.contains("height_cm"))
        #expect(harness.desk.pending.isEmpty)
    }

    @Test("Mistakes in a call are answered without a question")
    func mistakes() async throws {
        let harness = try GuardedHarness()
        defer { harness.remove() }
        try harness.listen()
        let answer = try await harness.runner().call("run_sql", arguments: ["sql": "SELECT * FROM missing"], client: harness.client)
        #expect(answer.isError)
        #expect(answer.text.contains("missing"))
        #expect(harness.desk.pending.isEmpty)
    }

    @Test("Without an answer the call ends with what to do next")
    func waiting() async throws {
        let harness = try GuardedHarness(patience: .milliseconds(100))
        defer { harness.remove() }
        try harness.listen()
        let answer = try await harness.runner().call("read_sleep", arguments: nil, client: harness.client)
        #expect(answer == .failure(ApprovalReply.waiting))
        #expect(harness.desk.pending.count == 1)
    }

    @Test("Cancelling a call closes its question")
    func cancelled() async throws {
        let harness = try GuardedHarness()
        defer { harness.remove() }
        try harness.listen()
        let runner = harness.runner()
        let call = Task { try await runner.call("read_sleep", arguments: nil, client: harness.client) }
        _ = try await harness.question()
        call.cancel()
        await #expect(throws: CancellationError.self) { try await call.value }
        #expect(await harness.isQuiet())
    }

    @Test("Without the app nothing is shared")
    func appMissing() async throws {
        let harness = try GuardedHarness()
        defer { harness.remove() }
        let answer = try await harness.runner().call("vault_overview", arguments: nil, client: harness.client)
        #expect(answer == .failure(ApprovalReply.unreachable))
        let failing = harness.runner(launchTimeout: .milliseconds(300), launch: {})
        #expect(try await failing.call("vault_overview", arguments: nil, client: harness.client) == .failure(ApprovalReply.unreachable))
        await #expect(throws: MCPError.self) {
            _ = try await harness.runner().resource("fitvault://schema", client: harness.client)
        }
    }

    @Test("The app is opened when it isn't running")
    func launches() async throws {
        let harness = try GuardedHarness()
        defer { harness.remove() }
        let runner = harness.runner(launch: {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(300))
                try? harness.listen()
            }
        })
        let answer = try await runner.call("vault_overview", arguments: nil, client: harness.client)
        #expect(!answer.isError, "\(answer.text)")
    }

    @Test("Without a choice in the settings, or without settings, FitVault asks")
    func askingByDefault() async throws {
        let harness = try GuardedHarness(asking: false)
        defer { harness.remove() }
        try Data(#"{"syncIntervalHours":3}"#.utf8).write(to: harness.vault.paths.settings)
        #expect(try await harness.runner().call("read_sleep", arguments: nil, client: harness.client) == .failure(ApprovalReply.unreachable))
        try FileManager.default.removeItem(at: harness.vault.paths.settings)
        #expect(try await harness.runner().call("read_sleep", arguments: nil, client: harness.client) == .failure(ApprovalReply.unreachable))
    }

    @Test("Settings that can't be read mean asking")
    func unreadableSettings() async throws {
        let harness = try GuardedHarness(asking: false)
        defer { harness.remove() }
        try Data("{broken".utf8).write(to: harness.vault.paths.settings)
        #expect(harness.vault.asksBeforeAI)
        let answer = try await harness.runner().call("read_sleep", arguments: nil, client: harness.client)
        #expect(answer == .failure(ApprovalReply.unreachable))
    }

    @Test("Turning asking on or off works without restarting the AI app")
    func switching() async throws {
        let harness = try GuardedHarness(asking: false, patience: .milliseconds(100))
        defer { harness.remove() }
        try harness.listen()
        let runner = harness.runner()
        #expect(try await !runner.call("read_sleep", arguments: nil, client: harness.client).isError)
        try harness.vault.updateSettings { $0.askBeforeAI = true }
        #expect(try await runner.call("read_sleep", arguments: nil, client: harness.client) == .failure(ApprovalReply.waiting))
        try harness.vault.updateSettings { $0.askBeforeAI = false }
        #expect(try await !runner.call("read_sleep", arguments: nil, client: harness.client).isError)
    }

    @Test("A long data folder path still gets a socket")
    func longPath() async throws {
        let harness = try GuardedHarness(folder: "fv-ask-\(UUID().uuidString)-\(String(repeating: "x", count: 80))")
        defer { harness.remove() }
        #expect(harness.vault.paths.aiSocket.path.utf8.count <= 103)
        try harness.listen()
        #expect(try await !harness.runner().call("vault_overview", arguments: nil, client: harness.client).isError)
    }

    @Test("Large answers arrive whole")
    func largeAnswer() async throws {
        let socket = FileManager.default.temporaryDirectory.appendingPathComponent("fv-\(UUID().uuidString.prefix(8)).sock")
        let text = String(repeating: "é0123456789\n", count: 400_000)
        let listener = try AppListener(at: socket) { _, _ in ToolAnswer(text: text, isError: false) }
        defer {
            listener.stop()
            try? FileManager.default.removeItem(at: socket)
        }
        let answers = try await withThrowingTaskGroup(of: ToolAnswer.self) { group in
            for _ in 0..<4 {
                group.addTask { try await AppClient.send(AppRequest(client: ClientInfo(name: "a"), tool: "read_sleep"), to: socket) }
            }
            var answers: [ToolAnswer] = []
            for try await answer in group {
                answers.append(answer)
            }
            return answers
        }
        #expect(answers.count == 4)
        #expect(answers.allSatisfy { $0.text == text })
    }

    @Test("Only this user can open the socket")
    func socketPermissions() async throws {
        let harness = try GuardedHarness()
        defer { harness.remove() }
        try harness.listen()
        let mode = try FileManager.default.attributesOfItem(atPath: harness.vault.paths.aiSocket.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
    }

    @Test("An AI app sees request_access and the rules only while asking is on", arguments: [true, false])
    func overMCP(asking: Bool) async throws {
        let harness = try GuardedHarness(asking: asking)
        defer { harness.remove() }
        try harness.listen()
        let (clientSide, serverSide) = await InMemoryTransport.createConnectedPair()
        let server = try await FitVaultServer.start(harness.runner(), transport: serverSide)
        let client = Client(name: "codex-mcp-client", version: "1")
        let hello = try await client.connect(transport: clientSide)
        #expect(hello.instructions?.contains("request_access") == asking)
        let tools = try await client.listTools().tools.map(\.name)
        #expect(tools.contains("request_access") == asking)
        #expect(tools.count == ToolCatalog.all.count + (asking ? 1 : 0))
        let call = Task { try await client.callTool(name: "read_sleep", arguments: ["from": "today"]) }
        if asking {
            let question = try await harness.question()
            #expect(question.caller.name.hasPrefix("Codex"))
            harness.desk.answer([question.id], with: .allow)
        }
        #expect(try await call.value.isError != true)
        await client.disconnect()
        await server.stop()
    }
}

@MainActor
@Suite("Saving what AI apps read", .timeLimit(.minutes(1)))
struct RecordedReadTests {
    static let today = CalendarDate.today()

    @Test("Allowed reads are saved with how they were allowed")
    func allowed() async throws {
        let harness = try GuardedHarness()
        defer { harness.remove() }
        harness.desk.permissions = []
        try harness.listen()
        let runner = harness.runner()
        let call = Task { try await runner.call("read_sleep", arguments: ["from": "today"], client: harness.client) }
        harness.desk.answer([try await harness.question().id], with: .allow)
        #expect(try await !call.value.isError)
        #expect(try await !runner.call("read_sleep", arguments: ["from": "today"], client: harness.client).isError)
        let query = Task { try await runner.call("run_sql", arguments: ["sql": "SELECT target AS secret FROM goal"], client: harness.client) }
        harness.desk.answer([try await harness.question().id], with: .allowAlways)
        #expect(try await !query.value.isError)
        #expect(try await !runner.call("read_goals", arguments: nil, client: harness.client).isError)
        let reads = try harness.reads().reversed() as [AIRead]
        #expect(reads.map(\.allowed) == [.clicked, .earlier, .clicked, .always])
        #expect(reads.map(\.needs) == [
            [DataNeed(.sleep, .days(Self.today, Self.today))], [DataNeed(.sleep, .days(Self.today, Self.today))],
            [DataNeed(.goals, .undated)], [DataNeed(.goals, .undated)],
        ])
        #expect(reads.map(\.usesOwnQuery) == [false, false, true, false])
        #expect(reads.allSatisfy { $0.app.hasPrefix("Claude Code") && $0.client.hasPrefix("claude-code|") })
        let saved = try await harness.vault.openDatabase().writer.read { try Row.fetchAll($0, sql: "SELECT * FROM ai_read").map(\.description).joined() }
        for text in ["secret", "75 kg", "27000"] {
            #expect(!saved.contains(text), "\(text)")
        }
    }

    @Test("Only data that reached an app is saved: no refusals, mistakes, changes, overviews or requests in advance")
    func notSaved() async throws {
        let harness = try GuardedHarness()
        defer { harness.remove() }
        try harness.listen()
        let runner = harness.runner()
        func call(_ tool: String, _ arguments: [String: Value], _ choice: ApprovalChoice?) async throws -> ToolAnswer {
            let call = Task { try await runner.call(tool, arguments: arguments, client: harness.client) }
            if let choice {
                harness.desk.answer([try await harness.question().id], with: choice)
            }
            return try await call.value
        }
        #expect(try await call("read_sleep", ["from": "today"], .refuse).isError)
        #expect(try await call("run_sql", ["sql": "SELECT * FROM missing"], nil).isError)
        #expect(try await call("run_sql", ["sql": "SELECT json('{') FROM profile"], .allow).isError)
        #expect(try await !call("log_meal", ["description": "Oats"], .allow).isError)
        #expect(try await !call("vault_overview", [:], nil).isError)
        #expect(try await !call("describe_schema", [:], nil).isError)
        #expect(try await !call("request_access", ["data": [["kind": "goals"]]], .allow).isError)
        #expect(try harness.reads().isEmpty)
        #expect(try await !call("read_goals", [:], nil).isError)
        #expect(try harness.reads().map(\.allowed) == [.earlier])
    }

    @Test("A call that gave up is saved only when the app gets the data")
    func late() async throws {
        let harness = try GuardedHarness(patience: .milliseconds(100))
        defer { harness.remove() }
        try harness.listen()
        let runner = harness.runner()
        #expect(try await runner.call("read_goals", arguments: nil, client: harness.client) == .failure(ApprovalReply.waiting))
        harness.desk.answer([try await harness.question().id], with: .allow)
        #expect(try harness.reads().isEmpty)
        #expect(try await !runner.call("read_goals", arguments: nil, client: harness.client).isError)
        #expect(try harness.reads().count == 1)
    }

    @Test("With questions off, reads are saved too, with and without the app", arguments: [true, false])
    func questionsOff(throughApp: Bool) async throws {
        let harness = try GuardedHarness(asking: false)
        defer { harness.remove() }
        func call(_ tool: String, _ arguments: [String: Value]? = nil) async throws -> ToolAnswer {
            guard throughApp else {
                return try await harness.runner().call(tool, arguments: arguments, client: harness.client)
            }
            let guarded = GuardedVault(desk: harness.desk, vault: harness.vault)
            return await guarded.handle(AppRequest(client: harness.client, tool: tool, arguments: arguments), from: Caller(client: harness.client, pid: getpid()))
        }
        #expect(try await call("read_sleep", ["from": "today"]).text.contains("81"))
        #expect(try await !call("log_meal", ["description": "Oats"]).isError)
        #expect(try await !call("vault_overview").isError)
        #expect(try await call("read_activity", ["id": 99]).text.contains("No activity with id 99"))
        #expect(try await call("read_activity").isError)
        #expect(try await call("sleep").text.contains("restart this app"))
        let reads = try harness.reads()
        #expect(reads.map(\.allowed) == [.questionsOff])
        #expect(reads.first?.needs == [DataNeed(.sleep, .days(Self.today, Self.today))])
        #expect(reads.first?.app.hasPrefix("Claude Code") == true)
    }

    @Test("Data that can't be added to the list isn't shared", arguments: [true, false])
    func unrecorded(asking: Bool) async throws {
        let harness = try GuardedHarness(asking: asking)
        defer { harness.remove() }
        harness.desk.permissions = [AIPermission(client: Caller(client: harness.client, pid: getpid()).id, name: "Claude Code", reads: ["goals"])]
        try harness.listen()
        try await harness.vault.openDatabase().writer.write { try $0.execute(sql: "DROP TABLE ai_read") }
        let answer = try await harness.runner().call("read_goals", arguments: nil, client: harness.client)
        #expect(answer == .failure(VaultTools.unrecorded.message))
    }

    @Test("AI apps can't see the list")
    func hidden() async throws {
        let harness = try GuardedHarness(asking: false)
        defer { harness.remove() }
        #expect(try await !harness.runner().call("read_goals", arguments: nil, client: harness.client).isError)
        for sql in ["SELECT * FROM ai_read", "SELECT app FROM main.ai_read", "SELECT COUNT(*) FROM ai_read"] {
            #expect(try await harness.runner().call("run_sql", arguments: ["sql": .string(sql)], client: harness.client).isError, "\(sql)")
        }
        for tool in ["vault_overview", "describe_schema"] {
            #expect(try await !harness.runner().call(tool, arguments: nil, client: harness.client).text.contains("ai_read"), "\(tool)")
        }
    }
}

@Suite("Who is asking")
struct CallerTests {
    @Test("Names are readable and can't be used to write a message", arguments: [
        (ClientInfo(name: "claude-ai"), "Claude"),
        (ClientInfo(name: "claude-code"), "Claude Code"),
        (ClientInfo(name: "new-app", title: "New App"), "New App"),
        (ClientInfo(name: ""), "An AI app"),
        (ClientInfo(name: "a\nb"), "ab"),
        (ClientInfo(name: String(repeating: "a", count: 100)), String(repeating: "a", count: 40)),
    ])
    func names(client: ClientInfo, expected: String) {
        #expect(client.displayName == expected)
    }

    @Test("A running program knows its path, start and parents")
    func programs() throws {
        let program = try #require(RunningProgram(pid: getpid()))
        #expect(!program.path.isEmpty)
        #expect(program.startedAt < Date())
        #expect(program.parents.first?.pid == getppid())
        #expect(RunningProgram(pid: -5) == nil)
        #expect(RunningProgram.application(containing: "/Applications/A.app/Contents/Helpers/B.app/Contents/MacOS/b")?.path == "/Applications/A.app")
        #expect(RunningProgram.application(containing: "/usr/bin/zsh") == nil)
        #expect(RunningProgram.all(named: (program.path as NSString).lastPathComponent).contains { $0.pid == program.pid })
    }

    @Test("The FitVault app is found from the program inside it")
    func bundle() {
        #expect(FitVaultApp.bundle(containing: URL(fileURLWithPath: "/Applications/FitVault.app/Contents/MacOS/fitvault-mcp"))?.path == "/Applications/FitVault.app")
        #expect(FitVaultApp.bundle(containing: URL(fileURLWithPath: "/usr/local/bin/fitvault-mcp")) == nil)
        #expect(FitVaultApp.bundle(containing: nil) == nil)
    }
}
