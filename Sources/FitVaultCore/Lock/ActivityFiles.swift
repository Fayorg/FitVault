import Foundation

public struct ActivityFiles: Sendable {
    public let folder: URL
    let lock: VaultLock?

    public init(folder: URL) {
        self.init(folder: folder, lock: nil)
    }

    init(folder: URL, lock: VaultLock?) {
        self.folder = folder
        self.lock = lock
    }

    static func name(_ id: Int) -> String {
        "activity-\(id)"
    }

    func url(_ id: Int) -> URL {
        folder.appendingPathComponent("\(id).zip")
    }

    var ids: [Int] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return urls.compactMap { $0.pathExtension == "zip" ? Int($0.deletingPathExtension().lastPathComponent) : nil }.sorted()
    }

    func read(_ id: Int) throws -> Data {
        let data = try Data(contentsOf: url(id))
        guard Sealed.isSealed(data) else {
            return data
        }
        guard let key = try lock?.key() else {
            throw VaultLockError.locked
        }
        return try Sealed.open(data, name: Self.name(id), key: key)
    }

    func write(_ data: Data, id: Int) throws {
        guard let key = try lock?.key() else {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            return try data.write(to: url(id), options: .atomic)
        }
        try Sealed.write(data, to: url(id), name: Self.name(id), key: key)
    }

    func size(_ id: Int) -> Int64? {
        let url = url(id)
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return nil
        }
        defer { try? handle.close() }
        let start = (try? handle.read(upToCount: Sealed.magic.count)) ?? Data()
        return BackupArchive.size(url) - (Sealed.isSealed(start) ? Sealed.overhead : 0)
    }
}
