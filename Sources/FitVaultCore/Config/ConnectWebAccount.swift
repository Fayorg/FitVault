import Foundation
import GarminConnectWeb
import GarminPersonalAPI
import Security

public struct KeychainConnectWebSessionStore: ConnectWebSessionStore {
    public static let account = "garmin-connect-web-session"
    public static let label = "FitVault Garmin Connect web session"

    public init() {}

    public func load() async throws -> ConnectWebSession? {
        guard let value = try Keychain.read(account: Self.account), !value.isEmpty else {
            return nil
        }
        return try ConnectWebSession.decode(Data(value.utf8))
    }

    public func save(_ session: ConnectWebSession) async throws {
        let value = String(decoding: try session.encoded(), as: UTF8.self)
        try Keychain.write(value, account: Self.account, label: Self.label, accessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly)
    }

    public func clear() async throws {
        try Keychain.delete(account: Self.account)
    }
}

public struct ConnectWebState: Sendable, Equatable {
    public enum Session: Sendable, Equatable {
        case signedOut
        case signedIn
        case signInRequired
        case coolingDown(until: Date)
        case unreadable(String)
    }

    public static let offReason = "Connect web is off. Turn it on with fitvault connect login or in Settings."

    public var enabled: Bool
    public var session: Session
    public var signedInAt: Date?
    public var accessTokenExpiresAt: Date?
    public var refreshTokenExpiresAt: Date?
    public var displayName: String?

    public init(
        enabled: Bool,
        session: Session,
        signedInAt: Date? = nil,
        accessTokenExpiresAt: Date? = nil,
        refreshTokenExpiresAt: Date? = nil,
        displayName: String? = nil
    ) {
        self.enabled = enabled
        self.session = session
        self.signedInAt = signedInAt
        self.accessTokenExpiresAt = accessTokenExpiresAt
        self.refreshTokenExpiresAt = refreshTokenExpiresAt
        self.displayName = displayName
    }

    public var hasSession: Bool {
        switch session {
        case .signedOut, .unreadable:
            return false
        case .signedIn, .signInRequired, .coolingDown:
            return true
        }
    }

    public var syncUnavailableReason: String? {
        guard enabled else {
            return Self.offReason
        }
        switch session {
        case .signedIn:
            return nil
        case .signedOut:
            return "Sign in to Garmin Connect to sync this (fitvault connect login or Settings)."
        case .signInRequired:
            return "Garmin Connect needs you to sign in again (fitvault connect login or Settings)."
        case .coolingDown(let until):
            return "Garmin asked FitVault to slow down. Connect web resumes after \(until.formatted(date: .abbreviated, time: .shortened))."
        case .unreadable(let message):
            return "The Connect web session could not be read: \(message)"
        }
    }

    public func refreshExpiresSoon(now: Date = Date(), within interval: TimeInterval = 7 * 86_400) -> Bool {
        guard session == .signedIn, let refreshTokenExpiresAt else {
            return false
        }
        return refreshTokenExpiresAt.timeIntervalSince(now) < interval
    }
}

public struct ConnectWebSignInResult: Sendable, Equatable {
    public let accountChecked: Bool
    public let session: ConnectWebSession
}

public struct ConnectWebTestResult: Sendable, Equatable {
    public let day: CalendarDate
    public let buckets: Int
    public let steps: Int
    public let dailySummarySteps: Int?
    public var sleepRecorded = false
    public var sleepSegments = 0

    public var isPlaceholder: Bool {
        buckets > 0 && steps == 0
    }
}

public struct ConnectWebAccount: Sendable {
    public let vault: Vault

    public init(vault: Vault) {
        self.vault = vault
    }

    public func state(settings: Settings, now: Date = Date()) async -> ConnectWebState {
        let session: ConnectWebSession?
        do {
            session = try await vault.connectWebStore.load()
        } catch {
            return ConnectWebState(enabled: settings.connectWebEnabled, session: .unreadable(Self.describe(error)))
        }
        guard let session else {
            return ConnectWebState(enabled: settings.connectWebEnabled, session: .signedOut)
        }
        let status: ConnectWebState.Session
        if session.signInRequiredAt != nil {
            status = .signInRequired
        } else if let refreshExpiry = session.refreshTokenExpiresAt, refreshExpiry <= now {
            status = .signInRequired
        } else if let cooldown = session.cooldownUntil, cooldown > now {
            status = .coolingDown(until: cooldown)
        } else {
            status = .signedIn
        }
        return ConnectWebState(
            enabled: settings.connectWebEnabled,
            session: status,
            signedInAt: session.signedInAt,
            accessTokenExpiresAt: session.accessTokenExpiresAt,
            refreshTokenExpiresAt: session.refreshTokenExpiresAt,
            displayName: session.displayName
        )
    }

    public func restoreProgress(settings: Settings, now: Date = Date()) -> RestoreProgress? {
        guard let start = settings.historyStart, FileManager.default.fileExists(atPath: vault.paths.database.path),
              let reader = try? vault.openReadOnlyDatabase()
        else {
            return nil
        }
        return try? reader.read { try ArchiveRestore.progress($0, start: start, today: .today(), now: now) }
    }

    public func setRestoreArchived(_ enabled: Bool) throws {
        var settings = try vault.loadSettings()
        settings.connectWebRestoreArchived = enabled
        try vault.save(settings)
    }

    public func signIn(timeout: TimeInterval = 600, open: @Sendable (URL) async throws -> Void) async throws -> ConnectWebSignInResult {
        try vault.paths.prepare()
        let lock = try SyncLock(url: vault.paths.syncLock)
        defer { withExtendedLifetime(lock) {} }
        let signIn = BrowserSignIn(transport: vault.connectWebTransport)
        let session: ConnectWebSession
        do {
            session = try await signIn.run(timeout: timeout, open: open)
        } catch ConnectWebError.signInCancelled {
            throw CancellationError()
        }
        return try await accept(session, expectedDisplayName: vault.personalAPIDisplayName())
    }

    func accept(_ session: ConnectWebSession, expectedDisplayName: String?) async throws -> ConnectWebSignInResult {
        var checked = false
        if let expected = expectedDisplayName?.trimmingCharacters(in: .whitespacesAndNewlines), !expected.isEmpty {
            guard let actual = session.displayName, actual.caseInsensitiveCompare(expected) == .orderedSame else {
                throw ConnectWebError.accountMismatch
            }
            checked = true
        }
        try await vault.connectWebStore.save(session)
        var settings = try vault.loadSettings()
        settings.connectWebEnabled = true
        try vault.save(settings)
        return ConnectWebSignInResult(accountChecked: checked, session: session)
    }

    public func signOut() async throws {
        try vault.paths.prepare()
        let lock = try SyncLock(url: vault.paths.syncLock)
        defer { withExtendedLifetime(lock) {} }
        try await vault.connectWebStore.clear()
        var settings = try vault.loadSettings()
        settings.connectWebEnabled = false
        try vault.save(settings)
    }

    public func setEnabled(_ enabled: Bool) async throws {
        var settings = try vault.loadSettings()
        if enabled, !(await state(settings: settings).hasSession) {
            throw ConnectWebError.notSignedIn
        }
        settings.connectWebEnabled = enabled
        try vault.save(settings)
    }

    public func test(day: CalendarDate) async throws -> ConnectWebTestResult {
        try vault.paths.prepare()
        let lock = try SyncLock(url: vault.paths.syncLock)
        defer { withExtendedLifetime(lock) {} }
        let settings = try vault.loadSettings()
        let client = vault.makeConnectWebClient(settings: settings)
        let response = try await client.sendRaw(ConnectWebEndpoints.dailySummaryChart(on: day))
        let entries = (try? JSONValue(data: response.data))?.arrayValue ?? []
        let steps = entries.reduce(0) { $0 + Int($1.number("steps") ?? 0) }
        var result = ConnectWebTestResult(day: day, buckets: entries.count, steps: steps, dailySummarySteps: vault.dailySteps(on: day))
        let sleep = (try? JSONValue(data: try await client.sendRaw(ConnectWebEndpoints.dailySleepData(on: day)).data)) ?? .null
        result.sleepRecorded = (sleep.number("dailySleepDTO", "sleepTimeSeconds") ?? 0) > 0
        result.sleepSegments = sleep["sleepLevels"]?.arrayValue?.count ?? 0
        return result
    }

    static func describe(_ error: any Error) -> String {
        if let error = error as? LocalizedError, let description = error.errorDescription {
            return description
        }
        return String(describing: error)
    }
}
