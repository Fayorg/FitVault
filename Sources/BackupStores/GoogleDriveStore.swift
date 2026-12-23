import CryptoKit
import Foundation

public actor GoogleDriveStore: BackupStore {
    struct Entry {
        let id: String
        let item: StoredItem
        let md5: String?
    }

    static let files = "https://www.googleapis.com/drive/v3/files"
    static let uploads = "https://www.googleapis.com/upload/drive/v3/files"
    static let folderType = "application/vnd.google-apps.folder"
    static let fields = "id,name,size,mimeType,modifiedTime,md5Checksum"

    private let session: OAuthSession
    private var folders: [String: String] = ["": "root"]

    public init(session: OAuthSession) {
        self.session = session
    }

    static func quoted(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'") + "'"
    }

    private func search(_ query: String) async throws -> [Entry] {
        var token: String?
        var entries: [Entry] = []
        repeat {
            var items = [("q", query), ("fields", "nextPageToken,files(\(Self.fields))"), ("pageSize", "1000"), ("spaces", "drive"), ("orderBy", "createdTime")]
            if let token {
                items.append(("pageToken", token))
            }
            let reply = try await session.send(session.request("GET", Self.files + "?" + URLText.query(items)))
            try session.check(reply, path: "")
            let json = try reply.json()
            for file in json["files"] as? [[String: Any]] ?? [] {
                guard let entry = Self.entry(file) else {
                    continue
                }
                entries.append(entry)
            }
            token = json["nextPageToken"] as? String
        } while token != nil
        return entries
    }

    private static func entry(_ file: [String: Any]) -> Entry? {
        guard let id = file["id"] as? String, let name = file["name"] as? String else {
            return nil
        }
        let item = StoredItem(
            name: name,
            bytes: Int64(file["size"] as? String ?? "") ?? 0,
            modified: HTTPDate.iso(file["modifiedTime"] as? String),
            isFolder: file["mimeType"] as? String == folderType
        )
        return Entry(id: id, item: item, md5: file["md5Checksum"] as? String)
    }

    private func folderID(_ path: String, create: Bool) async throws -> String? {
        var parent = "root"
        var walked = ""
        for part in try StorePath.checked(path) {
            walked = StorePath.join(walked, part)
            if let known = folders[walked] {
                parent = known
                continue
            }
            let query = "name = \(Self.quoted(part)) and \(Self.quoted(parent)) in parents and mimeType = \(Self.quoted(Self.folderType)) and trashed = false"
            if let found = try await search(query).first {
                parent = found.id
            } else if create {
                let body: [String: Any] = ["name": part, "mimeType": Self.folderType, "parents": [parent]]
                let request = try session.request("POST", Self.files + "?fields=id", headers: ["Content-Type": "application/json; charset=UTF-8"])
                let reply = try await session.send(request, body: .data(JSONSerialization.data(withJSONObject: body)))
                try session.check(reply, path: walked)
                guard let id = try reply.json()["id"] as? String else {
                    throw BackupStoreError.failed("Google Drive didn't create the folder \(part).")
                }
                parent = id
            } else {
                return nil
            }
            folders[walked] = parent
        }
        return parent
    }

    private func find(_ path: String) async throws -> [Entry] {
        guard let folder = try await folderID(StorePath.parent(path), create: false) else {
            return []
        }
        return try await search("name = \(Self.quoted(StorePath.name(path))) and \(Self.quoted(folder)) in parents and mimeType != \(Self.quoted(Self.folderType)) and trashed = false")
    }

    public func list(_ folder: String) async throws -> [StoredItem] {
        guard let id = try await folderID(folder, create: false) else {
            return []
        }
        return try await search("\(Self.quoted(id)) in parents and trashed = false").map(\.item)
    }

    public func upload(_ file: URL, to path: String, progress: @escaping TransferProgress) async throws {
        let bytes = try FileSlice.size(file)
        let md5 = try await Blocking.run { FileDigest.hex(try FileDigest.digest(file, Insecure.MD5())) }
        let existing = try await find(path).first
        var body: [String: Any] = [:]
        var address = Self.uploads
        if let existing {
            address += "/\(URLText.encode(existing.id))"
        } else {
            guard let folder = try await folderID(StorePath.parent(path), create: true) else {
                throw BackupStoreError.notFound(path)
            }
            body = ["name": StorePath.name(path), "parents": [folder]]
        }
        address += "?uploadType=resumable&fields=" + URLText.encode(Self.fields)
        let start = try session.request(existing == nil ? "POST" : "PATCH", address, headers: [
            "Content-Type": "application/json; charset=UTF-8",
            "X-Upload-Content-Type": "application/octet-stream",
            "X-Upload-Content-Length": "\(bytes)",
        ])
        let started = try await session.send(start, body: .data(JSONSerialization.data(withJSONObject: body)))
        try session.check(started, path: path)
        guard let location = started.headers["location"] else {
            throw BackupStoreError.failed("Google Drive didn't accept the upload.")
        }
        let put = try session.request("PUT", location, headers: ["Content-Type": "application/octet-stream"])
        let reply = try await session.send(put, body: .file(file), progress: progress)
        try session.check(reply, path: path)
        guard let stored = Self.entry(try reply.json()), stored.item.bytes == bytes, stored.md5 == nil || stored.md5 == md5 else {
            throw BackupStoreError.failed("Google Drive's copy of \(StorePath.name(path)) doesn't match the original.")
        }
    }

    public func download(_ path: String, to file: URL, progress: @escaping TransferProgress) async throws {
        guard let entry = try await find(path).last else {
            throw BackupStoreError.notFound(path)
        }
        let request = try session.request("GET", Self.files + "/\(URLText.encode(entry.id))?alt=media")
        try session.check(try await session.download(request, to: file, progress: progress), path: path)
    }

    public func delete(_ path: String) async throws {
        for entry in try await find(path) {
            let reply = try await session.send(session.request("DELETE", Self.files + "/\(URLText.encode(entry.id))"))
            do {
                try session.check(reply, path: path)
            } catch BackupStoreError.notFound {
                continue
            }
        }
    }
}
