import Darwin
import Foundation
import MCP

public struct ClientInfo: Codable, Sendable, Hashable {
    public static let commandLine = ClientInfo(name: "fitvault-cli")

    public let name: String
    public let title: String?

    public init(name: String, title: String? = nil) {
        self.name = name
        self.title = title
    }

    static let known = [
        "claude-ai": "Claude",
        "claude-code": "Claude Code",
        "codex-mcp-client": "Codex",
        "gemini-cli-mcp-client": "Gemini CLI",
        "cursor-vscode": "Cursor",
        "Visual Studio Code": "VS Code",
        "fitvault-cli": "The fitvault command",
    ]

    var displayName: String {
        if let known = Self.known[name] {
            return known
        }
        let clean = (title ?? name).filter { !$0.isNewline && $0.isASCII }.trimmingCharacters(in: .whitespaces)
        return clean.isEmpty ? "An AI app" : String(clean.prefix(40))
    }
}

public struct RunningProgram: Sendable, Hashable {
    public let pid: pid_t
    public let path: String
    public let startedAt: Date

    public init?(pid: pid_t) {
        guard let info = Self.info(pid) else {
            return nil
        }
        var buffer = [CChar](repeating: 0, count: Int(4 * MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        self.pid = pid
        path = length > 0 ? String(decoding: buffer.prefix(Int(length)).map(UInt8.init(bitPattern:)), as: UTF8.self) : ""
        let start = info.kp_proc.p_starttime
        startedAt = Date(timeIntervalSince1970: TimeInterval(start.tv_sec) + TimeInterval(start.tv_usec) / 1_000_000)
    }

    static func info(_ pid: pid_t) -> kinfo_proc? {
        var query = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        guard sysctl(&query, UInt32(query.count), &info, &size, nil, 0) == 0, size > 0 else {
            return nil
        }
        return info
    }

    public var parents: [RunningProgram] {
        var parents: [RunningProgram] = []
        var next = Self.info(pid)?.kp_eproc.e_ppid ?? 0
        while next > 1, parents.count < 32, let parent = RunningProgram(pid: next) {
            parents.append(parent)
            next = Self.info(next)?.kp_eproc.e_ppid ?? 0
        }
        return parents
    }

    public static func application(containing path: String) -> URL? {
        guard let range = path.range(of: ".app/") else {
            return nil
        }
        return URL(fileURLWithPath: String(path[..<range.lowerBound]) + ".app", isDirectory: true)
    }

    public var hostApplication: URL? {
        parents.last { Self.application(containing: $0.path) != nil }.flatMap { Self.application(containing: $0.path) }
    }

    public static func all(named name: String) -> [RunningProgram] {
        let capacity = Int(proc_listallpids(nil, 0)) + 64
        var pids = [pid_t](repeating: 0, count: capacity)
        let count = proc_listallpids(&pids, Int32(capacity * MemoryLayout<pid_t>.stride))
        return pids.prefix(max(Int(count), 0))
            .compactMap(RunningProgram.init(pid:))
            .filter { ($0.path as NSString).lastPathComponent == name }
    }
}

extension Caller {
    public init(client: ClientInfo, pid: pid_t?) {
        let application = pid.flatMap(RunningProgram.init(pid:))?.hostApplication
        let host = application.map { $0.deletingPathExtension().lastPathComponent }
        let claimed = client.displayName
        let name: String
        if let host {
            name = claimed == host || claimed.hasPrefix("An AI") ? host : "\(claimed) in \(host)"
        } else {
            name = claimed
        }
        self.init(id: "\(client.name)|\(application?.path ?? "")", name: name, application: application)
    }
}
