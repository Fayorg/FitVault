import Foundation
import GarminPersonalAPI
import Network

final class LoopbackCallback: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "ch.eliebaier.fitvault.connect-web.callback")
    private var readyContinuation: CheckedContinuation<UInt16, any Error>?
    private var ticketContinuation: CheckedContinuation<String, any Error>?
    private var ticket: String?
    private var failure: (any Error)?
    private var stopped = false

    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        parameters.acceptLocalOnly = true
        listener = try NWListener(using: parameters)
    }

    func start() async throws -> UInt16 {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<UInt16, any Error>) in
            queue.async {
                self.readyContinuation = continuation
                self.listener.stateUpdateHandler = { state in
                    self.stateChanged(state)
                }
                self.listener.newConnectionHandler = { connection in
                    self.handle(connection)
                }
                self.listener.start(queue: self.queue)
            }
        }
    }

    private func stateChanged(_ state: NWListener.State) {
        switch state {
        case .ready:
            if let continuation = readyContinuation, let port = listener.port {
                readyContinuation = nil
                continuation.resume(returning: port.rawValue)
            }
        case .failed(let error):
            if let continuation = readyContinuation {
                readyContinuation = nil
                continuation.resume(throwing: error)
            }
            finish(.failure(error))
        default:
            break
        }
    }

    private func handle(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, _, _ in
            guard let self else {
                connection.cancel()
                return
            }
            let ticket = data.flatMap(Self.ticket(fromRequest:))
            let body = ticket == nil ? Self.emptyPage : Self.signedInPage
            let response = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nCache-Control: no-store\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n" + body
            connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
            if let ticket {
                self.finish(.success(ticket))
            }
        }
    }

    private func finish(_ result: Result<String, any Error>) {
        guard ticket == nil, failure == nil else {
            return
        }
        switch result {
        case .success(let value):
            ticket = value
        case .failure(let error):
            failure = error
        }
        if let continuation = ticketContinuation {
            ticketContinuation = nil
            continuation.resume(with: result)
        }
    }

    func waitForTicket(timeout: TimeInterval) async throws -> String {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String, any Error>) in
                queue.async {
                    if let ticket = self.ticket {
                        continuation.resume(returning: ticket)
                    } else if let failure = self.failure {
                        continuation.resume(throwing: failure)
                    } else {
                        self.ticketContinuation = continuation
                        self.queue.asyncAfter(deadline: .now() + timeout) {
                            self.finish(.failure(ConnectWebError.signInTimedOut))
                        }
                    }
                }
            }
        } onCancel: {
            queue.async {
                self.finish(.failure(ConnectWebError.signInCancelled))
            }
        }
    }

    func stop() {
        queue.async {
            guard !self.stopped else { return }
            self.stopped = true
            self.listener.newConnectionHandler = nil
            self.listener.stateUpdateHandler = nil
            self.listener.cancel()
            self.finish(.failure(ConnectWebError.signInCancelled))
        }
    }

    static func ticket(fromRequest data: Data) -> String? {
        guard let text = String(data: data, encoding: .utf8),
              let line = text.components(separatedBy: "\r\n").first
        else {
            return nil
        }
        let parts = line.split(separator: " ")
        guard parts.count >= 2, parts[0] == "GET",
              let components = URLComponents(string: "http://127.0.0.1" + parts[1]),
              let ticket = components.queryItems?.first(where: { $0.name == "ticket" })?.value
        else {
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

    static let signedInPage = """
    <!doctype html><html><head><meta charset="utf-8"><title>FitVault</title></head>\
    <body style="font-family:-apple-system,sans-serif;margin:3em;color:#222">\
    <h1>Signed in to Garmin Connect</h1><p>You can close this tab and go back to FitVault.</p></body></html>
    """

    static let emptyPage = "<!doctype html><html><head><meta charset=\"utf-8\"><title>FitVault</title></head><body></body></html>"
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
        let callback = try LoopbackCallback()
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
