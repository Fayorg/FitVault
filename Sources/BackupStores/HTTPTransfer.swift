import Foundation

public struct HTTPReply: Sendable {
    public var status: Int
    public var headers: [String: String]
    public var body: Data

    public init(status: Int, headers: [String: String] = [:], body: Data = Data()) {
        self.status = status
        self.headers = headers
        self.body = body
    }

    var succeeded: Bool {
        (200..<300).contains(status)
    }

    var text: String {
        String(decoding: body.prefix(4096), as: UTF8.self)
    }

    func json() throws -> [String: Any] {
        guard let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
            throw BackupStoreError.failed("The server sent an answer FitVault doesn't understand.")
        }
        return object
    }
}

public enum HTTPBody: Sendable {
    case none
    case data(Data)
    case file(URL)

    var size: Int64 {
        switch self {
        case .none:
            return 0
        case .data(let data):
            return Int64(data.count)
        case .file(let file):
            let attributes = try? FileManager.default.attributesOfItem(atPath: file.path)
            return (attributes?[.size] as? NSNumber)?.int64Value ?? 0
        }
    }
}

public protocol HTTPTransfer: Sendable {
    func send(_ request: URLRequest, body: HTTPBody, progress: @escaping TransferProgress) async throws -> HTTPReply
    func download(_ request: URLRequest, to file: URL, progress: @escaping TransferProgress) async throws -> HTTPReply
}

extension HTTPTransfer {
    func send(_ request: URLRequest, body: HTTPBody = .none) async throws -> HTTPReply {
        try await send(request, body: body, progress: { _ in })
    }

    func retrying(_ request: URLRequest, body: HTTPBody = .none, progress: @escaping TransferProgress = { _ in }) async throws -> HTTPReply {
        try await Self.retrying { try await send(request, body: body, progress: progress) }
    }

    func retryingDownload(_ request: URLRequest, to file: URL, progress: @escaping TransferProgress) async throws -> HTTPReply {
        try await Self.retrying { try await download(request, to: file, progress: progress) }
    }

    private static func retrying(_ body: () async throws -> HTTPReply) async throws -> HTTPReply {
        var attempt = 0
        while true {
            let reply = try await body()
            guard attempt < 2, reply.status == 429 || reply.status >= 500, reply.status != 507 else {
                return reply
            }
            attempt += 1
            let wanted = reply.headers["retry-after"].flatMap(Double.init) ?? pow(2, Double(attempt))
            try await Task.sleep(for: .seconds(min(max(wanted, 0), 20)))
        }
    }
}

public final class URLSessionTransfer: HTTPTransfer {
    private let session: URLSession

    public init(session: URLSession? = nil) {
        if let session {
            self.session = session
            return
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 3600
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCache = nil
        configuration.waitsForConnectivity = false
        self.session = URLSession(configuration: configuration)
    }

    public func send(_ request: URLRequest, body: HTTPBody, progress: @escaping TransferProgress) async throws -> HTTPReply {
        let watcher = TransferWatcher(upload: progress)
        let size = body.size
        do {
            let (data, response): (Data, URLResponse)
            switch body {
            case .none:
                (data, response) = try await session.data(for: request, delegate: watcher)
            case .data(let payload):
                (data, response) = try await session.upload(for: request, from: payload, delegate: watcher)
            case .file(let file):
                (data, response) = try await session.upload(for: request, fromFile: file, delegate: watcher)
            }
            let reply = try Self.reply(response, body: data)
            if reply.succeeded {
                watcher.report(sent: size)
            }
            return reply
        } catch {
            throw Self.translated(error, host: request.url?.host())
        }
    }

    public func download(_ request: URLRequest, to file: URL, progress: @escaping TransferProgress) async throws -> HTTPReply {
        let watcher = TransferWatcher(download: progress)
        do {
            let (location, response) = try await session.download(for: request, delegate: watcher)
            defer { try? FileManager.default.removeItem(at: location) }
            var reply = try Self.reply(response, body: Data())
            if reply.succeeded {
                try? FileManager.default.removeItem(at: file)
                try FileManager.default.moveItem(at: location, to: file)
            } else {
                reply.body = (try? Data(contentsOf: location)) ?? Data()
            }
            return reply
        } catch {
            throw Self.translated(error, host: request.url?.host())
        }
    }

    static func reply(_ response: URLResponse, body: Data) throws -> HTTPReply {
        guard let response = response as? HTTPURLResponse else {
            throw BackupStoreError.failed("The server sent an answer FitVault doesn't understand.")
        }
        var headers: [String: String] = [:]
        for (key, value) in response.allHeaderFields {
            headers[String(describing: key).lowercased()] = String(describing: value)
        }
        return HTTPReply(status: response.statusCode, headers: headers, body: body)
    }

    static func translated(_ error: any Error, host: String?) -> any Error {
        guard let error = error as? URLError else {
            return error
        }
        let host = host ?? "The server"
        switch error.code {
        case .cancelled:
            return CancellationError()
        case .notConnectedToInternet, .networkConnectionLost, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed, .timedOut, .internationalRoamingOff, .dataNotAllowed:
            return BackupStoreError.unreachable("\(host) can't be reached right now.")
        case .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot, .secureConnectionFailed:
            return BackupStoreError.refused("The certificate of \(host) isn't trusted, so FitVault didn't connect.")
        case .appTransportSecurityRequiresSecureConnection:
            return BackupStoreError.refused("Use an address that starts with https://.")
        default:
            return BackupStoreError.failed(error.localizedDescription)
        }
    }
}

final class TransferWatcher: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let upload: TransferProgress?
    private let download: TransferProgress?
    private let lock = NSLock()
    private var sent: Int64 = 0
    private var observation: NSKeyValueObservation?

    init(upload: TransferProgress? = nil, download: TransferProgress? = nil) {
        self.upload = upload
        self.download = download
    }

    func report(sent total: Int64) {
        lock.withLock {
            guard total > sent else {
                return
            }
            sent = total
            upload?(total)
        }
    }

    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        guard let download else {
            return
        }
        observation = task.observe(\.countOfBytesReceived) { task, _ in
            download(task.countOfBytesReceived)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        report(sent: totalBytesSent)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest) async -> URLRequest? {
        guard let from = task.currentRequest?.url, let to = request.url, from.host() == to.host(), from.port == to.port, from.scheme == to.scheme else {
            return nil
        }
        return request
    }
}

public enum LocalAddress {
    public static func isLocal(_ host: String) -> Bool {
        let host = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if host == "localhost" || host.hasSuffix(".local") || (!host.contains(".") && !host.contains(":")) {
            return true
        }
        let parts = host.split(separator: ".", omittingEmptySubsequences: false).compactMap { UInt8($0) }
        if parts.count == 4, host.split(separator: ".").count == 4 {
            switch (parts[0], parts[1]) {
            case (10, _), (127, _), (192, 168), (169, 254):
                return true
            case (172, 16...31), (100, 64...127):
                return true
            default:
                return false
            }
        }
        return host == "::1" || host.hasPrefix("fe80:") || (host.contains(":") && (host.hasPrefix("fc") || host.hasPrefix("fd")))
    }

    static func checked(_ address: String) throws -> URL {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = trimmed.contains("://") ? trimmed : "https://" + trimmed
        guard let url = URL(string: text), let host = url.host(), !host.isEmpty, let scheme = url.scheme?.lowercased(), url.user() == nil else {
            throw BackupStoreError.refused("\"\(trimmed)\" isn't a valid address.")
        }
        switch scheme {
        case "https":
            return url
        case "http" where isLocal(host):
            return url
        case "http":
            throw BackupStoreError.refused("Use an https:// address. Without it, your password would be sent readable over the internet.")
        default:
            throw BackupStoreError.refused("Use an address that starts with https://.")
        }
    }
}
