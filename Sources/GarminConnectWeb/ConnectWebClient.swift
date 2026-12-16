import Foundation
import GarminPersonalAPI
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

actor SessionManager {
    let store: any ConnectWebSessionStore
    let now: @Sendable () -> Date
    let margin: TimeInterval
    let refresher: @Sendable (ConnectWebSession) async throws -> ConnectWebSession
    private var cached: ConnectWebSession?
    private var loaded = false
    private var refreshing: Task<ConnectWebSession, any Error>?

    init(
        store: any ConnectWebSessionStore,
        now: @escaping @Sendable () -> Date,
        margin: TimeInterval,
        refresher: @escaping @Sendable (ConnectWebSession) async throws -> ConnectWebSession
    ) {
        self.store = store
        self.now = now
        self.margin = margin
        self.refresher = refresher
    }

    func current() async throws -> ConnectWebSession {
        if !loaded {
            cached = try await store.load()
            loaded = true
        }
        guard let cached else {
            throw ConnectWebError.notSignedIn
        }
        return cached
    }

    func valid(forceRefresh: Bool) async throws -> ConnectWebSession {
        let session = try await current()
        if session.signInRequiredAt != nil {
            throw ConnectWebError.signInRequired
        }
        if let until = session.cooldownUntil, until > now() {
            throw ConnectWebError.coolingDown(until: until)
        }
        guard forceRefresh || session.accessTokenExpiresAt.timeIntervalSince(now()) < margin else {
            return session
        }
        if let refreshing {
            return try await refreshing.value
        }
        let refresher = refresher
        let task = Task { try await refresher(session) }
        refreshing = task
        defer { refreshing = nil }
        do {
            let fresh = try await task.value
            try await store.save(fresh)
            cached = fresh
            return fresh
        } catch ConnectWebError.signInRequired {
            var expired = session
            expired.signInRequiredAt = now()
            try? await store.save(expired)
            cached = expired
            throw ConnectWebError.signInRequired
        }
    }

    func update(_ change: @Sendable (inout ConnectWebSession) -> Void) async throws {
        var session = try await current()
        change(&session)
        try await store.save(session)
        cached = session
    }
}

public final class ConnectWebClient: Sendable {
    public let configuration: ConnectWebConfiguration
    let executor: WebExecutor
    let sessions: SessionManager
    let timing: WebTiming

    public convenience init(
        store: any ConnectWebSessionStore,
        configuration: ConnectWebConfiguration = ConnectWebConfiguration(),
        transport: any HTTPTransport = URLSessionTransport()
    ) {
        self.init(store: store, configuration: configuration, transport: transport, timing: .live)
    }

    init(store: any ConnectWebSessionStore, configuration: ConnectWebConfiguration, transport: any HTTPTransport, timing: WebTiming) {
        let executor = WebExecutor(
            transport: transport,
            minRequestInterval: configuration.minRequestInterval,
            maxRetries: configuration.maxRetries,
            baseDelay: configuration.retryBaseDelay,
            timing: timing
        )
        self.configuration = configuration
        self.executor = executor
        self.timing = timing
        self.sessions = SessionManager(store: store, now: timing.now, margin: configuration.refreshMargin) { session in
            let grant = try await TokenRequests.refresh(session.refreshToken, clientID: session.clientID, configuration: configuration, executor: executor)
            var fresh = session
            fresh.accessToken = grant.accessToken
            fresh.accessTokenExpiresAt = grant.accessTokenExpiresAt
            fresh.refreshToken = grant.refreshToken ?? session.refreshToken
            fresh.refreshTokenExpiresAt = grant.refreshTokenExpiresAt ?? session.refreshTokenExpiresAt
            return fresh
        }
    }

    public func session() async throws -> ConnectWebSession {
        try await sessions.current()
    }

    @discardableResult
    public func refreshNow() async throws -> ConnectWebSession {
        try await sessions.valid(forceRefresh: true)
    }

    public func sendRaw<Response: Sendable>(_ endpoint: Endpoint<Response>) async throws -> RawResponse {
        try await send(endpoint, method: "GET")
    }

    public func requestRestore(on date: CalendarDate) async throws -> ConnectWebRestoreStatus {
        let raw = try await send(ConnectWebEndpoints.requestRestore(on: date), method: "POST")
        return ConnectWebRestoreStatus((try? JSONValue(data: raw.data))?["status"]?.stringValue)
    }

    func send<Response: Sendable>(_ endpoint: Endpoint<Response>, method: String) async throws -> RawResponse {
        var refreshedAfterUnauthorized = false
        while true {
            let session = try await sessions.valid(forceRefresh: false)
            let url = try makeURL(endpoint)
            var request = URLRequest(url: url)
            request.httpMethod = method
            if method != "GET" {
                request.httpBody = Data()
            }
            request.timeoutInterval = configuration.timeout
            for (key, value) in ConnectWebConfiguration.nativeHeaders {
                request.setValue(value, forHTTPHeaderField: key)
            }
            request.setValue("Bearer \(session.accessToken)", forHTTPHeaderField: "Authorization")
            request.setValue(endpoint.accept, forHTTPHeaderField: "Accept")

            let response = try await executor.perform(request)
            switch response.status {
            case 200..<300:
                if response.looksLikeHTML, !endpoint.accept.contains("html") {
                    throw ConnectWebError.blocked(status: response.status)
                }
                return RawResponse(url: url, status: response.status, headers: response.headers, data: response.data, fetchedAt: timing.now())
            case 401:
                if refreshedAfterUnauthorized {
                    throw ConnectWebError.signInRequired
                }
                refreshedAfterUnauthorized = true
                _ = try await sessions.valid(forceRefresh: true)
            case 429, 427:
                let until = timing.now().addingTimeInterval(configuration.rateLimitCooldown)
                try? await sessions.update { $0.cooldownUntil = until }
                throw ConnectWebError.rateLimited
            default:
                if response.looksLikeHTML {
                    throw ConnectWebError.blocked(status: response.status)
                }
                throw GarminAPIError.http(status: response.status, body: response.truncatedBody)
            }
        }
    }

    func makeURL<Response>(_ endpoint: Endpoint<Response>) throws -> URL {
        guard var components = URLComponents(url: configuration.apiBaseURL, resolvingAgainstBaseURL: false) else {
            throw GarminAPIError.transport(underlying: URLError(.badURL))
        }
        components.path = endpoint.path.hasPrefix("/") ? endpoint.path : "/" + endpoint.path
        components.queryItems = endpoint.query.isEmpty ? nil : endpoint.query
        guard let url = components.url else {
            throw GarminAPIError.transport(underlying: URLError(.badURL))
        }
        return url
    }

    public func profile() async throws -> ConnectWebProfile {
        let raw = try await sendRaw(ConnectWebEndpoints.socialProfile)
        guard let json = try? JSONValue(data: raw.data), json.objectValue != nil else {
            throw ConnectWebError.unexpectedResponse(status: raw.status)
        }
        return ConnectWebProfile(displayName: json["displayName"]?.stringValue, profileID: json["profileId"]?.intValue)
    }
}

public enum ConnectWebRestoreStatus: Sendable, Hashable {
    case submitted
    case complete
    case noFiles
    case denied
    case other(String)

    public init(_ value: String?) {
        switch value?.uppercased() {
        case "SUBMITTED": self = .submitted
        case "COMPLETE": self = .complete
        case "NO_FILES_FOUND": self = .noFiles
        case "DENIED": self = .denied
        default: self = .other(value ?? "")
        }
    }

    public var garminValue: String {
        switch self {
        case .submitted: return "SUBMITTED"
        case .complete: return "COMPLETE"
        case .noFiles: return "NO_FILES_FOUND"
        case .denied: return "DENIED"
        case .other(let value): return value
        }
    }
}

public struct ConnectWebProfile: Sendable, Hashable {
    public let displayName: String?
    public let profileID: Int?
}

public enum ConnectWebEndpoints {
    public static var socialProfile: Endpoint<JSONValue> {
        Endpoint(path: "/userprofile-service/socialProfile")
    }

    public static func dailySummaryChart(on date: CalendarDate) -> Endpoint<JSONValue> {
        Endpoint(path: "/wellness-service/wellness/dailySummaryChart", query: [URLQueryItem(name: "date", value: date.description)])
    }

    public static func dailySleepData(on date: CalendarDate) -> Endpoint<JSONValue> {
        Endpoint(path: "/sleep-service/sleep/dailySleepData", query: [
            URLQueryItem(name: "date", value: date.description),
            URLQueryItem(name: "nonSleepBufferMinutes", value: "60"),
        ])
    }

    public static func requestRestore(on date: CalendarDate) -> Endpoint<JSONValue> {
        Endpoint(path: "/wellness-service/wellness/epoch/request/\(date)")
    }
}
