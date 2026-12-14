import Foundation

public struct JSONConfigLocation: Sendable, Hashable {
    public let path: String
    public let serversKey: String
    public let includesType: Bool

    public init(path: String, serversKey: String = "mcpServers", includesType: Bool = false) {
        self.path = path
        self.serversKey = serversKey
        self.includesType = includesType
    }
}

public struct TOMLTool: Sendable, Hashable {
    public let command: String
    public let folder: String
    public let homeVariable: String?
    public let bundledPaths: [String]
    public let installPaths: [String]
    public let separatesCommand: Bool

    public static let codex = TOMLTool(
        command: "codex",
        folder: ".codex",
        homeVariable: "CODEX_HOME",
        bundledPaths: ["Contents/Resources/codex-cli/bin/codex", "Contents/Resources/codex"],
        installPaths: [],
        separatesCommand: true
    )

    public static let grok = TOMLTool(
        command: "grok",
        folder: ".grok",
        homeVariable: nil,
        bundledPaths: [],
        installPaths: [".grok/bin/grok"],
        separatesCommand: false
    )
}

public struct AIApp: Sendable, Hashable, Identifiable {
    public enum Integration: Sendable, Hashable {
        case jsonFile(JSONConfigLocation)
        case claudeCode
        case tomlCLI(TOMLTool)
        case deepLink(DeepLink, status: JSONConfigLocation)
        case manual(Manual)
    }

    public enum DeepLink: Sendable, Hashable {
        case vsCode
        case lmStudio
    }

    public enum Manual: Sendable, Hashable {
        case zed
        case generic
    }

    public let id: String
    public let name: String
    public let summary: String
    public let bundleIdentifiers: [String]
    public let applicationNames: [String]
    public let markers: [String]
    public let commands: [String]
    public let integration: Integration
    public let reloadHint: String?

    public var isManual: Bool {
        if case .manual = integration {
            return true
        }
        return false
    }
}

extension AIApp {
    public static let claudeDesktop = AIApp(
        id: "claude-desktop",
        name: "Claude Desktop",
        summary: "Anthropic's Claude app for Mac",
        bundleIdentifiers: ["com.anthropic.claudefordesktop"],
        applicationNames: ["Claude"],
        markers: ["Library/Application Support/Claude"],
        commands: [],
        integration: .jsonFile(JSONConfigLocation(path: "Library/Application Support/Claude/claude_desktop_config.json")),
        reloadHint: "Quit and reopen Claude Desktop to load FitVault."
    )

    public static let claudeCode = AIApp(
        id: "claude-code",
        name: "Claude Code",
        summary: "Anthropic's coding agent, in the terminal and in IDEs",
        bundleIdentifiers: [],
        applicationNames: [],
        markers: [".claude.json"],
        commands: ["claude"],
        integration: .claudeCode,
        reloadHint: "Start a new Claude Code session to use FitVault."
    )

    public static let codex = AIApp(
        id: "codex",
        name: "Codex",
        summary: "Codex chats in the ChatGPT desktop app, and the Codex CLI",
        bundleIdentifiers: ["com.openai.codex", "com.openai.chat"],
        applicationNames: ["ChatGPT", "Codex"],
        markers: [".codex"],
        commands: ["codex"],
        integration: .tomlCLI(.codex),
        reloadHint: "Start a new Codex chat to use FitVault. Regular ChatGPT chats run in the cloud and can't reach it."
    )

    public static let geminiCLI = AIApp(
        id: "gemini",
        name: "Gemini CLI",
        summary: "Google's Gemini agent in the terminal",
        bundleIdentifiers: [],
        applicationNames: [],
        markers: [".gemini/settings.json"],
        commands: ["gemini"],
        integration: .jsonFile(JSONConfigLocation(path: ".gemini/settings.json")),
        reloadHint: "Restart Gemini CLI to load FitVault."
    )

    public static let antigravity = AIApp(
        id: "antigravity",
        name: "Antigravity",
        summary: "Google's Antigravity agent, in the terminal and the IDE",
        bundleIdentifiers: [],
        applicationNames: ["Antigravity"],
        markers: [".gemini/antigravity-cli", ".gemini/antigravity", ".gemini/config/mcp_config.json"],
        commands: ["agy"],
        integration: .jsonFile(JSONConfigLocation(path: ".gemini/config/mcp_config.json")),
        reloadHint: "Start a new Antigravity session to load FitVault."
    )

    public static let grok = AIApp(
        id: "grok",
        name: "Grok CLI",
        summary: "xAI's Grok agent in the terminal",
        bundleIdentifiers: [],
        applicationNames: [],
        markers: [".grok"],
        commands: ["grok"],
        integration: .tomlCLI(.grok),
        reloadHint: "Start a new Grok session to use FitVault."
    )

    public static let vsCode = AIApp(
        id: "vscode",
        name: "VS Code",
        summary: "GitHub Copilot in Visual Studio Code",
        bundleIdentifiers: ["com.microsoft.VSCode"],
        applicationNames: ["Visual Studio Code"],
        markers: [],
        commands: [],
        integration: .deepLink(.vsCode, status: JSONConfigLocation(path: "Library/Application Support/Code/User/mcp.json", serversKey: "servers", includesType: true)),
        reloadHint: "Confirm the install in VS Code."
    )

    public static let cursor = AIApp(
        id: "cursor",
        name: "Cursor",
        summary: "Cursor's agent and chat",
        bundleIdentifiers: ["com.todesktop.230313mzl4w4u92"],
        applicationNames: ["Cursor"],
        markers: [".cursor"],
        commands: [],
        integration: .jsonFile(JSONConfigLocation(path: ".cursor/mcp.json")),
        reloadHint: "Check that FitVault is turned on in Cursor's MCP settings."
    )

    public static let windsurf = AIApp(
        id: "windsurf",
        name: "Windsurf",
        summary: "Windsurf's Cascade agent",
        bundleIdentifiers: ["com.exafunction.windsurf"],
        applicationNames: ["Windsurf"],
        markers: [".codeium/windsurf"],
        commands: [],
        integration: .jsonFile(JSONConfigLocation(path: ".codeium/windsurf/mcp_config.json")),
        reloadHint: "Refresh the MCP servers in Windsurf to load FitVault."
    )

    public static let lmStudio = AIApp(
        id: "lm-studio",
        name: "LM Studio",
        summary: "Local models with tools",
        bundleIdentifiers: ["ai.elementlabs.lmstudio"],
        applicationNames: ["LM Studio"],
        markers: [],
        commands: [],
        integration: .deepLink(.lmStudio, status: JSONConfigLocation(path: ".lmstudio/mcp.json")),
        reloadHint: "Confirm the install in LM Studio."
    )

    public static let zed = AIApp(
        id: "zed",
        name: "Zed",
        summary: "Zed's agent panel",
        bundleIdentifiers: ["dev.zed.Zed"],
        applicationNames: ["Zed"],
        markers: [],
        commands: [],
        integration: .manual(.zed),
        reloadHint: nil
    )

    public static let other = AIApp(
        id: "other",
        name: "Other apps",
        summary: "Any app that can run a local MCP server",
        bundleIdentifiers: [],
        applicationNames: [],
        markers: [],
        commands: [],
        integration: .manual(.generic),
        reloadHint: nil
    )

    public static let all: [AIApp] = [claudeDesktop, claudeCode, codex, geminiCLI, antigravity, grok, vsCode, cursor, windsurf, lmStudio, zed, other]

    static let aliases = ["chatgpt": "codex"]

    public static func named(_ id: String) -> AIApp? {
        let key = aliases[id.lowercased()] ?? id.lowercased()
        return all.first { $0.id == key || $0.name.lowercased() == key }
    }
}
