import Foundation

public struct WebDAVStore: BackupStore {
    let base: URL
    let root: [String]
    let authorization: String
    let transfer: any HTTPTransfer

    static let query = """
    <?xml version="1.0" encoding="utf-8"?>
    <d:propfind xmlns:d="DAV:"><d:prop><d:resourcetype/><d:getcontentlength/><d:getlastmodified/></d:prop></d:propfind>
    """

    public init(address: String, folder: String = "", user: String, password: String, transfer: any HTTPTransfer = URLSessionTransfer()) throws {
        base = try LocalAddress.checked(address)
        root = try StorePath.checked(folder)
        authorization = "Basic " + Data("\(user):\(password)".utf8).base64EncodedString()
        self.transfer = transfer
    }

    public static func nextcloudAddress(_ address: String, user: String) throws -> String {
        let url = try LocalAddress.checked(address)
        let parts = StorePath.components(url.path(percentEncoded: false)) + ["remote.php", "dav", "files", user]
        var components = URLComponents()
        components.scheme = url.scheme
        components.host = url.host()
        components.port = url.port
        components.percentEncodedPath = "/" + URLText.encodePath(parts)
        return components.string ?? address
    }

    func url(_ parts: [String], folder: Bool = false) throws -> URL {
        let all = StorePath.components(base.path(percentEncoded: false)) + parts
        var components = URLComponents()
        components.scheme = base.scheme
        components.host = base.host()
        components.port = base.port
        components.percentEncodedPath = "/" + URLText.encodePath(all) + (folder && !all.isEmpty ? "/" : "")
        guard let url = components.url else {
            throw BackupStoreError.refused("The WebDAV address isn't valid.")
        }
        return url
    }

    func parts(_ path: String) throws -> [String] {
        try root + StorePath.checked(path)
    }

    func request(_ method: String, _ url: URL, headers: [String: String] = [:]) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue(authorization, forHTTPHeaderField: "Authorization")
        for (name, value) in headers {
            request.setValue(value, forHTTPHeaderField: name)
        }
        return request
    }

    func properties(_ url: URL, depth: Int, path: String) async throws -> [(path: String, item: StoredItem)] {
        let request = request("PROPFIND", url, headers: ["Depth": "\(depth)", "Content-Type": "application/xml; charset=utf-8"])
        let reply = try await transfer.retrying(request, body: .data(Data(Self.query.utf8)))
        try check(reply, path: path)
        guard reply.status == 207 else {
            throw BackupStoreError.refused("This address doesn't answer like a WebDAV server.")
        }
        return try XMLReader.parse(reply.body).all("response").compactMap { response in
            guard let href = response.value("href"), let found = URL(string: href, relativeTo: base) else {
                return nil
            }
            let parts = StorePath.components(found.path(percentEncoded: false))
            let properties = response.all("propstat").first { $0.value("status")?.contains(" 200") ?? true }?.first("prop")
            let item = StoredItem(
                name: parts.last ?? "",
                bytes: Int64(properties?.value("getcontentlength") ?? "") ?? 0,
                modified: HTTPDate.parse(properties?.value("getlastmodified")),
                isFolder: properties?.first("resourcetype")?.first("collection") != nil
            )
            return (parts.joined(separator: "/"), item)
        }
    }

    public func list(_ folder: String) async throws -> [StoredItem] {
        let target = try url(parts(folder), folder: true)
        let own = StorePath.components(target.path(percentEncoded: false)).joined(separator: "/")
        do {
            return try await properties(target, depth: 1, path: folder).filter { $0.path != own }.map(\.item)
        } catch BackupStoreError.notFound {
            return []
        }
    }

    func makeFolders(_ parts: [String]) async throws {
        guard !parts.isEmpty else {
            return
        }
        if let reply = try? await transfer.send(request("PROPFIND", url(parts, folder: true), headers: ["Depth": "0"])), reply.status == 207 {
            return
        }
        for count in 1...parts.count {
            let reply = try await transfer.send(request("MKCOL", url(Array(parts.prefix(count)), folder: true)))
            guard reply.status != 405, reply.status != 301 else {
                continue
            }
            try check(reply, path: parts.prefix(count).joined(separator: "/"))
        }
    }

    public func upload(_ file: URL, to path: String, progress: @escaping TransferProgress) async throws {
        let target = try parts(path)
        let partial = Array(target.dropLast()) + ["." + (target.last ?? "") + StorePath.partialSuffix]
        try await makeFolders(Array(target.dropLast()))
        let bytes = Int64((try FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.int64Value ?? 0)
        try await put(file, to: partial, bytes: bytes, path: path, progress: progress)
        let move = try await transfer.send(request("MOVE", url(partial), headers: ["Destination": url(target).absoluteString, "Overwrite": "T"]))
        guard !move.succeeded else {
            return
        }
        _ = try? await transfer.send(request("DELETE", url(partial)))
        try await put(file, to: target, bytes: bytes, path: path, progress: progress)
    }

    func put(_ file: URL, to parts: [String], bytes: Int64, path: String, progress: @escaping TransferProgress) async throws {
        let reply = try await transfer.retrying(request("PUT", url(parts), headers: ["Content-Type": "application/octet-stream"]), body: .file(file), progress: progress)
        try check(reply, path: path)
        let stored = try await properties(url(parts), depth: 0, path: path).first?.item.bytes
        guard stored == bytes else {
            _ = try? await transfer.send(request("DELETE", url(parts)))
            throw BackupStoreError.failed("The server only kept \(stored ?? 0) of \(bytes) bytes of \(StorePath.name(path)).")
        }
    }

    public func download(_ path: String, to file: URL, progress: @escaping TransferProgress) async throws {
        let reply = try await transfer.retryingDownload(request("GET", url(parts(path))), to: file, progress: progress)
        try check(reply, path: path)
    }

    public func delete(_ path: String) async throws {
        let parts = try parts(path)
        guard parts.count > root.count else {
            throw BackupStoreError.failed("The backup folder itself can't be deleted.")
        }
        let reply = try await transfer.retrying(request("DELETE", url(parts)))
        do {
            try check(reply, path: path)
        } catch BackupStoreError.notFound {
            return
        }
    }

    func check(_ reply: HTTPReply, path: String) throws {
        switch reply.status {
        case 200..<300:
            return
        case 401:
            throw BackupStoreError.signIn("The user name or password wasn't accepted.")
        case 403:
            throw BackupStoreError.refused("This account isn't allowed to write there.")
        case 404, 409, 410:
            throw BackupStoreError.notFound(path)
        case 405, 501:
            throw BackupStoreError.refused("This address doesn't answer like a WebDAV server.")
        case 300..<400:
            throw BackupStoreError.refused("The server sends FitVault to another address. Enter that address instead.")
        case 413:
            throw BackupStoreError.refused("The server doesn't accept files this large.")
        case 507:
            throw BackupStoreError.full("The WebDAV storage is full.")
        case 423, 429, 500...:
            throw BackupStoreError.unreachable("The WebDAV server is busy (error \(reply.status)).")
        default:
            throw BackupStoreError.failed("The WebDAV server answered with error \(reply.status).")
        }
    }
}
