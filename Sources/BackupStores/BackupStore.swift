import Foundation

public struct StoredItem: Sendable, Hashable {
    public let name: String
    public let bytes: Int64
    public let modified: Date?
    public let isFolder: Bool

    public init(name: String, bytes: Int64 = 0, modified: Date? = nil, isFolder: Bool = false) {
        self.name = name
        self.bytes = bytes
        self.modified = modified
        self.isFolder = isFolder
    }
}

public typealias TransferProgress = @Sendable (Int64) -> Void

public protocol BackupStore: Sendable {
    func list(_ folder: String) async throws -> [StoredItem]
    func upload(_ file: URL, to path: String, progress: @escaping TransferProgress) async throws
    func download(_ path: String, to file: URL, progress: @escaping TransferProgress) async throws
    func delete(_ path: String) async throws
    func close() async
}

extension BackupStore {
    public func close() async {}

    public func upload(_ file: URL, to path: String) async throws {
        try await upload(file, to: path, progress: { _ in })
    }

    public func download(_ path: String, to file: URL) async throws {
        try await download(path, to: file, progress: { _ in })
    }

    public func read(_ path: String) async throws -> Data? {
        let file = try TemporaryFile()
        defer { file.remove() }
        do {
            try await download(path, to: file.url)
        } catch BackupStoreError.notFound {
            return nil
        }
        return try Data(contentsOf: file.url)
    }

    public func write(_ data: Data, to path: String) async throws {
        let file = try TemporaryFile()
        defer { file.remove() }
        try data.write(to: file.url)
        try await upload(file.url, to: path)
    }
}

public enum BackupStoreError: Error, LocalizedError, Sendable, Hashable {
    case unreachable(String)
    case signIn(String)
    case serverChanged(String)
    case refused(String)
    case full(String)
    case notFound(String)
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .unreachable(let message), .signIn(let message), .serverChanged(let message), .refused(let message), .full(let message), .failed(let message):
            return message
        case .notFound(let path):
            return "\(path) was not found."
        }
    }
}

public protocol SecretStore: Sendable {
    func read(_ account: String) throws -> String?
    func write(_ value: String, account: String, label: String) throws
    func delete(_ account: String) throws
    func accounts(_ prefix: String) throws -> [String]
}

public final class MemorySecretStore: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: String]

    public init(_ values: [String: String] = [:]) {
        self.values = values
    }

    public var accounts: [String] {
        lock.withLock { values.keys.sorted() }
    }

    public func accounts(_ prefix: String) -> [String] {
        accounts.filter { $0.hasPrefix(prefix) }
    }

    public func read(_ account: String) throws -> String? {
        lock.withLock { values[account] }
    }

    public func write(_ value: String, account: String, label: String) throws {
        lock.withLock { values[account] = value }
    }

    public func delete(_ account: String) throws {
        lock.withLock { values[account] = nil }
    }
}

struct TemporaryFile {
    let url: URL

    init() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("fitvault-transfer-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        url = folder.appendingPathComponent("file")
    }

    func remove() {
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }
}

public enum StorePath {
    public static func components(_ path: String) -> [String] {
        path.split(separator: "/").map(String.init).filter { $0 != "." }
    }

    public static func join(_ parts: String...) -> String {
        parts.flatMap(components).joined(separator: "/")
    }

    public static func parent(_ path: String) -> String {
        components(path).dropLast().joined(separator: "/")
    }

    public static func name(_ path: String) -> String {
        components(path).last ?? ""
    }

    static func partial(_ path: String) -> String {
        join(parent(path), "." + name(path) + partialSuffix)
    }

    public static let partialSuffix = ".partial"

    static func checked(_ path: String) throws -> [String] {
        let parts = components(path)
        guard !parts.contains(".."), !parts.contains(where: { $0.unicodeScalars.contains { $0.value < 32 } }) else {
            throw BackupStoreError.failed("\"\(path)\" isn't a valid path.")
        }
        return parts
    }
}

enum Blocking {
    static let queue = DispatchQueue(label: "ch.eliebaier.fitvault.backup-files", qos: .utility, attributes: .concurrent)

    static func run<Value: Sendable>(timeout: TimeInterval? = nil, _ message: @autoclosure @Sendable () -> String = "", _ body: @escaping @Sendable () throws -> Value) async throws -> Value {
        let once = Once<Value>()
        let timeoutMessage = message()
        return try await withCheckedThrowingContinuation { continuation in
            once.set(continuation)
            queue.async {
                once.finish(Result { try body() })
            }
            if let timeout {
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout) {
                    once.finish(.failure(BackupStoreError.unreachable(timeoutMessage)))
                }
            }
        }
    }
}

final class Once<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value, any Error>?

    func set(_ continuation: CheckedContinuation<Value, any Error>) {
        lock.withLock { self.continuation = continuation }
    }

    func finish(_ result: Result<Value, any Error>) {
        let pending = lock.withLock {
            defer { continuation = nil }
            return continuation
        }
        pending?.resume(with: result)
    }
}
