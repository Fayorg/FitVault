import Foundation

struct CommandResult: Sendable {
    let status: Int32
    let output: String
    let errors: String
}

struct CommandRunner: Sendable {
    static func run(_ tool: String, _ arguments: [String], input: String = "", environment: [String: String] = [:], timeout: TimeInterval? = nil) async throws -> CommandResult {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("fitvault-command-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = ["in", "out", "err"].map { folder.appendingPathComponent($0) }
        try Data(input.utf8).write(to: files[0])
        for file in files.dropFirst() {
            FileManager.default.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 }
        process.standardInput = try FileHandle(forReadingFrom: files[0])
        process.standardOutput = try FileHandle(forWritingTo: files[1])
        process.standardError = try FileHandle(forWritingTo: files[2])
        let running = RunningCommand(process)
        let status = try await withTaskCancellationHandler {
            try await running.run(timeout: timeout)
        } onCancel: {
            running.stop()
        }
        try Task.checkCancellation()
        return CommandResult(
            status: status,
            output: String(decoding: try Data(contentsOf: files[1]), as: UTF8.self),
            errors: String(decoding: try Data(contentsOf: files[2]), as: UTF8.self)
        )
    }
}

private final class RunningCommand: @unchecked Sendable {
    private let process: Process
    private let lock = NSLock()
    private var stopped = false

    init(_ process: Process) {
        self.process = process
    }

    func run(timeout: TimeInterval?) async throws -> Int32 {
        try await withCheckedThrowingContinuation { continuation in
            process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
            lock.withLock {
                do {
                    try process.run()
                    if stopped {
                        process.terminate()
                    }
                } catch {
                    process.terminationHandler = nil
                    continuation.resume(throwing: error)
                }
            }
            if let timeout {
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout) { [weak self] in
                    self?.stop()
                }
            }
        }
    }

    func stop() {
        lock.withLock {
            stopped = true
            if process.isRunning {
                process.terminate()
            }
        }
    }
}
