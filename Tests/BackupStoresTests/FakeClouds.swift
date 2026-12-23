import CryptoKit
import Foundation
@testable import BackupStores

protocol FakeCloud: AnyObject, Sendable {
    func answer(_ request: URLRequest, body: Data) -> HTTPReply
}

final class FakeTransfer: HTTPTransfer {
    let cloud: any FakeCloud
    let requests = Box<[URLRequest]>([])
    let failures = Box<[HTTPReply]>([])

    init(_ cloud: any FakeCloud) {
        self.cloud = cloud
    }

    private func answer(_ request: URLRequest, _ body: Data) -> HTTPReply {
        requests.update { $0.append(request) }
        if let failure = failures.update({ $0.isEmpty ? nil : $0.removeFirst() }) {
            return failure
        }
        return cloud.answer(request, body: body)
    }

    func send(_ request: URLRequest, body: HTTPBody, progress: @escaping TransferProgress) async throws -> HTTPReply {
        let data: Data
        switch body {
        case .none: data = Data()
        case .data(let value): data = value
        case .file(let url): data = try Data(contentsOf: url)
        }
        let reply = answer(request, data)
        progress(Int64(data.count))
        return reply
    }

    func download(_ request: URLRequest, to file: URL, progress: @escaping TransferProgress) async throws -> HTTPReply {
        var reply = answer(request, Data())
        if reply.status < 300 {
            try reply.body.write(to: file)
            progress(Int64(reply.body.count))
            reply.body = Data()
        }
        return reply
    }
}

func json(_ value: Any, status: Int = 200, headers: [String: String] = [:]) -> HTTPReply {
    HTTPReply(status: status, headers: headers, body: (try? JSONSerialization.data(withJSONObject: value)) ?? Data())
}

func object(_ data: Data) -> [String: Any] {
    (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
}

func queryItems(_ request: URLRequest) -> [String: String] {
    let items = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?.queryItems ?? []
    return Dictionary(items.map { ($0.name, $0.value ?? "") }) { $1 }
}

func decodedPath(_ request: URLRequest) -> String {
    request.url?.path(percentEncoded: false) ?? ""
}

final class FakeS3: FakeCloud {
    let objects = Box<[String: Data]>([:])
    let signer: S3Signer
    let bucket: String
    let pageSize: Int

    init(bucket: String, accessKey: String, secretKey: String, region: String, pageSize: Int = 2) {
        signer = S3Signer(accessKey: accessKey, secretKey: secretKey, region: region)
        self.bucket = bucket
        self.pageSize = pageSize
    }

    func error(_ code: String, _ status: Int) -> HTTPReply {
        HTTPReply(status: status, body: Data("<?xml version=\"1.0\"?><Error><Code>\(code)</Code><Message>\(code)</Message></Error>".utf8))
    }

    func answer(_ request: URLRequest, body: Data) -> HTTPReply {
        guard let url = request.url, let method = request.httpMethod, let stamp = request.value(forHTTPHeaderField: "x-amz-date"),
              let hash = request.value(forHTTPHeaderField: "x-amz-content-sha256"), let date = HTTPDate.iso(Self.expanded(stamp))
        else {
            return error("AccessDenied", 403)
        }
        var headers: [String: String] = [:]
        for name in ["Content-MD5", "Content-Type"] {
            headers[name] = request.value(forHTTPHeaderField: name)
        }
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let query = (components?.queryItems ?? []).map { ($0.name, $0.value ?? "") }
        let host = url.port.map { "\(url.host() ?? ""):\($0)" } ?? url.host() ?? ""
        let expected = signer.headers(method: method, host: host, path: components?.percentEncodedPath ?? "", query: query, headers: headers, payloadHash: hash, date: date)
        guard expected["Authorization"] == request.value(forHTTPHeaderField: "Authorization") else {
            return error("SignatureDoesNotMatch", 403)
        }
        guard hash == FileDigest.hex(SHA256.hash(data: body)) else {
            return error("XAmzContentSHA256Mismatch", 400)
        }
        let parts = decodedPath(request).dropFirst().split(separator: "/", maxSplits: 1).map(String.init)
        guard parts.first == bucket else {
            return error("NoSuchBucket", 404)
        }
        guard parts.count == 2 else {
            return list(queryItems(request))
        }
        switch method {
        case "PUT":
            guard request.value(forHTTPHeaderField: "Content-MD5") == Data(Insecure.MD5.hash(data: body)).base64EncodedString() else {
                return error("BadDigest", 400)
            }
            objects.update { $0[parts[1]] = body }
            return HTTPReply(status: 200)
        case "GET":
            guard let data = objects.current[parts[1]] else {
                return error("NoSuchKey", 404)
            }
            return HTTPReply(status: 200, body: data)
        case "DELETE":
            objects.update { $0[parts[1]] = nil }
            return HTTPReply(status: 204)
        default:
            return error("MethodNotAllowed", 405)
        }
    }

    static func expanded(_ stamp: String) -> String {
        let text = Array(stamp)
        guard text.count == 16 else {
            return ""
        }
        return "\(String(text[0..<4]))-\(String(text[4..<6]))-\(String(text[6..<8]))T\(String(text[9..<11])):\(String(text[11..<13])):\(String(text[13..<15]))Z"
    }

    func list(_ query: [String: String]) -> HTTPReply {
        let prefix = query["prefix"] ?? ""
        var entries = Set<String>()
        for key in objects.current.keys where key.hasPrefix(prefix) {
            let rest = key.dropFirst(prefix.count)
            if let slash = rest.firstIndex(of: "/") {
                entries.insert(prefix + rest[...slash])
            } else {
                entries.insert(key)
            }
        }
        let after = query["continuation-token"] ?? ""
        let left = entries.sorted().filter { $0 > after }
        let page = left.prefix(pageSize)
        func escaped(_ text: String) -> String {
            text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
        }
        let content = page.map { entry in
            entry.hasSuffix("/")
                ? "<CommonPrefixes><Prefix>\(escaped(entry))</Prefix></CommonPrefixes>"
                : "<Contents><Key>\(escaped(entry))</Key><LastModified>2026-12-23T09:04:46.000Z</LastModified><Size>\(objects.current[entry]?.count ?? 0)</Size></Contents>"
        }.joined()
        let more = left.count > page.count
        let next = more ? "<NextContinuationToken>\(escaped(page.last ?? ""))</NextContinuationToken>" : ""
        return HTTPReply(status: 200, body: Data("<?xml version=\"1.0\"?><ListBucketResult xmlns=\"http://s3.amazonaws.com/doc/2006-03-01/\"><IsTruncated>\(more)</IsTruncated>\(next)\(content)</ListBucketResult>".utf8))
    }
}

final class FakeTokens: Sendable {
    let access = Box("access-1")
    let refresh = Box("refresh-1")
    let forms = Box<[[String: String]]>([])
    let ended = Box(false)

    func answer(_ body: Data) -> HTTPReply {
        var components = URLComponents()
        components.percentEncodedQuery = String(decoding: body, as: UTF8.self)
        let form = Dictionary((components.queryItems ?? []).map { ($0.name, $0.value ?? "") }) { $1 }
        forms.update { $0.append(form) }
        if ended.current || (form["grant_type"] == "refresh_token" && form["refresh_token"] != refresh.current) {
            return json(["error": "invalid_grant"], status: 400)
        }
        let count = forms.current.count + 1
        access.update { $0 = "access-\(count)" }
        refresh.update { $0 = "refresh-\(count)" }
        return json(["access_token": access.current, "refresh_token": refresh.current, "expires_in": 3600])
    }

    func accepts(_ request: URLRequest) -> Bool {
        request.value(forHTTPHeaderField: "Authorization") == "Bearer \(access.current)"
    }
}

final class FakeGoogleDrive: FakeCloud {
    struct File {
        var name: String
        var parent: String
        var folder: Bool
        var data: Data
    }

    let tokens = FakeTokens()
    let files = Box<[String: File]>([:])
    let uploads = Box<[String: (id: String, file: File)]>([:])

    func describe(_ id: String, _ file: File) -> [String: Any] {
        var value: [String: Any] = ["id": id, "name": file.name, "modifiedTime": "2026-12-23T09:04:46.000Z", "mimeType": file.folder ? GoogleDriveStore.folderType : "application/octet-stream"]
        if !file.folder {
            value["size"] = "\(file.data.count)"
            value["md5Checksum"] = FileDigest.hex(Insecure.MD5.hash(data: file.data))
        }
        return value
    }

    func answer(_ request: URLRequest, body: Data) -> HTTPReply {
        let url = request.url?.absoluteString ?? ""
        if url.hasPrefix("https://oauth2.googleapis.com/token") {
            return tokens.answer(body)
        }
        guard tokens.accepts(request) else {
            return json(["error": "unauthorized"], status: 401)
        }
        let id = request.url?.lastPathComponent ?? ""
        switch request.httpMethod {
        case "GET" where id == "files":
            return search(queryItems(request)["q"] ?? "")
        case "GET":
            guard let file = files.current[id] else {
                return json([:], status: 404)
            }
            return HTTPReply(status: 200, body: file.data)
        case "POST" where url.contains("/upload/"):
            let value = object(body)
            let file = File(name: value["name"] as? String ?? "", parent: (value["parents"] as? [String])?.first ?? "", folder: false, data: Data())
            return start(UUID().uuidString, file)
        case "PATCH":
            guard let file = files.current[id] else {
                return json([:], status: 404)
            }
            return start(id, file)
        case "PUT":
            guard var upload = uploads.current[id] else {
                return json([:], status: 404)
            }
            upload.file.data = body
            files.update { $0[upload.id] = upload.file }
            return json(describe(upload.id, upload.file))
        case "POST":
            let value = object(body)
            let new = UUID().uuidString
            files.update { $0[new] = File(name: value["name"] as? String ?? "", parent: (value["parents"] as? [String])?.first ?? "", folder: true, data: Data()) }
            return json(["id": new])
        case "DELETE":
            files.update { $0[id] = nil }
            return HTTPReply(status: 204)
        default:
            return json([:], status: 400)
        }
    }

    func start(_ id: String, _ file: File) -> HTTPReply {
        let session = UUID().uuidString
        uploads.update { $0[session] = (id, file) }
        return HTTPReply(status: 200, headers: ["location": "https://www.googleapis.com/upload/session/\(session)"])
    }

    func search(_ query: String) -> HTTPReply {
        func value(_ pattern: String) -> String? {
            guard let range = query.range(of: pattern + #"'((?:[^'\\]|\\.)*)'"#, options: .regularExpression) else {
                return nil
            }
            let text = query[range].dropFirst(pattern.count + 1).dropLast()
            return text.replacingOccurrences(of: "\\'", with: "'").replacingOccurrences(of: "\\\\", with: "\\")
        }
        let name = value("name = ")
        let parent = query.range(of: #"'[^']*' in parents"#, options: .regularExpression).map { query[$0].split(separator: "'").first.map(String.init) ?? "" }
        let wantsFolder = query.contains("mimeType = ")
        let wantsFile = query.contains("mimeType != ")
        let found = files.current.filter { entry in
            (name == nil || entry.value.name == name) && entry.value.parent == parent && (!wantsFolder || entry.value.folder) && (!wantsFile || !entry.value.folder)
        }
        return json(["files": found.map { describe($0.key, $0.value) }])
    }
}

final class FakeOneDrive: FakeCloud {
    let tokens = FakeTokens()
    let files = Box<[String: Data]>([:])
    let uploads = Box<[String: (path: String, data: Data)]>([:])

    func answer(_ request: URLRequest, body: Data) -> HTTPReply {
        let url = request.url?.absoluteString ?? ""
        if url.hasPrefix("https://login.microsoftonline.com/") {
            return tokens.answer(body)
        }
        if url.hasPrefix("https://upload.example/") {
            return receive(request, body: body)
        }
        if url.hasPrefix("https://download.example/") {
            guard request.value(forHTTPHeaderField: "Authorization") == nil else {
                return json([:], status: 400)
            }
            return HTTPReply(status: 200, body: files.current[queryItems(request)["path"] ?? ""] ?? Data())
        }
        guard tokens.accepts(request) else {
            return json([:], status: 401)
        }
        let path = decodedPath(request)
        let rest = path.replacingOccurrences(of: "/v1.0/me/drive/special/approot", with: "")
        if rest == "/children" {
            return children("")
        }
        if rest.hasSuffix(":/children") {
            return children(String(rest.dropFirst(2).dropLast(10)))
        }
        if rest.hasSuffix(":/createUploadSession") {
            let id = UUID().uuidString
            uploads.update { $0[id] = (String(rest.dropFirst(2).dropLast(21)), Data()) }
            return json(["uploadUrl": "https://upload.example/\(id)"])
        }
        let name = String(rest.dropFirst(2))
        guard files.current[name] != nil else {
            return json([:], status: 404)
        }
        if request.httpMethod == "DELETE" {
            files.update { $0[name] = nil }
            return HTTPReply(status: 204)
        }
        return json(["name": name, "@microsoft.graph.downloadUrl": "https://download.example/?" + URLText.query([("path", name)])])
    }

    func receive(_ request: URLRequest, body: Data) -> HTTPReply {
        let id = request.url?.lastPathComponent ?? ""
        guard var upload = uploads.current[id], request.value(forHTTPHeaderField: "Authorization") == nil,
              let range = request.value(forHTTPHeaderField: "Content-Range")?.dropFirst(6).split(whereSeparator: { "-/".contains($0) }).compactMap({ Int($0) }),
              range.count == 3, range[0] == upload.data.count, range[1] == range[0] + body.count - 1
        else {
            return json([:], status: 416)
        }
        upload.data += body
        uploads.update { $0[id] = upload }
        guard upload.data.count == range[2] else {
            return json(["nextExpectedRanges": ["\(upload.data.count)-"]], status: 202)
        }
        files.update { $0[upload.path] = upload.data }
        return json(["name": upload.path, "size": upload.data.count], status: 201)
    }

    func children(_ folder: String) -> HTTPReply {
        let prefix = folder.isEmpty ? "" : folder + "/"
        var values: [String: [String: Any]] = [:]
        for (path, data) in files.current where path.hasPrefix(prefix) {
            let parts = path.dropFirst(prefix.count).split(separator: "/").map(String.init)
            values[parts[0]] = parts.count > 1 ? ["name": parts[0], "size": 1, "folder": ["childCount": 1]] : ["name": parts[0], "size": data.count]
        }
        guard !values.isEmpty || folder.isEmpty else {
            return json([:], status: 404)
        }
        return json(["value": Array(values.values)])
    }
}

final class FakeDropbox: FakeCloud {
    let tokens = FakeTokens()
    let files = Box<[String: Data]>([:])
    let sessions = Box<[String: Data]>([:])

    func answer(_ request: URLRequest, body: Data) -> HTTPReply {
        let url = request.url?.absoluteString ?? ""
        if url == "https://api.dropboxapi.com/oauth2/token" {
            return tokens.answer(body)
        }
        guard tokens.accepts(request) else {
            return json([:], status: 401)
        }
        let argument = request.value(forHTTPHeaderField: "Dropbox-API-Arg")
        if let argument, argument.unicodeScalars.contains(where: { $0.value > 126 }) {
            return json([:], status: 400)
        }
        let value = object(argument.map { Data($0.utf8) } ?? body)
        let path = value["path"] as? String ?? ""
        switch url.replacingOccurrences(of: DropboxStore.api, with: "").replacingOccurrences(of: DropboxStore.content, with: "") {
        case "list_folder":
            return list(path)
        case "list_folder/continue":
            return json(["entries": [[String: Any]](), "has_more": false])
        case "upload":
            return store(path, body)
        case "upload_session/start":
            let id = UUID().uuidString
            sessions.update { $0[id] = body }
            return json(["session_id": id])
        case "upload_session/append_v2", "upload_session/finish":
            let cursor = value["cursor"] as? [String: Any] ?? [:]
            let id = cursor["session_id"] as? String ?? ""
            guard let known = sessions.current[id], (cursor["offset"] as? NSNumber)?.intValue == known.count else {
                return json(["error_summary": "incorrect_offset/"], status: 409)
            }
            sessions.update { $0[id] = known + body }
            guard let commit = value["commit"] as? [String: Any] else {
                return json([:])
            }
            return store(commit["path"] as? String ?? "", known + body)
        case "download":
            guard let data = files.current[path] else {
                return json(["error_summary": "path/not_found/"], status: 409)
            }
            return HTTPReply(status: 200, body: data)
        case "delete_v2":
            guard files.current[path] != nil else {
                return json(["error_summary": "path_lookup/not_found/"], status: 409)
            }
            files.update { $0[path] = nil }
            return json([:])
        default:
            return json([:], status: 400)
        }
    }

    func store(_ path: String, _ data: Data) -> HTTPReply {
        files.update { $0[path] = data }
        var whole = SHA256()
        var offset = 0
        while offset < data.count {
            whole.update(data: Data(SHA256.hash(data: data[offset..<min(offset + (4 << 20), data.count)])))
            offset += 4 << 20
        }
        return json(["name": path, "size": data.count, "content_hash": FileDigest.hex(whole.finalize())])
    }

    func list(_ folder: String) -> HTTPReply {
        var values: [String: [String: Any]] = [:]
        for (path, data) in files.current where path.hasPrefix(folder + "/") {
            let parts = path.dropFirst(folder.count + 1).split(separator: "/").map(String.init)
            values[parts[0]] = parts.count > 1 ? [".tag": "folder", "name": parts[0]] : [".tag": "file", "name": parts[0], "size": data.count]
        }
        guard !values.isEmpty || folder.isEmpty else {
            return json(["error_summary": "path/not_found/"], status: 409)
        }
        return json(["entries": Array(values.values), "has_more": true, "cursor": "c"])
    }
}
