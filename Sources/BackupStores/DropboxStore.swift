import CryptoKit
import Foundation

public struct DropboxStore: BackupStore {
    static let api = "https://api.dropboxapi.com/2/files/"
    static let content = "https://content.dropboxapi.com/2/files/"
    static let chunk = 64 << 20

    let session: OAuthSession
    let chunk: Int

    public init(session: OAuthSession) {
        self.init(session: session, chunk: Self.chunk)
    }

    init(session: OAuthSession, chunk: Int) {
        self.session = session
        self.chunk = chunk
    }

    func remote(_ path: String) throws -> String {
        let parts = try StorePath.checked(path)
        return parts.isEmpty ? "" : "/" + parts.joined(separator: "/")
    }

    static func argument(_ value: [String: Any]) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes])
        return String(decoding: data, as: UTF8.self).unicodeScalars.map { scalar -> String in
            guard scalar.value > 126 else {
                return String(scalar)
            }
            return String(scalar).utf16.map { String(format: "\\u%04x", $0) }.joined()
        }.joined()
    }

    func call(_ name: String, _ value: [String: Any], path: String) async throws -> [String: Any] {
        let body = try JSONSerialization.data(withJSONObject: value)
        let reply = try await session.send(session.request("POST", Self.api + name, headers: ["Content-Type": "application/json"]), body: .data(body))
        try check(reply, path: path)
        return try reply.json()
    }

    func check(_ reply: HTTPReply, path: String) throws {
        guard reply.status == 409 else {
            return try session.check(reply, path: path)
        }
        let text = reply.text
        if text.contains("not_found") {
            throw BackupStoreError.notFound(path)
        }
        if text.contains("insufficient_space") {
            throw BackupStoreError.full("Your Dropbox is full.")
        }
        if text.contains("no_write_permission") {
            throw BackupStoreError.refused("Dropbox doesn't let FitVault write there. Sign in again.")
        }
        throw BackupStoreError.failed("Dropbox refused the request for \(StorePath.name(path)).")
    }

    public func list(_ folder: String) async throws -> [StoredItem] {
        var items: [StoredItem] = []
        do {
            var json = try await call("list_folder", ["path": remote(folder), "limit": 1000], path: folder)
            while true {
                for entry in json["entries"] as? [[String: Any]] ?? [] {
                    guard let name = entry["name"] as? String else {
                        continue
                    }
                    items.append(StoredItem(name: name, bytes: (entry["size"] as? NSNumber)?.int64Value ?? 0, modified: HTTPDate.iso(entry["server_modified"] as? String), isFolder: entry[".tag"] as? String == "folder"))
                }
                guard json["has_more"] as? Bool == true, let cursor = json["cursor"] as? String else {
                    return items
                }
                json = try await call("list_folder/continue", ["cursor": cursor], path: folder)
            }
        } catch BackupStoreError.notFound {
            return []
        }
    }

    static func contentHash(_ file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var whole = SHA256()
        while let block = try handle.read(upToCount: 4 << 20), !block.isEmpty {
            whole.update(data: Data(SHA256.hash(data: block)))
        }
        return FileDigest.hex(whole.finalize())
    }

    func content(_ name: String, _ value: [String: Any], body: HTTPBody, path: String, progress: @escaping TransferProgress) async throws -> HTTPReply {
        let request = try session.request("POST", Self.content + name, headers: ["Content-Type": "application/octet-stream", "Dropbox-API-Arg": Self.argument(value)])
        let reply = try await session.send(request, body: body, progress: progress)
        try check(reply, path: path)
        return reply
    }

    public func upload(_ file: URL, to path: String, progress: @escaping TransferProgress) async throws {
        let bytes = try FileSlice.size(file)
        let hash = try await Blocking.run { try Self.contentHash(file) }
        let commit: [String: Any] = ["path": try remote(path), "mode": "overwrite", "mute": true]
        let reply: HTTPReply
        if bytes <= Int64(chunk) {
            reply = try await content("upload", commit, body: .file(file), path: path, progress: progress)
        } else {
            let first = try FileSlice.read(file, offset: 0, count: chunk)
            let started = try await content("upload_session/start", ["close": false], body: .data(first), path: path, progress: progress)
            guard let id = try started.json()["session_id"] as? String else {
                throw BackupStoreError.failed("Dropbox didn't accept the upload.")
            }
            var offset = Int64(first.count)
            while bytes - offset > Int64(chunk) {
                let data = try FileSlice.read(file, offset: offset, count: chunk)
                let sent = offset
                _ = try await content("upload_session/append_v2", ["cursor": ["session_id": id, "offset": offset], "close": false], body: .data(data), path: path, progress: { progress(sent + $0) })
                offset += Int64(data.count)
            }
            let last = try FileSlice.read(file, offset: offset, count: chunk)
            let sent = offset
            reply = try await content("upload_session/finish", ["cursor": ["session_id": id, "offset": offset], "commit": commit], body: .data(last), path: path, progress: { progress(sent + $0) })
        }
        guard try reply.json()["content_hash"] as? String == hash else {
            throw BackupStoreError.failed("Dropbox's copy of \(StorePath.name(path)) doesn't match the original.")
        }
    }

    public func download(_ path: String, to file: URL, progress: @escaping TransferProgress) async throws {
        let request = try session.request("POST", Self.content + "download", headers: ["Dropbox-API-Arg": Self.argument(["path": remote(path)])])
        try check(try await session.download(request, to: file, progress: progress), path: path)
    }

    public func delete(_ path: String) async throws {
        guard try !StorePath.checked(path).isEmpty else {
            throw BackupStoreError.failed("The backup folder itself can't be deleted.")
        }
        do {
            _ = try await call("delete_v2", ["path": remote(path)], path: path)
        } catch BackupStoreError.notFound {
            return
        }
    }
}
