import Darwin
import FitVaultCore
import Foundation
import MCP

public struct AppRequest: Codable, Sendable {
    public var client: ClientInfo
    public var tool: String?
    public var arguments: [String: Value]?
    public var resource: String?
    public var command: AppCommand?

    public init(client: ClientInfo, tool: String? = nil, arguments: [String: Value]? = nil, resource: String? = nil, command: AppCommand? = nil) {
        self.client = client
        self.tool = tool
        self.arguments = arguments
        self.resource = resource
        self.command = command
    }
}

public enum AppSocketError: Error, LocalizedError, Equatable {
    case pathTooLong
    case notListening
    case failed(Int32)
    case disconnected

    public var errorDescription: String? {
        switch self {
        case .pathTooLong: return "The FitVault data folder's path is too long."
        case .notListening: return "FitVault isn't running."
        case .failed(let code): return String(cString: strerror(code))
        case .disconnected: return "FitVault closed before it answered."
        }
    }
}

final class SocketConnection: @unchecked Sendable {
    static let maximumLine = 64 * 1024 * 1024

    private let descriptor: Int32
    private let lock = NSLock()
    private let writing = NSLock()
    private var isOpen = true
    private var buffer = Data()

    init(_ descriptor: Int32) {
        self.descriptor = descriptor
        var on: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var size: Int32 = 1024 * 1024
        setsockopt(descriptor, SOL_SOCKET, SO_SNDBUF, &size, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(descriptor, SOL_SOCKET, SO_RCVBUF, &size, socklen_t(MemoryLayout<Int32>.size))
    }

    deinit {
        close(descriptor)
    }

    static func withAddress<Result>(_ url: URL, _ body: (UnsafePointer<sockaddr>, socklen_t) -> Result) throws -> Result {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let path = url.path.utf8CString
        guard path.count <= MemoryLayout.size(ofValue: address.sun_path) else {
            throw AppSocketError.pathTooLong
        }
        withUnsafeMutableBytes(of: &address.sun_path) { target in
            path.withUnsafeBytes { target.copyMemory(from: $0) }
        }
        return withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
    }

    static func connect(to url: URL) throws -> SocketConnection {
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else {
            throw AppSocketError.failed(errno)
        }
        let connection = SocketConnection(descriptor)
        guard try withAddress(url, { Darwin.connect(descriptor, $0, $1) }) == 0 else {
            throw [ENOENT, ECONNREFUSED].contains(errno) ? AppSocketError.notListening : AppSocketError.failed(errno)
        }
        return connection
    }

    var peer: pid_t? {
        var pid: pid_t = 0
        var size = socklen_t(MemoryLayout<pid_t>.size)
        return getsockopt(descriptor, SOL_LOCAL, LOCAL_PEERPID, &pid, &size) == 0 ? pid : nil
    }

    var isSameUser: Bool {
        var user: uid_t = 0
        var group: gid_t = 0
        return getpeereid(descriptor, &user, &group) == 0 && user == getuid()
    }

    func readLine() -> Data? {
        while true {
            if let end = buffer.firstIndex(of: 10) {
                let line = Data(buffer[buffer.startIndex..<end])
                buffer = Data(buffer[(end + 1)...])
                return line
            }
            guard buffer.count < Self.maximumLine, readMore() else {
                return nil
            }
        }
    }

    func waitUntilClosed() {
        while readMore() {
            buffer.removeAll()
        }
    }

    private func readMore() -> Bool {
        var chunk = [UInt8](repeating: 0, count: 256 * 1024)
        while true {
            let count = read(descriptor, &chunk, chunk.count)
            if count > 0 {
                buffer.append(contentsOf: chunk[0..<count])
                return true
            }
            guard count < 0, errno == EINTR else {
                return false
            }
        }
    }

    func writeLine(_ line: Data) -> Bool {
        writing.lock()
        defer { writing.unlock() }
        return (line + [10]).withUnsafeBytes { bytes in
            var sent = 0
            while sent < bytes.count {
                let count = write(descriptor, bytes.baseAddress! + sent, bytes.count - sent)
                if count > 0 {
                    sent += count
                } else if errno != EINTR {
                    return false
                }
            }
            return true
        }
    }

    func hangUp() {
        lock.withLock {
            guard isOpen else {
                return
            }
            isOpen = false
            shutdown(descriptor, SHUT_RDWR)
        }
    }
}

public enum AppClient {
    public typealias Launcher = @Sendable () throws -> Void

    public static func send(_ request: AppRequest, to socket: URL, launch: Launcher? = nil, timeout: Duration = .seconds(20)) async throws -> ToolAnswer {
        try await exchange(request, over: connect(to: socket, launch: launch, timeout: timeout)) { connection in
            guard let reply = connection.readLine() else {
                throw AppSocketError.disconnected
            }
            return try JSONDecoder().decode(ToolAnswer.self, from: reply)
        }
    }

    public static func run(_ request: AppRequest, on socket: URL, launch: Launcher? = nil, timeout: Duration = .seconds(20), print: @escaping VaultCommands.Printer) async throws -> Int32 {
        try await exchange(request, over: connect(to: socket, launch: launch, timeout: timeout)) { connection in
            while let line = connection.readLine() {
                let output = try JSONDecoder().decode(CommandOutput.self, from: line)
                if case .finished(let code) = output {
                    return code
                }
                print(output)
            }
            throw AppSocketError.disconnected
        }
    }

    private static func connect(to socket: URL, launch: Launcher?, timeout: Duration) async throws -> SocketConnection {
        do {
            return try SocketConnection.connect(to: socket)
        } catch AppSocketError.notListening {
            guard let launch, (try? launch()) != nil else {
                throw AppSocketError.notListening
            }
        }
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(250))
            do {
                return try SocketConnection.connect(to: socket)
            } catch AppSocketError.notListening {
                continue
            }
        }
        throw AppSocketError.notListening
    }

    private static func exchange<Reply: Sendable>(_ request: AppRequest, over connection: SocketConnection, _ read: @escaping @Sendable (SocketConnection) throws -> Reply) async throws -> Reply {
        let line = try JSONEncoder().encode(request)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                Thread.detachNewThread {
                    continuation.resume(with: Result {
                        guard connection.writeLine(line) else {
                            throw AppSocketError.disconnected
                        }
                        return try read(connection)
                    })
                }
            }
        } onCancel: {
            connection.hangUp()
        }
    }
}

public final class AppListener: @unchecked Sendable {
    public typealias Handler = @Sendable (AppRequest, pid_t?) async -> ToolAnswer
    public typealias CommandHandler = @Sendable (AppCommand, AppRequest, pid_t?, @escaping VaultCommands.Printer) async -> Int32

    private let source: any DispatchSourceRead

    public init(at url: URL, commands: CommandHandler? = nil, handler: @escaping Handler) throws {
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else {
            throw AppSocketError.failed(errno)
        }
        unlink(url.path)
        do {
            guard try SocketConnection.withAddress(url, { bind(descriptor, $0, $1) }) == 0,
                  chmod(url.path, 0o600) == 0,
                  listen(descriptor, 32) == 0,
                  fcntl(descriptor, F_SETFL, O_NONBLOCK) == 0
            else {
                throw AppSocketError.failed(errno)
            }
        } catch {
            close(descriptor)
            throw error
        }
        source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: DispatchQueue(label: "ch.eliebaier.fitvault.ai-requests"))
        source.setEventHandler {
            while true {
                let peer = accept(descriptor, nil, nil)
                guard peer >= 0 else {
                    return
                }
                _ = fcntl(peer, F_SETFL, 0)
                let connection = SocketConnection(peer)
                Thread.detachNewThread {
                    Self.serve(connection, commands, handler)
                }
            }
        }
        source.setCancelHandler {
            close(descriptor)
        }
        source.resume()
    }

    public func stop() {
        source.cancel()
    }

    private static func serve(_ connection: SocketConnection, _ commands: CommandHandler?, _ handler: @escaping Handler) {
        guard connection.isSameUser, let line = connection.readLine() else {
            return
        }
        guard let request = try? JSONDecoder().decode(AppRequest.self, from: line) else {
            reply(ToolAnswer.failure("FitVault didn't understand the request. Restart the AI app and try again."), on: connection)
            return
        }
        let peer = connection.peer
        let work = Task {
            if let command = request.command, let commands {
                let code = await commands(command, request, peer) { reply($0, on: connection) }
                reply(CommandOutput.finished(code), on: connection)
            } else {
                let answer = await handler(request, peer)
                if !Task.isCancelled {
                    reply(answer, on: connection)
                }
            }
            connection.hangUp()
        }
        connection.waitUntilClosed()
        work.cancel()
    }

    private static func reply(_ value: some Encodable, on connection: SocketConnection) {
        if let line = try? JSONEncoder().encode(value) {
            _ = connection.writeLine(line)
        }
    }
}
