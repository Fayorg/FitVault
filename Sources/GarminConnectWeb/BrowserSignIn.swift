import BrowserCallback
import Foundation
import GarminPersonalAPI

final class LoopbackCallback: Sendable {
    private let server = LoopbackServer(title: "Signed in to Garmin Connect") { components in
        ticket(from: components).map { .success($0) }
    }

    func start() async throws -> UInt16 {
        try await server.start()
    }

    func waitForTicket(timeout: TimeInterval) async throws -> String {
        do {
            return try await server.wait(timeout: timeout)
        } catch LoopbackError.timedOut {
            throw ConnectWebError.signInTimedOut
        } catch LoopbackError.cancelled {
            throw ConnectWebError.signInCancelled
        }
    }

    func stop() {
        server.stop()
    }

    static func ticket(fromRequest data: Data) -> String? {
        LoopbackServer.components(ofRequest: data).flatMap(ticket(from:))
    }

    static func ticket(from components: URLComponents) -> String? {
        guard let ticket = components.queryItems?.first(where: { $0.name == "ticket" })?.value else {
            return nil
        }
        return isValidTicket(ticket) ? ticket : nil
    }

    static func isValidTicket(_ ticket: String) -> Bool {
        guard ticket.hasPrefix("ST-"), ticket.count <= 512 else {
            return false
        }
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._")
        return ticket.unicodeScalars.allSatisfy { allowed.contains($0) }
    }
}

public struct BrowserSignIn: Sendable {
    public let configuration: ConnectWebConfiguration
    let transport: any HTTPTransport
    let timing: WebTiming

    public init(configuration: ConnectWebConfiguration = ConnectWebConfiguration(), transport: any HTTPTransport = URLSessionTransport()) {
        self.init(configuration: configuration, transport: transport, timing: .live)
    }

    init(configuration: ConnectWebConfiguration, transport: any HTTPTransport, timing: WebTiming) {
        self.configuration = configuration
        self.transport = transport
        self.timing = timing
    }

    public func run(timeout: TimeInterval = 600, open: @Sendable (URL) async throws -> Void) async throws -> ConnectWebSession {
        let callback = LoopbackCallback()
        defer { callback.stop() }
        let port = try await callback.start()
        let serviceURL = "http://127.0.0.1:\(port)"
        try await open(configuration.signInURL(serviceURL: serviceURL))
        let ticket = try await callback.waitForTicket(timeout: timeout)
        return try await complete(ticket: ticket, serviceURL: serviceURL)
    }

    func complete(ticket: String, serviceURL: String) async throws -> ConnectWebSession {
        let executor = WebExecutor(
            transport: transport,
            minRequestInterval: 0,
            maxRetries: 0,
            baseDelay: configuration.retryBaseDelay,
            timing: timing
        )
        let grant = try await TokenRequests.exchange(ticket: ticket, serviceURL: serviceURL, configuration: configuration, executor: executor)
        guard let refreshToken = grant.refreshToken else {
            throw ConnectWebError.invalidTokenResponse
        }
        var session = ConnectWebSession(
            accessToken: grant.accessToken,
            accessTokenExpiresAt: grant.accessTokenExpiresAt,
            refreshToken: refreshToken,
            refreshTokenExpiresAt: grant.refreshTokenExpiresAt,
            clientID: configuration.clientID,
            signedInAt: timing.now()
        )
        let store = InMemoryConnectWebSessionStore(session: session)
        let client = ConnectWebClient(store: store, configuration: configuration, transport: transport, timing: timing)
        let profile = try await client.profile()
        session = try await client.session()
        session.displayName = profile.displayName
        session.profileID = profile.profileID
        return session
    }
}
