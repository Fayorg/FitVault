import Foundation

public struct ConnectWebSession: Codable, Sendable, Hashable, CustomStringConvertible, CustomDebugStringConvertible {
    public var accessToken: String
    public var accessTokenExpiresAt: Date
    public var refreshToken: String
    public var refreshTokenExpiresAt: Date?
    public var clientID: String
    public var displayName: String?
    public var profileID: Int?
    public var signedInAt: Date
    public var cooldownUntil: Date?
    public var signInRequiredAt: Date?

    public init(
        accessToken: String,
        accessTokenExpiresAt: Date,
        refreshToken: String,
        refreshTokenExpiresAt: Date?,
        clientID: String,
        displayName: String? = nil,
        profileID: Int? = nil,
        signedInAt: Date,
        cooldownUntil: Date? = nil,
        signInRequiredAt: Date? = nil
    ) {
        self.accessToken = accessToken
        self.accessTokenExpiresAt = accessTokenExpiresAt
        self.refreshToken = refreshToken
        self.refreshTokenExpiresAt = refreshTokenExpiresAt
        self.clientID = clientID
        self.displayName = displayName
        self.profileID = profileID
        self.signedInAt = signedInAt
        self.cooldownUntil = cooldownUntil
        self.signInRequiredAt = signInRequiredAt
    }

    public var description: String {
        let formatter = ISO8601DateFormatter()
        let refresh = refreshTokenExpiresAt.map { formatter.string(from: $0) } ?? "unknown"
        return "ConnectWebSession(accessTokenExpiresAt: \(formatter.string(from: accessTokenExpiresAt)), refreshTokenExpiresAt: \(refresh))"
    }

    public var debugDescription: String {
        description
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }

    public static func decode(_ data: Data) throws -> ConnectWebSession {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(ConnectWebSession.self, from: data)
    }
}

public protocol ConnectWebSessionStore: Sendable {
    func load() async throws -> ConnectWebSession?
    func save(_ session: ConnectWebSession) async throws
    func clear() async throws
}

public actor InMemoryConnectWebSessionStore: ConnectWebSessionStore {
    private var session: ConnectWebSession?

    public init(session: ConnectWebSession? = nil) {
        self.session = session
    }

    public func load() async throws -> ConnectWebSession? {
        session
    }

    public func save(_ session: ConnectWebSession) async throws {
        self.session = session
    }

    public func clear() async throws {
        session = nil
    }
}
