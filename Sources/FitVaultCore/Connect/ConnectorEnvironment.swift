import Foundation

public struct CommandResult: Sendable, Equatable {
    public let status: Int32
    public let output: String

    public init(status: Int32, output: String) {
        self.status = status
        self.output = output
    }
}

public protocol CommandRunner: Sendable {
    func run(_ executable: URL, _ arguments: [String], environment: [String: String], directory: URL) async throws -> CommandResult
}

public struct ProcessRunner: CommandRunner {
    public let timeout: TimeInterval

    public init(timeout: TimeInterval = 60) {
        self.timeout = timeout
    }

    final class Box: @unchecked Sendable {
        let process: Process
        let pipe: Pipe

        init(process: Process, pipe: Pipe) {
            self.process = process
            self.pipe = pipe
        }
    }

    public func run(_ executable: URL, _ arguments: [String], environment: [String: String], directory: URL) async throws -> CommandResult {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.environment = environment
        process.currentDirectoryURL = directory
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        let box = Box(process: process, pipe: pipe)
        let timeout = timeout
        return try await withCheckedThrowingContinuation { continuation in
            do {
                try box.process.run()
            } catch {
                continuation.resume(throwing: error)
                return
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                if box.process.isRunning {
                    box.process.terminate()
                }
            }
            DispatchQueue.global().async {
                let data = box.pipe.fileHandleForReading.readDataToEndOfFile()
                box.process.waitUntilExit()
                continuation.resume(returning: CommandResult(status: box.process.terminationStatus, output: String(decoding: data, as: UTF8.self)))
            }
        }
    }
}

public struct ConnectorEnvironment: Sendable {
    public var home: URL
    public var variables: [String: String]
    public var searchDirectories: [String]
    public var applicationURLs: @Sendable (AIApp) -> [URL]
    public var loginShellPath: @Sendable () async -> [String]
    public var runner: any CommandRunner
    public var clock: @Sendable () -> Date

    public init(
        home: URL,
        variables: [String: String],
        searchDirectories: [String] = [],
        applicationURLs: @escaping @Sendable (AIApp) -> [URL],
        loginShellPath: @escaping @Sendable () async -> [String],
        runner: any CommandRunner,
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.home = home
        self.variables = variables
        self.searchDirectories = searchDirectories
        self.applicationURLs = applicationURLs
        self.loginShellPath = loginShellPath
        self.runner = runner
        self.clock = clock
    }

    public static func live(bundleLookup: (@Sendable (String) -> [URL])? = nil) -> ConnectorEnvironment {
        let variables = ProcessInfo.processInfo.environment
        let home = URL(fileURLWithPath: variables["HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? NSHomeDirectory(), isDirectory: true)
        let runner = ProcessRunner()
        let shell = LoginShell(shell: variables["SHELL"] ?? "/bin/zsh", home: home)
        return ConnectorEnvironment(
            home: home,
            variables: variables,
            searchDirectories: [
                home.appendingPathComponent(".local/bin").path,
                home.appendingPathComponent(".claude/local").path,
                "/opt/homebrew/bin",
                "/usr/local/bin",
                home.appendingPathComponent(".npm-global/bin").path,
                home.appendingPathComponent(".bun/bin").path,
                home.appendingPathComponent(".volta/bin").path,
            ],
            applicationURLs: { app in
                var found: [URL] = []
                if let bundleLookup {
                    for identifier in app.bundleIdentifiers {
                        found += bundleLookup(identifier)
                    }
                }
                found += ApplicationFolders.find(app.applicationNames, home: home)
                return found.uniqued()
            },
            loginShellPath: { await shell.path() },
            runner: runner
        )
    }

    public func file(_ path: String) -> URL {
        if path.hasPrefix("/") {
            return URL(fileURLWithPath: path)
        }
        return home.appendingPathComponent(path)
    }

    func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    func locate(_ command: String, bundled: [URL] = []) async -> URL? {
        let manager = FileManager.default
        for url in bundled where manager.isExecutableFile(atPath: url.path) {
            return url
        }
        let directories = (variables["PATH"] ?? "").split(separator: ":").map(String.init) + searchDirectories
        if let found = Self.first(command, in: directories) {
            return found
        }
        return Self.first(command, in: await loginShellPath())
    }

    static func first(_ command: String, in directories: [String]) -> URL? {
        let manager = FileManager.default
        for directory in directories where !directory.isEmpty {
            let url = URL(fileURLWithPath: directory, isDirectory: true).appendingPathComponent(command)
            if manager.isExecutableFile(atPath: url.path) {
                return url
            }
        }
        return nil
    }

    func processEnvironment(for executable: URL) async -> [String: String] {
        var environment = variables
        let path = [executable.deletingLastPathComponent().path]
            + (variables["PATH"] ?? "").split(separator: ":").map(String.init)
            + (await loginShellPath())
            + searchDirectories
            + ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        environment["PATH"] = path.filter { !$0.isEmpty }.uniqued().joined(separator: ":")
        return environment
    }
}

enum ApplicationFolders {
    static func find(_ names: [String], home: URL) -> [URL] {
        let folders = [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            home.appendingPathComponent("Applications", isDirectory: true),
        ]
        var found: [URL] = []
        for name in names {
            for folder in folders {
                let url = folder.appendingPathComponent("\(name).app", isDirectory: true)
                if FileManager.default.fileExists(atPath: url.path) {
                    found.append(url)
                }
            }
        }
        return found
    }
}

actor LoginShell {
    let shell: String
    let home: URL
    var cached: [String]?

    init(shell: String, home: URL) {
        self.shell = shell
        self.home = home
    }

    func path() async -> [String] {
        if let cached {
            return cached
        }
        var directories: [String] = []
        let marker = "FITVAULT_PATH="
        if let result = try? await ProcessRunner(timeout: 5).run(
            URL(fileURLWithPath: shell),
            ["-l", "-c", "printf '\(marker)%s' \"$PATH\""],
            environment: ["HOME": home.path, "USER": NSUserName(), "SHELL": shell, "TERM": "dumb"],
            directory: home
        ), result.status == 0, let range = result.output.range(of: marker) {
            directories = result.output[range.upperBound...]
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .split(separator: ":")
                .map(String.init)
        }
        cached = directories
        return directories
    }
}

extension Array where Element: Hashable {
    func uniqued() -> [Element] {
        var seen = Set<Element>()
        return filter { seen.insert($0).inserted }
    }
}
