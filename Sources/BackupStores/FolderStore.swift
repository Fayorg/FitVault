import CryptoKit
import Foundation

public struct FolderStore: BackupStore {
    public let root: URL
    let share: URL?
    let timeout: TimeInterval?
    let onClose: (@Sendable () async -> Void)?

    public init(root: URL, share: URL? = nil, timeout: TimeInterval? = nil, onClose: (@Sendable () async -> Void)? = nil) {
        self.root = root
        self.share = share
        self.timeout = timeout
        self.onClose = onClose
    }

    func url(_ path: String) throws -> URL {
        try StorePath.checked(path).reduce(root) { $0.appendingPathComponent($1) }
    }

    func run<Value: Sendable>(_ body: @escaping @Sendable () throws -> Value) async throws -> Value {
        try await Blocking.run(timeout: timeout, "\(root.lastPathComponent) stopped responding.") {
            do {
                return try body()
            } catch let error as BackupStoreError {
                throw error
            } catch {
                throw Self.translated(error)
            }
        }
    }

    func requireRoot() throws {
        if let share, !SMBShare.isMounted(share) {
            throw BackupStoreError.unreachable("The connection to the backup folder was lost.")
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw BackupStoreError.unreachable("\(root.path) isn't available. Is the disk connected?")
        }
    }

    public func list(_ folder: String) async throws -> [StoredItem] {
        let target = try url(folder)
        return try await run {
            try requireRoot()
            guard FileManager.default.fileExists(atPath: target.path) else {
                return []
            }
            let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey, .isDirectoryKey]
            return try FileManager.default.contentsOfDirectory(at: target, includingPropertiesForKeys: Array(keys)).map { url in
                let values = try? url.resourceValues(forKeys: keys)
                return StoredItem(
                    name: url.lastPathComponent,
                    bytes: Int64(values?.fileSize ?? 0),
                    modified: values?.contentModificationDate,
                    isFolder: values?.isDirectory ?? false
                )
            }
        }
    }

    public func upload(_ file: URL, to path: String, progress: @escaping TransferProgress) async throws {
        let target = try url(path)
        let partial = try url(StorePath.partial(path))
        try await run {
            try requireRoot()
            let manager = FileManager.default
            try manager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? manager.removeItem(at: partial)
            do {
                try Self.copy(file, to: partial, progress: progress)
                guard try FileDigest.sha256(partial, uncached: true) == FileDigest.sha256(file) else {
                    throw BackupStoreError.failed("The copy of \(target.lastPathComponent) doesn't match the original.")
                }
                try? manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: partial.path)
                if rename(partial.path, target.path) != 0 {
                    try? manager.removeItem(at: target)
                    try manager.moveItem(at: partial, to: target)
                }
            } catch {
                try? manager.removeItem(at: partial)
                throw error
            }
        }
    }

    public func download(_ path: String, to file: URL, progress: @escaping TransferProgress) async throws {
        let source = try url(path)
        try await run {
            try requireRoot()
            guard FileManager.default.fileExists(atPath: source.path) else {
                throw BackupStoreError.notFound(path)
            }
            try? FileManager.default.removeItem(at: file)
            try Self.copy(source, to: file, progress: progress)
        }
    }

    public func delete(_ path: String) async throws {
        let target = try url(path)
        guard target.standardizedFileURL.path != root.standardizedFileURL.path else {
            throw BackupStoreError.failed("The backup folder itself can't be deleted.")
        }
        try await run {
            try requireRoot()
            guard FileManager.default.fileExists(atPath: target.path) else {
                return
            }
            try FileManager.default.removeItem(at: target)
        }
    }

    public func close() async {
        await onClose?()
    }

    static let chunk = 1 << 20

    static func copy(_ source: URL, to target: URL, progress: TransferProgress) throws {
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        guard FileManager.default.createFile(atPath: target.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteNoPermission, userInfo: [NSFilePathErrorKey: target.path])
        }
        let output = try FileHandle(forWritingTo: target)
        defer { try? output.close() }
        _ = fcntl(output.fileDescriptor, F_NOCACHE, 1)
        var total: Int64 = 0
        while let data = try input.read(upToCount: chunk), !data.isEmpty {
            try output.write(contentsOf: data)
            total += Int64(data.count)
            progress(total)
        }
        try output.synchronize()
    }

    static func translated(_ error: any Error) -> BackupStoreError {
        let error = error as NSError
        let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError
        let code = error.domain == NSPOSIXErrorDomain ? error.code : (underlying?.domain == NSPOSIXErrorDomain ? underlying?.code : nil)
        switch code.map(Int32.init) {
        case ENOSPC, EDQUOT:
            return .full("There's no space left for the backup.")
        case EACCES, EPERM, EROFS:
            return .refused("FitVault isn't allowed to write there. Check the folder's permissions.")
        case ETIMEDOUT, EHOSTDOWN, EHOSTUNREACH, ENETDOWN, ENETUNREACH, ENOTCONN, ESTALE, ENXIO, EIO:
            return .unreachable("The connection to the backup folder was lost.")
        default:
            break
        }
        if error.domain == NSCocoaErrorDomain {
            switch CocoaError.Code(rawValue: error.code) {
            case .fileWriteOutOfSpace:
                return .full("There's no space left for the backup.")
            case .fileWriteNoPermission, .fileReadNoPermission, .fileWriteVolumeReadOnly:
                return .refused("FitVault isn't allowed to use that folder. Check its permissions.")
            default:
                break
            }
        }
        return .failed(error.localizedDescription)
    }
}

public enum FileDigest {
    public static func sha256(_ file: URL, uncached: Bool = false) throws -> SHA256.Digest {
        try digest(file, SHA256(), uncached: uncached)
    }

    public static func hex(_ file: URL) throws -> String {
        hex(try sha256(file))
    }

    public static func hex(_ digest: some Sequence<UInt8>) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }

    static func digest<Hash: HashFunction>(_ file: URL, _ hash: Hash, uncached: Bool = false) throws -> Hash.Digest {
        var hash = hash
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        if uncached {
            _ = fcntl(handle.fileDescriptor, F_NOCACHE, 1)
        }
        while let data = try handle.read(upToCount: 1 << 20), !data.isEmpty {
            hash.update(data: data)
        }
        return hash.finalize()
    }
}
