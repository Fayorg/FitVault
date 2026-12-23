import BrowserCallback
import CryptoKit
import Foundation

public struct OAuthProvider: Sendable, Hashable {
    public var name: String
    public var clientID: String
    public var clientSecret: String?
    var authorizeURL: String
    var tokenURL: String
    var scopes: [String]
    var parameters: [String: String]
    var redirectHost: String
    var ports: [UInt16]

    public var isConfigured: Bool {
        !clientID.isEmpty
    }

    public static func google(clientID: String, clientSecret: String) -> OAuthProvider {
        OAuthProvider(
            name: "Google Drive",
            clientID: clientID,
            clientSecret: clientSecret,
            authorizeURL: "https://accounts.google.com/o/oauth2/v2/auth",
            tokenURL: "https://oauth2.googleapis.com/token",
            scopes: ["https://www.googleapis.com/auth/drive.file"],
            parameters: ["access_type": "offline", "prompt": "consent"],
            redirectHost: "127.0.0.1",
            ports: []
        )
    }

    public static func microsoft(clientID: String) -> OAuthProvider {
        OAuthProvider(
            name: "OneDrive",
            clientID: clientID,
            clientSecret: nil,
            authorizeURL: "https://login.microsoftonline.com/common/oauth2/v2.0/authorize",
            tokenURL: "https://login.microsoftonline.com/common/oauth2/v2.0/token",
            scopes: ["Files.ReadWrite.AppFolder", "offline_access"],
            parameters: ["prompt": "select_account"],
            redirectHost: "localhost",
            ports: []
        )
    }

    public static let dropboxPorts: [UInt16] = [53682, 53683, 53684]

    public static func dropbox(clientID: String) -> OAuthProvider {
        OAuthProvider(
            name: "Dropbox",
            clientID: clientID,
            clientSecret: nil,
            authorizeURL: "https://www.dropbox.com/oauth2/authorize",
            tokenURL: "https://api.dropboxapi.com/oauth2/token",
            scopes: ["files.content.write", "files.content.read", "files.metadata.read"],
            parameters: ["token_access_type": "offline"],
            redirectHost: "localhost",
            ports: dropboxPorts
        )
    }

    func signInURL(redirect: String, state: String, challenge: String) -> URL? {
        var items = parameters
        items["client_id"] = clientID
        items["redirect_uri"] = redirect
        items["response_type"] = "code"
        items["scope"] = scopes.joined(separator: " ")
        items["state"] = state
        items["code_challenge"] = challenge
        items["code_challenge_method"] = "S256"
        return URL(string: authorizeURL + "?" + URLText.query(items.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }))
    }
}

public enum AppRegistrations {
    public static let google = OAuthProvider.google(clientID: "", clientSecret: "")
    public static let microsoft = OAuthProvider.microsoft(clientID: "")
    public static let dropbox = OAuthProvider.dropbox(clientID: "")
}

public struct OAuthTokens: Codable, Sendable, Hashable {
    public var refreshToken: String
    public var accessToken: String
    public var expiresAt: Date

    public init(refreshToken: String, accessToken: String, expiresAt: Date) {
        self.refreshToken = refreshToken
        self.accessToken = accessToken
        self.expiresAt = expiresAt
    }

    public var encoded: String {
        get throws {
            String(decoding: try JSONEncoder().encode(self), as: UTF8.self)
        }
    }
}

enum OAuthRequests {
    static func random() -> String {
        base64URL(Data((0..<32).map { _ in UInt8.random(in: .min ... .max) }))
    }

    static func challenge(_ verifier: String) -> String {
        base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    static func tokens(_ provider: OAuthProvider, _ fields: [String: String], previous: String?, transfer: any HTTPTransfer, now: Date) async throws -> OAuthTokens {
        guard let url = URL(string: provider.tokenURL) else {
            throw BackupStoreError.failed("\(provider.name) isn't set up correctly.")
        }
        var fields = fields
        fields["client_id"] = provider.clientID
        fields["client_secret"] = provider.clientSecret
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let reply = try await transfer.retrying(request, body: .data(Data(URLText.query(fields.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }).utf8)))
        guard reply.succeeded else {
            if reply.status == 400 || reply.status == 401 {
                throw BackupStoreError.signIn("Your \(provider.name) sign-in has ended. Sign in again.")
            }
            throw BackupStoreError.unreachable("\(provider.name) can't be reached right now (error \(reply.status)).")
        }
        let json = try reply.json()
        guard let access = json["access_token"] as? String, let refresh = json["refresh_token"] as? String ?? previous else {
            throw BackupStoreError.signIn("\(provider.name) didn't complete the sign-in. Try again.")
        }
        let lifetime = (json["expires_in"] as? NSNumber)?.doubleValue ?? 3600
        return OAuthTokens(refreshToken: refresh, accessToken: access, expiresAt: now.addingTimeInterval(lifetime))
    }
}

public struct OAuthSignIn: Sendable {
    let provider: OAuthProvider
    let transfer: any HTTPTransfer

    public init(provider: OAuthProvider, transfer: any HTTPTransfer = URLSessionTransfer()) {
        self.provider = provider
        self.transfer = transfer
    }

    public func run(timeout: TimeInterval = 600, open: @Sendable (URL) async throws -> Void) async throws -> OAuthTokens {
        guard provider.isConfigured else {
            throw BackupStoreError.refused("This version of FitVault can't sign in to \(provider.name).")
        }
        let state = OAuthRequests.random()
        let verifier = OAuthRequests.random()
        let server = LoopbackServer(ports: provider.ports, title: "Signed in to \(provider.name)") { components in
            Self.code(from: components, state: state)
        }
        defer { server.stop() }
        do {
            let port = try await server.start()
            let redirect = "http://\(provider.redirectHost):\(port)"
            guard let url = provider.signInURL(redirect: redirect, state: state, challenge: OAuthRequests.challenge(verifier)) else {
                throw BackupStoreError.failed("\(provider.name) isn't set up correctly.")
            }
            try await open(url)
            let code = try await server.wait(timeout: timeout)
            let fields = ["grant_type": "authorization_code", "code": code, "redirect_uri": redirect, "code_verifier": verifier]
            return try await OAuthRequests.tokens(provider, fields, previous: nil, transfer: transfer, now: Date())
        } catch LoopbackError.timedOut {
            throw BackupStoreError.signIn("The sign-in took too long. Try again.")
        } catch LoopbackError.cancelled {
            throw CancellationError()
        } catch LoopbackError.noFreePort {
            throw BackupStoreError.failed("Another app is using the ports FitVault needs for this sign-in. Try again later.")
        }
    }

    static func code(from components: URLComponents, state: String) -> Result<String, any Error>? {
        let items = components.queryItems ?? []
        func value(_ name: String) -> String? {
            items.first { $0.name == name }?.value
        }
        guard value("state") == state else {
            return nil
        }
        if let code = value("code"), !code.isEmpty {
            return .success(code)
        }
        guard value("error") != nil else {
            return nil
        }
        return .failure(BackupStoreError.signIn("The sign-in was refused."))
    }
}

public actor OAuthSession {
    let provider: OAuthProvider
    let account: String
    let secrets: any SecretStore
    let transfer: any HTTPTransfer
    let clock: @Sendable () -> Date
    private var refreshing: Task<OAuthTokens, any Error>?

    public init(provider: OAuthProvider, account: String, secrets: any SecretStore, transfer: any HTTPTransfer = URLSessionTransfer(), clock: @escaping @Sendable () -> Date = { Date() }) {
        self.provider = provider
        self.account = account
        self.secrets = secrets
        self.transfer = transfer
        self.clock = clock
    }

    func stored() throws -> OAuthTokens {
        guard let text = try secrets.read(account), let tokens = try? JSONDecoder().decode(OAuthTokens.self, from: Data(text.utf8)) else {
            throw BackupStoreError.signIn("Sign in to \(provider.name) again.")
        }
        return tokens
    }

    func accessToken(rejected: String? = nil) async throws -> String {
        let tokens = try stored()
        if tokens.accessToken != rejected, tokens.expiresAt.timeIntervalSince(clock()) > 60 {
            return tokens.accessToken
        }
        if let refreshing {
            return try await refreshing.value.accessToken
        }
        let provider = provider
        let transfer = transfer
        let now = clock()
        let task = Task {
            try await OAuthRequests.tokens(provider, ["grant_type": "refresh_token", "refresh_token": tokens.refreshToken], previous: tokens.refreshToken, transfer: transfer, now: now)
        }
        refreshing = task
        defer { refreshing = nil }
        let fresh = try await task.value
        try secrets.write(fresh.encoded, account: account, label: "FitVault \(provider.name) sign-in")
        return fresh.accessToken
    }

    nonisolated func send(_ request: URLRequest, body: HTTPBody = .none, progress: @escaping TransferProgress = { _ in }) async throws -> HTTPReply {
        try await authorized(request) { try await self.transfer.retrying($0, body: body, progress: progress) }
    }

    nonisolated func download(_ request: URLRequest, to file: URL, progress: @escaping TransferProgress) async throws -> HTTPReply {
        try await authorized(request) { try await self.transfer.retryingDownload($0, to: file, progress: progress) }
    }

    private nonisolated func authorized(_ request: URLRequest, _ body: (URLRequest) async throws -> HTTPReply) async throws -> HTTPReply {
        var request = request
        let token = try await accessToken()
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let reply = try await body(request)
        guard reply.status == 401 else {
            return reply
        }
        request.setValue("Bearer \(try await accessToken(rejected: token))", forHTTPHeaderField: "Authorization")
        return try await body(request)
    }
}

extension OAuthSession {
    nonisolated func check(_ reply: HTTPReply, path: String) throws {
        let text = reply.text.lowercased()
        switch reply.status {
        case 200..<300:
            return
        case 401:
            throw BackupStoreError.signIn("Your \(provider.name) sign-in has ended. Sign in again.")
        case 404:
            throw BackupStoreError.notFound(path)
        case 403 where text.contains("storagequotaexceeded") || text.contains("quotalimitreached"), 507:
            throw BackupStoreError.full("Your \(provider.name) is full.")
        case 403 where text.contains("ratelimitexceeded"), 429, 500...:
            throw BackupStoreError.unreachable("\(provider.name) is busy (error \(reply.status)).")
        case 403:
            throw BackupStoreError.refused("\(provider.name) doesn't let FitVault do that. Sign in again.")
        default:
            throw BackupStoreError.failed("\(provider.name) answered with error \(reply.status).")
        }
    }

    nonisolated func request(_ method: String, _ address: String, headers: [String: String] = [:]) throws -> URLRequest {
        guard let url = URL(string: address) else {
            throw BackupStoreError.failed("\(provider.name) isn't set up correctly.")
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        for (name, value) in headers {
            request.setValue(value, forHTTPHeaderField: name)
        }
        return request
    }
}

struct FileSlice {
    static func read(_ file: URL, offset: Int64, count: Int) throws -> Data {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(offset))
        return try handle.read(upToCount: count) ?? Data()
    }

    static func size(_ file: URL) throws -> Int64 {
        (try FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.int64Value ?? 0
    }
}
