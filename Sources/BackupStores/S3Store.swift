import CryptoKit
import Foundation

struct S3Signer: Sendable {
    let accessKey: String
    let secretKey: String
    let region: String

    static let algorithm = "AWS4-HMAC-SHA256"
    static let emptyHash = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"

    func headers(method: String, host: String, path: String, query: [(String, String)], headers: [String: String], payloadHash: String, date: Date) -> [String: String] {
        let stamp = Self.stamp(date)
        let day = String(stamp.prefix(8))
        var signed: [String: String] = [:]
        for (name, value) in headers {
            signed[name.lowercased()] = value.trimmingCharacters(in: .whitespaces)
        }
        signed["host"] = host
        signed["x-amz-date"] = stamp
        signed["x-amz-content-sha256"] = payloadHash
        let names = signed.keys.sorted()
        let canonicalQuery = query
            .map { (URLText.encode($0.0), URLText.encode($0.1)) }
            .sorted { $0 < $1 }
            .map { "\($0.0)=\($0.1)" }
            .joined(separator: "&")
        let signedNames = names.joined(separator: ";")
        let canonical = [
            method,
            path,
            canonicalQuery,
            names.map { "\($0):\(signed[$0] ?? "")\n" }.joined(),
            signedNames,
            payloadHash,
        ].joined(separator: "\n")
        let scope = "\(day)/\(region)/s3/aws4_request"
        let text = [Self.algorithm, stamp, scope, FileDigest.hex(SHA256.hash(data: Data(canonical.utf8)))].joined(separator: "\n")
        var key = SymmetricKey(data: Data(("AWS4" + secretKey).utf8))
        for part in [day, region, "s3", "aws4_request"] {
            key = SymmetricKey(data: Data(HMAC<SHA256>.authenticationCode(for: Data(part.utf8), using: key)))
        }
        let signature = FileDigest.hex(HMAC<SHA256>.authenticationCode(for: Data(text.utf8), using: key))
        var result = headers
        result["x-amz-date"] = stamp
        result["x-amz-content-sha256"] = payloadHash
        result["Authorization"] = "\(Self.algorithm) Credential=\(accessKey)/\(scope),SignedHeaders=\(signedNames),Signature=\(signature)"
        return result
    }

    static func stamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        return formatter.string(from: date)
    }
}

public struct S3Store: BackupStore {
    let endpoint: URL
    let bucket: String
    let prefix: String
    let signer: S3Signer
    let transfer: any HTTPTransfer
    let clock: @Sendable () -> Date

    public init(
        endpoint: String,
        region: String,
        bucket: String,
        prefix: String = "",
        accessKey: String,
        secretKey: String,
        transfer: any HTTPTransfer = URLSessionTransfer(),
        clock: @escaping @Sendable () -> Date = { Date() }
    ) throws {
        self.endpoint = try LocalAddress.checked(endpoint)
        self.bucket = bucket
        self.prefix = try StorePath.checked(prefix).joined(separator: "/")
        signer = S3Signer(accessKey: accessKey, secretKey: secretKey, region: region.isEmpty ? "auto" : region)
        self.transfer = transfer
        self.clock = clock
    }

    func key(_ path: String) throws -> String {
        try StorePath.checked(StorePath.join(prefix, path)).joined(separator: "/")
    }

    func request(_ method: String, key: String = "", query: [(String, String)] = [], headers: [String: String] = [:], payloadHash: String = S3Signer.emptyHash) throws -> URLRequest {
        let base = StorePath.components(endpoint.path(percentEncoded: false))
        let path = "/" + URLText.encodePath(base + [bucket] + StorePath.components(key))
        var components = URLComponents()
        components.scheme = endpoint.scheme
        components.host = endpoint.host()
        components.port = endpoint.port
        components.percentEncodedPath = path
        if !query.isEmpty {
            components.percentEncodedQuery = URLText.query(query)
        }
        guard let url = components.url, let name = endpoint.host() else {
            throw BackupStoreError.refused("The S3 address isn't valid.")
        }
        let host = endpoint.port.map { "\(name):\($0)" } ?? name
        var request = URLRequest(url: url)
        request.httpMethod = method
        let signed = signer.headers(method: method, host: host, path: path, query: query, headers: headers, payloadHash: payloadHash, date: clock())
        for (name, value) in signed {
            request.setValue(value, forHTTPHeaderField: name)
        }
        return request
    }

    public func list(_ folder: String) async throws -> [StoredItem] {
        let folderKey = try key(folder)
        let start = folderKey.isEmpty ? "" : folderKey + "/"
        var token: String?
        var items: [StoredItem] = []
        repeat {
            var query = [("list-type", "2"), ("delimiter", "/"), ("prefix", start)]
            if let token {
                query.append(("continuation-token", token))
            }
            let reply = try await transfer.retrying(request("GET", query: query))
            try check(reply, path: folder)
            let root = try XMLReader.parse(reply.body)
            for entry in root.all("Contents") {
                guard let key = entry.value("Key"), key.hasPrefix(start), key != start else {
                    continue
                }
                items.append(StoredItem(name: String(key.dropFirst(start.count)), bytes: Int64(entry.value("Size") ?? "") ?? 0, modified: HTTPDate.iso(entry.value("LastModified"))))
            }
            for entry in root.all("CommonPrefixes") {
                guard let key = entry.value("Prefix"), key.hasPrefix(start) else {
                    continue
                }
                items.append(StoredItem(name: StorePath.name(key), isFolder: true))
            }
            token = root.value("IsTruncated") == "true" ? root.value("NextContinuationToken") : nil
        } while token != nil
        return items
    }

    public func upload(_ file: URL, to path: String, progress: @escaping TransferProgress) async throws {
        let (hash, md5) = try await Blocking.run {
            (try FileDigest.hex(file), Data(try FileDigest.digest(file, Insecure.MD5())).base64EncodedString())
        }
        let headers = ["Content-MD5": md5, "Content-Type": "application/octet-stream"]
        let reply = try await transfer.retrying(request("PUT", key: key(path), headers: headers, payloadHash: hash), body: .file(file), progress: progress)
        try check(reply, path: path)
    }

    public func download(_ path: String, to file: URL, progress: @escaping TransferProgress) async throws {
        let reply = try await transfer.retryingDownload(request("GET", key: key(path)), to: file, progress: progress)
        try check(reply, path: path)
    }

    public func delete(_ path: String) async throws {
        let reply = try await transfer.retrying(request("DELETE", key: key(path)))
        do {
            try check(reply, path: path)
        } catch BackupStoreError.notFound {
            return
        }
    }

    func check(_ reply: HTTPReply, path: String) throws {
        guard !reply.succeeded else {
            return
        }
        let error = try? XMLReader.parse(reply.body)
        let code = error?.value("Code") ?? ""
        switch (reply.status, code) {
        case (_, "NoSuchBucket"):
            throw BackupStoreError.refused("There is no bucket called \(bucket) there.")
        case (404, _):
            throw BackupStoreError.notFound(path)
        case (_, "InvalidAccessKeyId"), (_, "SignatureDoesNotMatch"), (_, "InvalidSecurity"), (401, _):
            throw BackupStoreError.signIn("The key ID or the secret key wasn't accepted.")
        case (_, "RequestTimeTooSkewed"):
            throw BackupStoreError.refused("The clock of this Mac is off, so the storage refused the request.")
        case (_, "QuotaExceeded"), (_, "ServiceQuotaExceeded"), (507, _):
            throw BackupStoreError.full("The storage is full.")
        case (301, _), (307, _), (_, "PermanentRedirect"), (_, "AuthorizationHeaderMalformed"):
            throw BackupStoreError.refused("The bucket is in another region. Check the region.")
        case (403, _):
            throw BackupStoreError.refused("This key isn't allowed to do that in the bucket \(bucket).")
        case (429, _), (500..., _):
            throw BackupStoreError.unreachable("The storage is busy (error \(reply.status)).")
        default:
            let detail = error?.value("Message") ?? "error \(reply.status)"
            throw BackupStoreError.failed("The storage answered: \(detail)")
        }
    }
}
