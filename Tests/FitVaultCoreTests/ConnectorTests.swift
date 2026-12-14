import Foundation
import Testing
@testable import FitVaultCore

actor RecordingRunner: CommandRunner {
    struct Call: Equatable {
        let executable: String
        let arguments: [String]
    }

    var calls: [Call] = []
    var status: Int32 = 0
    var output = ""

    func fail(with output: String) {
        status = 1
        self.output = output
    }

    func run(_ executable: URL, _ arguments: [String], environment: [String: String], directory: URL) async throws -> CommandResult {
        calls.append(Call(executable: executable.path, arguments: arguments))
        return CommandResult(status: status, output: output)
    }
}

struct ConnectHarness {
    static let server = "/Applications/FitVault.app/Contents/MacOS/fitvault-mcp"

    let home: URL
    let bin: URL
    let applications: URL
    let runner = RecordingRunner()

    init() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent("fitvault-connect-\(UUID().uuidString)", isDirectory: true)
        bin = home.appendingPathComponent("bin", isDirectory: true)
        applications = home.appendingPathComponent("Applications", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: applications, withIntermediateDirectories: true)
    }

    func connector(server: String = server, variables: [String: String] = [:]) -> Connector {
        let applications = applications
        var all = variables
        all["PATH"] = bin.path
        let environment = ConnectorEnvironment(
            home: home,
            variables: all,
            applicationURLs: { app in
                app.applicationNames
                    .map { applications.appendingPathComponent("\($0).app", isDirectory: true) }
                    .filter { FileManager.default.fileExists(atPath: $0.path) }
            },
            loginShellPath: { [] },
            runner: runner,
            clock: { Date(timeIntervalSince1970: 1_800_000_000) }
        )
        return Connector(server: server, environment: environment)
    }

    func url(_ path: String) -> URL {
        home.appendingPathComponent(path)
    }

    func write(_ path: String, _ text: String) throws {
        let url = url(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    func read(_ path: String) -> String? {
        try? String(contentsOf: url(path), encoding: .utf8)
    }

    func json(_ path: String) throws -> [String: Any] {
        let data = try Data(contentsOf: url(path))
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func executable(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\n".utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }

    func command(_ name: String) throws -> URL {
        let url = bin.appendingPathComponent(name)
        try executable(url)
        return url
    }

    func backups(in folder: String) -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: url(folder).path)) ?? []
        return names.filter { $0.contains(".bak-fitvault-") }.sorted()
    }
}

@Suite("Connecting AI apps")
struct ConnectorTests {
    let desktopConfig = "Library/Application Support/Claude/claude_desktop_config.json"

    @Test("Claude Desktop keeps other servers and settings and is backed up once")
    func claudeDesktop() async throws {
        let harness = try ConnectHarness()
        let original = #"{"mcpServers":{"other":{"command":"/bin/other"}},"preferences":{"theme":"dark"}}"#
        try harness.write(desktopConfig, original)
        let connector = harness.connector()
        #expect(await connector.state(of: .claudeDesktop) == .notConnected)

        let outcome = try await connector.connect(.claudeDesktop)
        guard case .changed(let backup?) = outcome else {
            Issue.record("Expected a backup, got \(outcome)")
            return
        }
        #expect(try String(contentsOf: backup, encoding: .utf8) == original)
        let object = try harness.json(desktopConfig)
        let servers = try #require(object["mcpServers"] as? [String: Any])
        #expect((servers["fitvault"] as? [String: Any])?["command"] as? String == ConnectHarness.server)
        #expect((servers["other"] as? [String: Any])?["command"] as? String == "/bin/other")
        #expect((object["preferences"] as? [String: Any])?["theme"] as? String == "dark")
        #expect(await connector.state(of: .claudeDesktop) == .connected)

        #expect(try await connector.connect(.claudeDesktop) == .unchanged)
        #expect(harness.backups(in: "Library/Application Support/Claude").count == 1)

        _ = try await connector.disconnect(.claudeDesktop)
        let after = try #require(try harness.json(desktopConfig)["mcpServers"] as? [String: Any])
        #expect(after["fitvault"] == nil)
        #expect(after["other"] != nil)
        #expect(await connector.state(of: .claudeDesktop) == .notConnected)
        #expect(try await connector.disconnect(.claudeDesktop) == .unchanged)
    }

    @Test("A missing config file is created without a backup")
    func createsFile() async throws {
        let harness = try ConnectHarness()
        let connector = harness.connector()
        #expect(try await connector.connect(.geminiCLI) == .changed(backup: nil))
        let servers = try #require(try harness.json(".gemini/settings.json")["mcpServers"] as? [String: Any])
        #expect((servers["fitvault"] as? [String: Any])?["command"] as? String == ConnectHarness.server)
    }

    @Test("Invalid JSON is left alone")
    func invalidJSON() async throws {
        let harness = try ConnectHarness()
        try harness.write(".cursor/mcp.json", "{ // mine\n \"mcpServers\": {} }")
        let connector = harness.connector()
        await #expect(throws: ConnectError.self) {
            try await connector.connect(.cursor)
        }
        #expect(harness.read(".cursor/mcp.json") == "{ // mine\n \"mcpServers\": {} }")
        #expect(harness.backups(in: ".cursor").isEmpty)
    }

    @Test("Updating keeps extra settings and reports other copies of FitVault")
    func updatesEntry() async throws {
        let harness = try ConnectHarness()
        try harness.write(".codeium/windsurf/mcp_config.json", #"{"mcpServers":{"fitvault":{"command":"/old/fitvault-mcp","env":{"FITVAULT_HOME":"/data"}}}}"#)
        let connector = harness.connector()
        #expect(await connector.state(of: .windsurf) == .otherCommand("/old/fitvault-mcp"))
        _ = try await connector.connect(.windsurf)
        let entry = try #require((try harness.json(".codeium/windsurf/mcp_config.json")["mcpServers"] as? [String: Any])?["fitvault"] as? [String: Any])
        #expect(entry["command"] as? String == ConnectHarness.server)
        #expect((entry["env"] as? [String: String])?["FITVAULT_HOME"] == "/data")
    }

    @Test("A symlink to the same server counts as connected")
    func symlink() async throws {
        let harness = try ConnectHarness()
        let server = harness.home.appendingPathComponent("FitVault.app/Contents/MacOS/fitvault-mcp")
        try harness.executable(server)
        let link = harness.home.appendingPathComponent(".local/bin/fitvault-mcp")
        try FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: server)
        try harness.write(".cursor/mcp.json", #"{"mcpServers":{"fitvault":{"command":"\#(link.path)"}}}"#)
        #expect(await harness.connector(server: server.path).state(of: .cursor) == .connected)
    }

    @Test("VS Code config with comments is read for status, and the install goes through VS Code")
    func vsCode() async throws {
        let harness = try ConnectHarness()
        let connector = harness.connector()
        #expect(try await connector.connect(.vsCode) == .openedApp)
        let calls = await harness.runner.calls
        #expect(calls.count == 1)
        #expect(calls.first?.executable == "/usr/bin/open")
        let link = try #require(calls.first?.arguments.first)
        #expect(link.hasPrefix("vscode:mcp/install?"))
        let encoded = String(link.dropFirst("vscode:mcp/install?".count))
        let payload = try #require(encoded.removingPercentEncoding)
        let object = try #require(try JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: String])
        #expect(object == ["name": "fitvault", "type": "stdio", "command": ConnectHarness.server])

        try harness.write("Library/Application Support/Code/User/mcp.json", """
        {
          // added by hand
          "servers": {
            "fitvault": { "type": "stdio", "command": "\(ConnectHarness.server)", },
          },
        }
        """)
        #expect(await connector.state(of: .vsCode) == .connected)
        #expect(try await connector.connect(.vsCode) == .unchanged)
        await #expect(throws: ConnectError.self) {
            try await connector.disconnect(.vsCode)
        }
    }

    @Test("LM Studio gets a deep link with a base64 config")
    func lmStudio() async throws {
        let harness = try ConnectHarness()
        let connector = harness.connector()
        #expect(try await connector.connect(.lmStudio) == .openedApp)
        let link = try #require(await harness.runner.calls.first?.arguments.first)
        let components = try #require(URLComponents(string: link))
        #expect(components.scheme == "lmstudio")
        #expect(components.host == "add_mcp")
        #expect(components.queryItems?.first { $0.name == "name" }?.value == "fitvault")
        let config = try #require(components.queryItems?.first { $0.name == "config" }?.value)
        let decoded = try #require(Data(base64Encoded: config))
        #expect(try JSONSerialization.jsonObject(with: decoded) as? [String: String] == ["command": ConnectHarness.server])
    }

    @Test("Claude Code is connected with its own command")
    func claudeCode() async throws {
        let harness = try ConnectHarness()
        let connector = harness.connector()
        await #expect(throws: ConnectError.self) {
            try await connector.connect(.claudeCode)
        }

        let claude = try harness.command("claude")
        #expect(await connector.isInstalled(.claudeCode))
        #expect(try await connector.connect(.claudeCode) == .changed(backup: nil))
        #expect(await harness.runner.calls == [
            .init(executable: claude.path, arguments: ["mcp", "add", "--scope", "user", "fitvault", "--", ConnectHarness.server]),
        ])
    }

    @Test("Claude Code replaces an entry that points elsewhere and reads CLAUDE_CONFIG_DIR")
    func claudeCodeReplace() async throws {
        let harness = try ConnectHarness()
        let claude = try harness.command("claude")
        try harness.write("config/.claude.json", #"{"mcpServers":{"fitvault":{"type":"stdio","command":"/old/fitvault-mcp"}}}"#)
        let connector = harness.connector(variables: ["CLAUDE_CONFIG_DIR": harness.url("config").path])
        #expect(await connector.state(of: .claudeCode) == .otherCommand("/old/fitvault-mcp"))
        _ = try await connector.connect(.claudeCode)
        #expect(await harness.runner.calls.map(\.arguments) == [
            ["mcp", "remove", "--scope", "user", "fitvault"],
            ["mcp", "add", "--scope", "user", "fitvault", "--", ConnectHarness.server],
        ])
        #expect(await harness.runner.calls.allSatisfy { $0.executable == claude.path })

        try harness.write("config/.claude.json", #"{"mcpServers":{"fitvault":{"command":"\#(ConnectHarness.server)"}}}"#)
        #expect(try await connector.connect(.claudeCode) == .unchanged)
        _ = try await connector.disconnect(.claudeCode)
        #expect(await harness.runner.calls.last?.arguments == ["mcp", "remove", "--scope", "user", "fitvault"])
    }

    @Test("A failing command is reported")
    func failingCommand() async throws {
        let harness = try ConnectHarness()
        _ = try harness.command("claude")
        await harness.runner.fail(with: "MCP server fitvault already exists in user config")
        do {
            _ = try await harness.connector().connect(.claudeCode)
            Issue.record("Expected an error")
        } catch let error as ConnectError {
            #expect(error.message.contains("already exists"))
        }
    }

    @Test("Codex uses the codex command bundled in the ChatGPT app")
    func codexBundled() async throws {
        let harness = try ConnectHarness()
        let codex = harness.applications.appendingPathComponent("ChatGPT.app/Contents/Resources/codex-cli/bin/codex")
        try harness.executable(codex)
        let connector = harness.connector()
        #expect(await connector.isInstalled(.codex))
        #expect(try await connector.connect(.codex) == .changed(backup: nil))
        #expect(await harness.runner.calls == [
            .init(executable: codex.path, arguments: ["mcp", "add", "fitvault", "--", ConnectHarness.server]),
        ])
    }

    @Test("Without codex, a new table is appended and an existing one is left alone")
    func codexFallback() async throws {
        let harness = try ConnectHarness()
        let original = "model = \"gpt\"\n\n[mcp_servers.other]\ncommand = \"/bin/other\""
        try harness.write(".codex/config.toml", original)
        let connector = harness.connector()
        guard case .changed(let backup?) = try await connector.connect(.codex) else {
            Issue.record("Expected a backup")
            return
        }
        #expect(try String(contentsOf: backup, encoding: .utf8) == original)
        let text = try #require(harness.read(".codex/config.toml"))
        #expect(text.hasPrefix(original + "\n\n[mcp_servers.fitvault]\n"))
        #expect(await connector.state(of: .codex) == .connected)
        #expect(await harness.runner.calls.isEmpty)

        try harness.write(".codex/config.toml", "[mcp_servers.fitvault]\ncommand = \"/old/fitvault-mcp\"\n")
        await #expect(throws: ConnectError.self) {
            try await connector.connect(.codex)
        }
        #expect(harness.read(".codex/config.toml") == "[mcp_servers.fitvault]\ncommand = \"/old/fitvault-mcp\"\n")
    }

    @Test("CODEX_HOME moves the Codex config")
    func codexHome() async throws {
        let harness = try ConnectHarness()
        try harness.write("codex-home/config.toml", "[mcp_servers.fitvault]\ncommand = \"\(ConnectHarness.server)\"\n")
        let connector = harness.connector(variables: ["CODEX_HOME": harness.url("codex-home").path])
        #expect(await connector.state(of: .codex) == .connected)
    }

    @Test("Grok CLI is connected with its own command, found in ~/.grok/bin")
    func grok() async throws {
        let harness = try ConnectHarness()
        let grok = harness.url(".grok/bin/grok")
        try harness.executable(grok)
        let connector = harness.connector()
        #expect(await connector.isInstalled(.grok))
        #expect(try await connector.connect(.grok) == .changed(backup: nil))
        #expect(await harness.runner.calls == [
            .init(executable: grok.path, arguments: ["mcp", "add", "fitvault", ConnectHarness.server]),
        ])
        try harness.write(".grok/config.toml", "[mcp_servers.fitvault]\ncommand = \"\(ConnectHarness.server)\"\nargs = []\nenabled = true\n")
        #expect(await connector.state(of: .grok) == .connected)
        _ = try await connector.disconnect(.grok)
        #expect(await harness.runner.calls.last?.arguments == ["mcp", "remove", "fitvault"])
    }

    @Test("Antigravity is written to its shared MCP config, even when the file is empty")
    func antigravity() async throws {
        let harness = try ConnectHarness()
        try harness.write(".gemini/config/mcp_config.json", "")
        let connector = harness.connector()
        #expect(await connector.isInstalled(.antigravity))
        #expect(await connector.isInstalled(.geminiCLI) == false)
        #expect(try await connector.connect(.antigravity) == .changed(backup: nil))
        #expect(harness.backups(in: ".gemini/config").isEmpty)
        let servers = try #require(try harness.json(".gemini/config/mcp_config.json")["mcpServers"] as? [String: Any])
        #expect((servers["fitvault"] as? [String: Any])?["command"] as? String == ConnectHarness.server)
        #expect(await connector.state(of: .antigravity) == .connected)
    }

    @Test("The TOML config reader handles the ways a server can be written")
    func tomlReader() {
        #expect(TOMLServers.command("fitvault", in: "[mcp_servers.fitvault]\nargs = []\ncommand = \"/a/b\"\n[mcp_servers.fitvault.env]\nX = \"1\"") == "/a/b")
        #expect(TOMLServers.command("fitvault", in: "[mcp_servers.\"fitvault\"] # mine\ncommand = '/a b/c'") == "/a b/c")
        #expect(TOMLServers.command("fitvault", in: "[mcp_servers]\nfitvault = { command = \"/x\", args = [] }") == "/x")
        #expect(TOMLServers.command("fitvault", in: "[mcp_servers]\nfitvault.command = \"/y\"") == "/y")
        #expect(TOMLServers.command("fitvault", in: "[mcp_servers.fitvault]\n# command = \"/no\"\ncommand = \"/q\\\"x\\u00e9\"") == "/q\"xé")
        #expect(TOMLServers.command("fitvault", in: "[mcp_servers.other]\ncommand = \"/z\"\n[mcp_servers.fitvault]\nstartup_command = \"/no\"") == nil)
        #expect(TOMLServers.command("fitvault", in: "command = \"/top\"") == nil)
        let tricky = "/Applications/Fit \"Vault\"\\x.app/fitvault-mcp"
        #expect(TOMLServers.command("fitvault", in: TOMLServers.table("fitvault", command: tricky)) == tricky)
    }

    @Test("JSON with comments is cleaned up for reading")
    func jsonc() throws {
        let text = """
        {
          // comment
          "url": "https://example.com//path", /* block */
          "quote": "a \\" // not a comment",
          "list": [1, 2,],
        }
        """
        let object = try #require(try JSONSerialization.jsonObject(with: Data(JSONC.strip(text).utf8)) as? [String: Any])
        #expect(object["url"] as? String == "https://example.com//path")
        #expect(object["quote"] as? String == "a \" // not a comment")
        #expect((object["list"] as? [Int]) == [1, 2])
    }

    @Test("Apps are detected from their app, folder or command")
    func detection() async throws {
        let harness = try ConnectHarness()
        let connector = harness.connector()
        #expect(await connector.isInstalled(.cursor) == false)
        try FileManager.default.createDirectory(at: harness.url(".cursor"), withIntermediateDirectories: true)
        #expect(await connector.isInstalled(.cursor))
        #expect(await connector.isInstalled(.claudeDesktop) == false)
        try FileManager.default.createDirectory(at: harness.applications.appendingPathComponent("Claude.app"), withIntermediateDirectories: true)
        #expect(await connector.isInstalled(.claudeDesktop))
        #expect(connector.applicationURL(for: .claudeDesktop)?.lastPathComponent == "Claude.app")
        #expect(await connector.isInstalled(.geminiCLI) == false)
        _ = try harness.command("gemini")
        #expect(await connector.isInstalled(.geminiCLI))
    }

    @Test("Snippets for adding FitVault by hand")
    func snippets() throws {
        let harness = try ConnectHarness()
        let connector = harness.connector(server: "/Applications/Fit Vault.app/Contents/MacOS/fitvault-mcp")
        #expect(connector.claudeCodeCommand == "claude mcp add --scope user fitvault -- '/Applications/Fit Vault.app/Contents/MacOS/fitvault-mcp'")
        #expect(harness.connector().claudeCodeCommand == "claude mcp add --scope user fitvault -- \(ConnectHarness.server)")
        let generic = try #require(try JSONSerialization.jsonObject(with: Data(connector.snippet(for: .other).utf8)) as? [String: Any])
        #expect(((generic["mcpServers"] as? [String: Any])?["fitvault"] as? [String: Any])?["command"] as? String == connector.server)
        let zed = try #require(try JSONSerialization.jsonObject(with: Data(connector.snippet(for: .zed).utf8)) as? [String: Any])
        #expect(((zed["context_servers"] as? [String: Any])?["fitvault"] as? [String: Any])?["command"] as? String == connector.server)
        let code = try #require(try JSONSerialization.jsonObject(with: Data(connector.snippet(for: .vsCode).utf8)) as? [String: Any])
        #expect(((code["servers"] as? [String: Any])?["fitvault"] as? [String: Any])?["type"] as? String == "stdio")
        #expect(connector.snippet(for: .codex).hasPrefix("[mcp_servers.fitvault]\ncommand = \""))
        #expect(connector.instructions(for: .cursor) == "Add this to ~/.cursor/mcp.json:")
    }

    @Test("Manual apps explain what to do instead of changing anything")
    func manual() async throws {
        let harness = try ConnectHarness()
        let connector = harness.connector()
        await #expect(throws: ConnectError.self) {
            try await connector.connect(.zed)
        }
        #expect(await connector.state(of: .other) == .notConnected)
        try harness.write(".config/zed/settings.json", #"{"context_servers":{"fitvault":{"command":"\#(ConnectHarness.server)","args":[]}}}"#)
        #expect(await connector.state(of: .zed) == .connected)
    }

    @Test("Every app has a unique id and can be found by name")
    func catalog() {
        let ids = AIApp.all.map(\.id)
        #expect(Set(ids).count == ids.count)
        #expect(AIApp.named("ChatGPT") == .codex)
        #expect(AIApp.named("codex") == .codex)
        #expect(AIApp.named("copilot") == nil)
        #expect(AIApp.named("chatgpt") == .codex)
        #expect(AIApp.named("Claude Desktop") == .claudeDesktop)
        #expect(AIApp.named("gemini") == .geminiCLI)
    }
}
