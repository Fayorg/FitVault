import Foundation

enum ClaudeDesktop {
    static var configURL: URL {
        URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("Library/Application Support/Claude/claude_desktop_config.json")
    }

    static var isInstalled: Bool {
        FileManager.default.fileExists(atPath: configURL.deletingLastPathComponent().path)
    }

    static func currentText() -> String {
        (try? String(contentsOf: configURL, encoding: .utf8)) ?? "{}\n"
    }

    static func configuredCommand() -> String? {
        guard let data = currentText().data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let servers = object["mcpServers"] as? [String: Any],
              let entry = servers["fitvault"] as? [String: Any]
        else {
            return nil
        }
        return entry["command"] as? String
    }

    static func proposedText(command: String) throws -> String {
        let data = Data(currentText().utf8)
        var object = (try JSONSerialization.jsonObject(with: data.isEmpty ? Data("{}".utf8) : data) as? [String: Any]) ?? [:]
        var servers = object["mcpServers"] as? [String: Any] ?? [:]
        servers["fitvault"] = ["command": command]
        object["mcpServers"] = servers
        let output = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        return String(decoding: output, as: UTF8.self) + "\n"
    }

    static func apply(_ text: String) throws -> URL? {
        let manager = FileManager.default
        var backup: URL?
        if manager.fileExists(atPath: configURL.path) {
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyyMMdd-HHmmss"
            let url = configURL.deletingLastPathComponent().appendingPathComponent("claude_desktop_config.json.bak-fitvault-\(formatter.string(from: Date()))")
            try manager.copyItem(at: configURL, to: url)
            backup = url
        } else {
            try manager.createDirectory(at: configURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        try Data(text.utf8).write(to: configURL, options: .atomic)
        return backup
    }
}

enum ClaudeCode {
    static func addCommand(executable: String) -> String {
        "claude mcp add --scope user fitvault -- \"\(executable)\""
    }
}

enum CommandLineTool {
    static var linkURL: URL {
        URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".local/bin/fitvault")
    }

    static func installedTarget() -> String? {
        try? FileManager.default.destinationOfSymbolicLink(atPath: linkURL.path)
    }

    static func install(pointingTo executable: String) throws {
        let manager = FileManager.default
        try manager.createDirectory(at: linkURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if (try? manager.attributesOfItem(atPath: linkURL.path)) != nil {
            try manager.removeItem(at: linkURL)
        }
        try manager.createSymbolicLink(atPath: linkURL.path, withDestinationPath: executable)
    }
}
