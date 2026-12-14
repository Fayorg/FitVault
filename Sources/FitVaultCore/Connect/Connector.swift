import Foundation

public enum ConnectionState: Sendable, Equatable {
    case connected
    case otherCommand(String)
    case notConnected
    case unreadable(String)
}

public enum ConnectOutcome: Sendable, Equatable {
    case changed(backup: URL?)
    case unchanged
    case openedApp
}

public struct Connector: Sendable {
    public static let serverName = "fitvault"

    public let server: String
    public let environment: ConnectorEnvironment

    public init(server: String, environment: ConnectorEnvironment = .live()) {
        self.server = server
        self.environment = environment
    }

    static let zedSettings = JSONConfigLocation(path: ".config/zed/settings.json", serversKey: "context_servers")

    public var claudeCodeConfig: URL {
        if let directory = environment.variables["CLAUDE_CONFIG_DIR"], !directory.isEmpty {
            return URL(fileURLWithPath: (directory as NSString).expandingTildeInPath, isDirectory: true).appendingPathComponent(".claude.json")
        }
        return environment.home.appendingPathComponent(".claude.json")
    }

    public func tomlConfig(_ tool: TOMLTool) -> URL {
        if let variable = tool.homeVariable, let directory = environment.variables[variable], !directory.isEmpty {
            return URL(fileURLWithPath: (directory as NSString).expandingTildeInPath, isDirectory: true).appendingPathComponent("config.toml")
        }
        return environment.home.appendingPathComponent(tool.folder).appendingPathComponent("config.toml")
    }

    public func configFile(for app: AIApp) -> URL? {
        switch app.integration {
        case .jsonFile(let location), .deepLink(_, let location):
            return environment.file(location.path)
        case .claudeCode:
            return claudeCodeConfig
        case .tomlCLI(let tool):
            return tomlConfig(tool)
        case .manual(.zed):
            return environment.file(Self.zedSettings.path)
        case .manual(.generic):
            return nil
        }
    }

    public func applicationURL(for app: AIApp) -> URL? {
        environment.applicationURLs(app).first
    }

    public func isInstalled(_ app: AIApp) async -> Bool {
        if !environment.applicationURLs(app).isEmpty {
            return true
        }
        if app.markers.contains(where: { environment.exists(environment.file($0)) }) {
            return true
        }
        for command in app.commands where await executable(command, for: app) != nil {
            return true
        }
        return false
    }

    public func state(of app: AIApp) async -> ConnectionState {
        let command: String?
        do {
            switch app.integration {
            case .jsonFile(let location), .deepLink(_, let location):
                command = try jsonFile(location).command(Self.serverName, lenient: true)
            case .claudeCode:
                command = try JSONConfigFile(url: claudeCodeConfig, serversKey: "mcpServers").command(Self.serverName, lenient: true)
            case .tomlCLI(let tool):
                command = (try? String(contentsOf: tomlConfig(tool), encoding: .utf8)).flatMap { TOMLServers.command(Self.serverName, in: $0) }
            case .manual(.zed):
                command = try jsonFile(Self.zedSettings).command(Self.serverName, lenient: true)
            case .manual(.generic):
                command = nil
            }
        } catch {
            return .unreadable(error.localizedDescription)
        }
        guard let command else {
            return .notConnected
        }
        return Self.same(command, server) ? .connected : .otherCommand(command)
    }

    public func connect(_ app: AIApp) async throws -> ConnectOutcome {
        switch app.integration {
        case .jsonFile(let location):
            let file = jsonFile(location)
            guard let data = try file.proposal(setting: Self.serverName, command: server, includesType: location.includesType) else {
                return .unchanged
            }
            return .changed(backup: try file.write(data, at: environment.clock()))
        case .claudeCode:
            return try await connectClaudeCode()
        case .tomlCLI(let tool):
            return try await connectTOML(app, tool)
        case .deepLink(let link, _):
            if await state(of: app) == .connected {
                return .unchanged
            }
            try await open(deepLink(link))
            return .openedApp
        case .manual:
            throw ConnectError("\(app.name) can't be connected automatically. \(instructions(for: app))\n\(snippet(for: app))")
        }
    }

    public func disconnect(_ app: AIApp) async throws -> ConnectOutcome {
        switch app.integration {
        case .jsonFile(let location):
            let file = jsonFile(location)
            guard let data = try file.proposal(removing: Self.serverName) else {
                return .unchanged
            }
            return .changed(backup: try file.write(data, at: environment.clock()))
        case .deepLink(_, let location):
            let file = jsonFile(location)
            let data: Data?
            do {
                data = try file.proposal(removing: Self.serverName)
            } catch {
                throw ConnectError("\(file.url.lastPathComponent) has comments, so FitVault won't rewrite it. Remove FitVault from \(app.name)'s MCP server list instead.")
            }
            guard let data else {
                return .unchanged
            }
            return .changed(backup: try file.write(data, at: environment.clock()))
        case .claudeCode:
            if await state(of: app) == .notConnected {
                return .unchanged
            }
            guard let claude = await executable("claude", for: app) else {
                throw ConnectError("FitVault couldn't find the claude command. In a terminal, run:\nclaude mcp remove --scope user \(Self.serverName)")
            }
            try await check(run(claude, ["mcp", "remove", "--scope", "user", Self.serverName]), "claude mcp remove")
            return .changed(backup: nil)
        case .tomlCLI(let tool):
            if await state(of: app) == .notConnected {
                return .unchanged
            }
            guard let binary = await executable(tool.command, for: app) else {
                throw ConnectError("FitVault couldn't find the \(tool.command) command. Delete the [mcp_servers.\(Self.serverName)] table from \(tomlConfig(tool).path).")
            }
            try await check(run(binary, ["mcp", "remove", Self.serverName]), "\(tool.command) mcp remove")
            return .changed(backup: nil)
        case .manual:
            throw ConnectError("Remove FitVault in \(app.name)'s own settings.")
        }
    }

    public func snippet(for app: AIApp) -> String {
        switch app.integration {
        case .claudeCode:
            return claudeCodeCommand
        case .tomlCLI:
            return TOMLServers.table(Self.serverName, command: server)
        case .jsonFile(let location), .deepLink(_, let location):
            return Self.json([location.serversKey: [Self.serverName: entry(location)]])
        case .manual(.zed):
            return Self.json(["context_servers": [Self.serverName: ["command": server, "args": [String]()]]])
        case .manual(.generic):
            return Self.json(["mcpServers": [Self.serverName: ["command": server]]])
        }
    }

    public func instructions(for app: AIApp) -> String {
        switch app.integration {
        case .claudeCode:
            return "In a terminal, run:"
        case .tomlCLI(let tool):
            return "Add this to \(Self.display(tomlConfig(tool), home: environment.home)):"
        case .jsonFile(let location), .deepLink(_, let location):
            return "Add this to \(Self.display(environment.file(location.path), home: environment.home)):"
        case .manual(.zed):
            return "In Zed, open Settings > AI > MCP Servers and add a local server that runs \(server), or add this to ~/.config/zed/settings.json:"
        case .manual(.generic):
            return "Add a local (stdio) MCP server named \(Self.serverName) that runs \(server). Apps that take a JSON config accept this:"
        }
    }

    public var claudeCodeCommand: String {
        "claude mcp add --scope user \(Self.serverName) -- \(Self.shellQuoted(server))"
    }

    func entry(_ location: JSONConfigLocation) -> [String: Any] {
        location.includesType ? ["type": "stdio", "command": server] : ["command": server]
    }

    func jsonFile(_ location: JSONConfigLocation) -> JSONConfigFile {
        JSONConfigFile(url: environment.file(location.path), serversKey: location.serversKey)
    }

    func connectClaudeCode() async throws -> ConnectOutcome {
        let current = await state(of: .claudeCode)
        if current == .connected {
            return .unchanged
        }
        guard let claude = await executable("claude", for: .claudeCode) else {
            throw ConnectError("FitVault couldn't find the claude command. In a terminal, run:\n\(claudeCodeCommand)")
        }
        if case .otherCommand = current {
            try await check(run(claude, ["mcp", "remove", "--scope", "user", Self.serverName]), "claude mcp remove")
        }
        try await check(run(claude, ["mcp", "add", "--scope", "user", Self.serverName, "--", server]), "claude mcp add")
        return .changed(backup: nil)
    }

    func connectTOML(_ app: AIApp, _ tool: TOMLTool) async throws -> ConnectOutcome {
        let current = await state(of: app)
        if current == .connected {
            return .unchanged
        }
        let config = tomlConfig(tool)
        if let binary = await executable(tool.command, for: app) {
            let arguments = ["mcp", "add", Self.serverName] + (tool.separatesCommand ? ["--", server] : [server])
            try await check(run(binary, arguments), "\(tool.command) mcp add")
            return .changed(backup: nil)
        }
        guard current == .notConnected else {
            throw ConnectError("FitVault couldn't find the \(tool.command) command, so it won't edit the existing \(Self.serverName) entry in \(config.path). Replace it with:\n\(snippet(for: app))")
        }
        var text = (try? String(contentsOf: config, encoding: .utf8)) ?? ""
        if !text.isEmpty {
            text += text.hasSuffix("\n") ? "\n" : "\n\n"
        }
        text += TOMLServers.table(Self.serverName, command: server)
        return .changed(backup: try ConfigWriter.write(Data(text.utf8), to: config, at: environment.clock()))
    }

    func executable(_ command: String, for app: AIApp) async -> URL? {
        var bundled: [URL] = []
        if case .tomlCLI(let tool) = app.integration, tool.command == command {
            for application in environment.applicationURLs(app) {
                bundled += tool.bundledPaths.map { application.appendingPathComponent($0) }
            }
            bundled += tool.installPaths.map { environment.file($0) }
        }
        return await environment.locate(command, bundled: bundled)
    }

    func run(_ executable: URL, _ arguments: [String]) async throws -> CommandResult {
        try await environment.runner.run(executable, arguments, environment: await environment.processEnvironment(for: executable), directory: environment.home)
    }

    func check(_ result: CommandResult, _ label: String) throws {
        guard result.status == 0 else {
            let output = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
            throw ConnectError("\(label) failed\(output.isEmpty ? "" : ": \(output)")")
        }
    }

    func open(_ url: URL) async throws {
        let opener = URL(fileURLWithPath: "/usr/bin/open")
        try check(await environment.runner.run(opener, [url.absoluteString], environment: environment.variables, directory: environment.home), "open")
    }

    func deepLink(_ link: AIApp.DeepLink) -> URL {
        switch link {
        case .vsCode:
            let configuration = Self.json(["name": Self.serverName, "type": "stdio", "command": server], pretty: false)
            return URL(string: "vscode:mcp/install?\(Self.percentEncoded(configuration))")!
        case .lmStudio:
            let configuration = Data(Self.json(["command": server], pretty: false).utf8).base64EncodedString()
            return URL(string: "lmstudio://add_mcp?name=\(Self.serverName)&config=\(Self.percentEncoded(configuration))")!
        }
    }

    static func same(_ configured: String, _ server: String) -> Bool {
        if configured == server {
            return true
        }
        let left = URL(fileURLWithPath: (configured as NSString).expandingTildeInPath).resolvingSymlinksInPath().path
        let right = URL(fileURLWithPath: (server as NSString).expandingTildeInPath).resolvingSymlinksInPath().path
        return left == right
    }

    static func json(_ object: [String: Any], pretty: Bool = true) -> String {
        var options: JSONSerialization.WritingOptions = [.sortedKeys, .withoutEscapingSlashes]
        if pretty {
            options.insert(.prettyPrinted)
        }
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: options) else {
            return "{}"
        }
        return String(decoding: data, as: UTF8.self)
    }

    static func percentEncoded(_ text: String) -> String {
        var allowed = CharacterSet.alphanumerics.intersection(CharacterSet(charactersIn: Unicode.Scalar(0)..<Unicode.Scalar(128)))
        allowed.insert(charactersIn: "-._~")
        return text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text
    }

    static func shellQuoted(_ text: String) -> String {
        let safe = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "/._-+:@%"))
        if !text.isEmpty, text.unicodeScalars.allSatisfy({ safe.contains($0) && $0.isASCII }) {
            return text
        }
        return "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func display(_ url: URL, home: URL) -> String {
        let path = url.path
        let root = home.path.hasSuffix("/") ? String(home.path.dropLast()) : home.path
        if path.hasPrefix(root + "/") {
            return "~" + path.dropFirst(root.count)
        }
        return path
    }
}
