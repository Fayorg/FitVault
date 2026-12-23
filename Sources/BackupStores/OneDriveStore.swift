import Foundation

public struct OneDriveStore: BackupStore {
    static let base = "https://graph.microsoft.com/v1.0/me/drive/special/approot"
    static let chunk = 32 * 320 * 1024

    let session: OAuthSession
    let transfer: any HTTPTransfer
    let chunk: Int

    public init(session: OAuthSession, transfer: any HTTPTransfer = URLSessionTransfer()) {
        self.init(session: session, transfer: transfer, chunk: Self.chunk)
    }

    init(session: OAuthSession, transfer: any HTTPTransfer, chunk: Int) {
        self.session = session
        self.transfer = transfer
        self.chunk = chunk
    }

    func address(_ path: String, _ action: String = "") throws -> String {
        let parts = try StorePath.checked(path)
        guard !parts.isEmpty else {
            return Self.base + (action.isEmpty ? "" : "/" + action)
        }
        return Self.base + ":/" + URLText.encodePath(parts) + (action.isEmpty ? "" : ":/" + action)
    }

    public func list(_ folder: String) async throws -> [StoredItem] {
        var next: String? = try address(folder, "children") + "?" + URLText.query([("$select", "name,size,folder,lastModifiedDateTime"), ("$top", "200")])
        var items: [StoredItem] = []
        while let address = next {
            let reply = try await session.send(session.request("GET", address))
            do {
                try session.check(reply, path: folder)
            } catch BackupStoreError.notFound {
                return []
            }
            let json = try reply.json()
            for value in json["value"] as? [[String: Any]] ?? [] {
                guard let name = value["name"] as? String else {
                    continue
                }
                items.append(StoredItem(name: name, bytes: (value["size"] as? NSNumber)?.int64Value ?? 0, modified: HTTPDate.iso(value["lastModifiedDateTime"] as? String), isFolder: value["folder"] != nil))
            }
            next = json["@odata.nextLink"] as? String
        }
        return items
    }

    public func upload(_ file: URL, to path: String, progress: @escaping TransferProgress) async throws {
        let bytes = try FileSlice.size(file)
        let body = try JSONSerialization.data(withJSONObject: ["item": ["@microsoft.graph.conflictBehavior": "replace"]])
        let start = try await session.send(session.request("POST", address(path, "createUploadSession"), headers: ["Content-Type": "application/json"]), body: .data(body))
        try session.check(start, path: path)
        guard let upload = try start.json()["uploadUrl"] as? String, let url = URL(string: upload) else {
            throw BackupStoreError.failed("OneDrive didn't accept the upload.")
        }
        var offset: Int64 = 0
        var stored: Int64?
        while offset < bytes {
            let data = try FileSlice.read(file, offset: offset, count: chunk)
            var request = URLRequest(url: url)
            request.httpMethod = "PUT"
            request.setValue("bytes \(offset)-\(offset + Int64(data.count) - 1)/\(bytes)", forHTTPHeaderField: "Content-Range")
            let sent = offset
            let reply = try await transfer.retrying(request, body: .data(data), progress: { progress(sent + $0) })
            try session.check(reply, path: path)
            offset += Int64(data.count)
            if offset >= bytes {
                stored = (try reply.json()["size"] as? NSNumber)?.int64Value
            }
        }
        guard stored == bytes else {
            throw BackupStoreError.failed("OneDrive's copy of \(StorePath.name(path)) doesn't match the original.")
        }
    }

    public func download(_ path: String, to file: URL, progress: @escaping TransferProgress) async throws {
        let reply = try await session.send(session.request("GET", address(path)))
        try session.check(reply, path: path)
        guard let link = try reply.json()["@microsoft.graph.downloadUrl"] as? String, let url = URL(string: link) else {
            throw BackupStoreError.notFound(path)
        }
        try session.check(try await transfer.retryingDownload(URLRequest(url: url), to: file, progress: progress), path: path)
    }

    public func delete(_ path: String) async throws {
        guard try !StorePath.checked(path).isEmpty else {
            throw BackupStoreError.failed("The backup folder itself can't be deleted.")
        }
        do {
            try session.check(try await session.send(session.request("DELETE", address(path))), path: path)
        } catch BackupStoreError.notFound {
            return
        }
    }
}
