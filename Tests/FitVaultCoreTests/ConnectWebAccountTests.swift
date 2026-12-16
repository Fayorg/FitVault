import Foundation
import GarminConnectWeb
import GarminPersonalAPI
import Testing
@testable import FitVaultCore

final class WebTransportStub: HTTPTransport {
    let requests = Locked<[URLRequest]>([])
    let handler: @Sendable (URLRequest) throws -> (Int, Data)

    init(handler: @escaping @Sendable (URLRequest) throws -> (Int, Data)) {
        self.handler = handler
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        requests.withValue { $0.append(request) }
        let (status, body) = try handler(request)
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
        return (body, response)
    }
}

struct UnreadableStore: ConnectWebSessionStore {
    struct Failure: Error {}

    func load() async throws -> ConnectWebSession? {
        throw Failure()
    }

    func save(_ session: ConnectWebSession) async throws {}

    func clear() async throws {}
}

final class CountingStore: ConnectWebSessionStore {
    let loads = Locked(0)

    func load() async throws -> ConnectWebSession? {
        loads.withValue { $0 += 1 }
        return nil
    }

    func save(_ session: ConnectWebSession) async throws {}

    func clear() async throws {}
}

@Suite("Connect web account")
struct ConnectWebAccountTests {
    static let now = Date(timeIntervalSince1970: 1_800_000_000)

    static func session(displayName: String? = "a1b2c3d4-0000-4000-8000-000000000001") -> ConnectWebSession {
        ConnectWebSession(
            accessToken: "access",
            accessTokenExpiresAt: now.addingTimeInterval(20 * 3600),
            refreshToken: "refresh",
            refreshTokenExpiresAt: now.addingTimeInterval(30 * 86_400),
            clientID: ConnectWebConfiguration.defaultClientID,
            displayName: displayName,
            profileID: 1,
            signedInAt: now
        )
    }

    static func vault(_ test: TestVault, session: ConnectWebSession?, transport: (any HTTPTransport)? = nil) -> (Vault, InMemoryConnectWebSessionStore) {
        let store = InMemoryConnectWebSessionStore(session: session)
        let transport = transport ?? WebTransportStub { _ in (500, Data()) }
        return (Vault(paths: test.paths, connectWebStore: store, connectWebTransport: transport), store)
    }

    @Test("The session state follows the stored session")
    func states() async throws {
        let test = try TestVault()
        var settings = Settings()
        settings.connectWebEnabled = true

        var session = Self.session()
        let (vault, store) = Self.vault(test, session: nil)
        let account = ConnectWebAccount(vault: vault)
        #expect(await account.state(settings: settings, now: Self.now).session == .signedOut)

        try await store.save(session)
        let signedIn = await account.state(settings: settings, now: Self.now)
        #expect(signedIn.session == .signedIn)
        #expect(signedIn.syncUnavailableReason == nil)
        #expect(!signedIn.refreshExpiresSoon(now: Self.now))
        #expect(signedIn.refreshExpiresSoon(now: Self.now.addingTimeInterval(25 * 86_400)))

        session.cooldownUntil = Self.now.addingTimeInterval(3600)
        try await store.save(session)
        #expect(await account.state(settings: settings, now: Self.now).session == .coolingDown(until: Self.now.addingTimeInterval(3600)))
        #expect(await account.state(settings: settings, now: Self.now.addingTimeInterval(7200)).session == .signedIn)

        session.cooldownUntil = nil
        session.signInRequiredAt = Self.now
        try await store.save(session)
        #expect(await account.state(settings: settings, now: Self.now).session == .signInRequired)

        session.signInRequiredAt = nil
        try await store.save(session)
        #expect(await account.state(settings: settings, now: Self.now.addingTimeInterval(31 * 86_400)).session == .signInRequired)

        settings.connectWebEnabled = false
        let off = await account.state(settings: settings, now: Self.now)
        #expect(off.session == .signedIn)
        #expect(off.syncUnavailableReason == ConnectWebState.offReason)

        let unreadable = await ConnectWebAccount(vault: Vault(paths: test.paths, connectWebStore: UnreadableStore())).state(settings: settings)
        #expect(!unreadable.hasSession)
    }

    @Test("Sync sources leave the Keychain alone while Connect web is off")
    func sourcesWhenOff() async throws {
        let test = try TestVault()
        let store = CountingStore()
        let vault = Vault(paths: test.paths, connectWebStore: store)
        let sources = await vault.makeSources(settings: Settings())

        #expect(sources.sources[.personalAPI] != nil)
        #expect(sources.sources[.connectWeb] == nil)
        #expect(sources.unavailable[.connectWeb] == ConnectWebState.offReason)
        #expect(store.loads.current == 0)
    }

    @Test("Sync sources include Connect web only with a usable session")
    func sourcesWhenOn() async throws {
        let test = try TestVault()
        var settings = Settings()
        settings.connectWebEnabled = true

        let (signedOut, _) = Self.vault(test, session: nil)
        let none = await signedOut.makeSources(settings: settings, now: Self.now)
        #expect(none.sources[.connectWeb] == nil)
        #expect(none.unavailable[.connectWeb]?.contains("Sign in") == true)

        var cooling = Self.session()
        cooling.cooldownUntil = Self.now.addingTimeInterval(3600)
        let (coolingVault, _) = Self.vault(test, session: cooling)
        let paused = await coolingVault.makeSources(settings: settings, now: Self.now)
        #expect(paused.sources[.connectWeb] == nil)
        #expect(paused.unavailable[.connectWeb]?.contains("slow down") == true)

        let (signedIn, _) = Self.vault(test, session: Self.session())
        let both = await signedIn.makeSources(settings: settings, now: Self.now)
        #expect(both.sources[.connectWeb] is ConnectWebClient)
        #expect(both.unavailable.isEmpty)
    }

    @Test("A sign-in for a different Garmin account is refused and nothing is stored")
    func accountMismatch() async throws {
        let test = try TestVault()
        let (vault, store) = Self.vault(test, session: nil)
        let account = ConnectWebAccount(vault: vault)

        await #expect(throws: ConnectWebError.accountMismatch) {
            try await account.accept(Self.session(), expectedDisplayName: "a1b2c3d4-0000-4000-8000-000000000099")
        }
        await #expect(throws: ConnectWebError.accountMismatch) {
            try await account.accept(Self.session(displayName: nil), expectedDisplayName: "a1b2c3d4-0000-4000-8000-000000000001")
        }
        #expect(try await store.load() == nil)
        #expect(try !vault.loadSettings().connectWebEnabled)
    }

    @Test("A matching sign-in is stored and turns Connect web on")
    func accountMatch() async throws {
        let test = try TestVault()
        let (vault, store) = Self.vault(test, session: nil)
        let account = ConnectWebAccount(vault: vault)

        let result = try await account.accept(Self.session(), expectedDisplayName: "A1B2C3D4-0000-4000-8000-000000000001")
        #expect(result.accountChecked)
        #expect(try await store.load() == Self.session())
        #expect(try vault.loadSettings().connectWebEnabled)

        let unchecked = try await account.accept(Self.session(), expectedDisplayName: nil)
        #expect(!unchecked.accountChecked)
    }

    @Test("Signing out removes the session and turns Connect web off")
    func signOut() async throws {
        let test = try TestVault()
        let (vault, store) = Self.vault(test, session: Self.session())
        let account = ConnectWebAccount(vault: vault)
        try await account.setEnabled(true)
        #expect(try vault.loadSettings().connectWebEnabled)

        try await account.signOut()
        #expect(try await store.load() == nil)
        #expect(try !vault.loadSettings().connectWebEnabled)
        await #expect(throws: ConnectWebError.notSignedIn) {
            try await account.setEnabled(true)
        }
    }

    @Test("A test fetch reads one day without writing to the vault")
    func testFetch() async throws {
        let test = try TestVault()
        let chart = try stepsChart(CalendarDate("2026-12-13")!, total: 12_345).data()
        let sleep = try sleepData(CalendarDate("2026-12-13")!, stages: typicalNight).data()
        let transport = WebTransportStub { request in
            switch request.url?.path {
            case "/wellness-service/wellness/dailySummaryChart": return (200, chart)
            case "/sleep-service/sleep/dailySleepData": return (200, sleep)
            default: return (404, Data())
            }
        }
        var session = Self.session()
        session.accessTokenExpiresAt = Date().addingTimeInterval(20 * 3600)
        session.refreshTokenExpiresAt = Date().addingTimeInterval(30 * 86_400)
        let (vault, _) = Self.vault(test, session: session, transport: transport)

        let result = try await ConnectWebAccount(vault: vault).test(day: CalendarDate("2026-12-13")!)
        #expect(result.buckets == 96)
        #expect(result.steps == 12_345)
        #expect(result.dailySummarySteps == nil)
        #expect(!result.isPlaceholder)
        #expect(result.sleepRecorded)
        #expect(result.sleepSegments == typicalNight.count)
        #expect(transport.requests.current.count == 2)
        #expect(transport.requests.current.first?.url?.query == "date=2026-12-13")
        #expect(transport.requests.current.last?.url?.query == "date=2026-12-13&nonSleepBufferMinutes=60")
        #expect(!FileManager.default.fileExists(atPath: test.paths.database.path))
    }
}
