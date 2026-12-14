import Foundation
import GarminPersonalAPI
import Testing
@testable import GarminConnectWeb

@Suite("Connect web client")
struct ConnectWebClientTests {
    func client(_ transport: StubTransport, session: ConnectWebSession?, clock: Box<Date> = Box(testStart), sleeps: Box<[TimeInterval]> = Box([])) -> (ConnectWebClient, InMemoryConnectWebSessionStore) {
        let store = InMemoryConnectWebSessionStore(session: session)
        let client = ConnectWebClient(store: store, configuration: testConfiguration(), transport: transport, timing: testTiming(clock, sleeps: sleeps))
        return (client, store)
    }

    @Test("Data calls are GETs with the bearer token and the native app headers")
    func dataCallHeaders() async throws {
        let transport = StubTransport { _ in .json("[]") }
        let (client, _) = client(transport, session: session(expiresIn: 86400))
        let raw = try await client.sendRaw(ConnectWebEndpoints.dailySummaryChart(on: CalendarDate("2026-12-13")!))

        #expect(raw.status == 200)
        let request = try #require(transport.recorded.first)
        #expect(request.httpMethod == "GET")
        #expect(request.url?.absoluteString == "https://connectapi.garmin.com/wellness-service/wellness/dailySummaryChart?date=2026-12-13")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer access-1")
        #expect(request.value(forHTTPHeaderField: "User-Agent") == "GCM-Android-5.23")
        #expect(request.value(forHTTPHeaderField: "X-Garmin-Client-Platform") == "Android")
        #expect(request.value(forHTTPHeaderField: "Accept") == "application/json")
    }

    @Test("Restore requests are POSTs for one day and report Garmin's status", arguments: [
        ("SUBMITTED", ConnectWebRestoreStatus.submitted),
        ("COMPLETE", .complete),
        ("NO_FILES_FOUND", .noFiles),
        ("DENIED", .denied),
        ("QUEUED", .other("QUEUED")),
    ])
    func restoreRequest(reply: String, expected: ConnectWebRestoreStatus) async throws {
        let transport = StubTransport { _ in .json("{\"status\": \"\(reply)\"}") }
        let (client, _) = client(transport, session: session(expiresIn: 86400))
        let status = try await client.requestRestore(on: CalendarDate("2025-07-15")!)

        #expect(status == expected)
        let request = try #require(transport.recorded.first)
        #expect(request.httpMethod == "POST")
        #expect(request.url?.absoluteString == "https://connectapi.garmin.com/wellness-service/wellness/epoch/request/2025-07-15")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer access-1")
        #expect(transport.recorded.count == 1)
    }

    @Test("Without a session the client refuses to call Garmin")
    func notSignedIn() async throws {
        let transport = StubTransport { _ in .json("[]") }
        let (client, _) = client(transport, session: nil)
        await #expect(throws: ConnectWebError.notSignedIn) {
            _ = try await client.sendRaw(ConnectWebEndpoints.socialProfile)
        }
        #expect(transport.recorded.isEmpty)
    }

    @Test("An access token close to expiry is refreshed first and the rotated refresh token is saved")
    func refreshBeforeExpiry() async throws {
        let transport = StubTransport { request in
            if request.url?.path == tokenPath {
                return tokenJSON(access: "access-2", refresh: "refresh-2")
            }
            return .json("[]")
        }
        let (client, store) = client(transport, session: session(expiresIn: 600))
        _ = try await client.sendRaw(ConnectWebEndpoints.dailySummaryChart(on: CalendarDate("2026-12-13")!))

        let refresh = try #require(transport.recorded(path: tokenPath).first)
        #expect(refresh.httpMethod == "POST")
        #expect(refresh.url?.host == "diauth.garmin.com")
        #expect(refresh.formFields == ["grant_type": "refresh_token", "client_id": ConnectWebConfiguration.defaultClientID, "refresh_token": "refresh-1"])
        let basic = "Basic " + Data("\(ConnectWebConfiguration.defaultClientID):".utf8).base64EncodedString()
        #expect(refresh.value(forHTTPHeaderField: "Authorization") == basic)
        #expect(transport.recorded(path: chartPath).first?.value(forHTTPHeaderField: "Authorization") == "Bearer access-2")
        let saved = try #require(try await store.load())
        #expect(saved.accessToken == "access-2")
        #expect(saved.refreshToken == "refresh-2")
        #expect(saved.accessTokenExpiresAt == testStart.addingTimeInterval(86400))
        #expect(saved.refreshTokenExpiresAt == testStart.addingTimeInterval(2591999))
        #expect(saved.displayName == "runner")
    }

    @Test("A refresh without a new refresh token keeps the old one")
    func refreshKeepsToken() async throws {
        let transport = StubTransport { request in
            request.url?.path == tokenPath ? tokenJSON(access: "access-2", refresh: nil) : .json("[]")
        }
        let (client, store) = client(transport, session: session(expiresIn: 60))
        _ = try await client.sendRaw(ConnectWebEndpoints.socialProfile)
        let saved = try #require(try await store.load())
        #expect(saved.refreshToken == "refresh-1")
        #expect(saved.accessToken == "access-2")
    }

    @Test("A 401 refreshes once and retries; a second 401 means signing in again")
    func unauthorizedRefreshes() async throws {
        let calls = Box(0)
        let transport = StubTransport { request in
            if request.url?.path == tokenPath {
                return tokenJSON(access: "access-2", refresh: "refresh-2")
            }
            let count = calls.with { $0 += 1; return $0 }
            return count == 1 ? .json("{}", status: 401) : .json("[]")
        }
        let (client, _) = client(transport, session: session(expiresIn: 86400))
        let raw = try await client.sendRaw(ConnectWebEndpoints.socialProfile)
        #expect(raw.status == 200)
        #expect(transport.recorded(path: tokenPath).count == 1)

        let always = StubTransport { request in
            request.url?.path == tokenPath ? tokenJSON(access: "access-3", refresh: "refresh-3") : .json("{}", status: 401)
        }
        let (second, _) = self.client(always, session: session(expiresIn: 86400))
        await #expect(throws: ConnectWebError.signInRequired) {
            _ = try await second.sendRaw(ConnectWebEndpoints.socialProfile)
        }
    }

    @Test("A rejected refresh marks the session as needing a new sign-in")
    func rejectedRefresh() async throws {
        let transport = StubTransport { request in
            request.url?.path == tokenPath ? .json("{\"error\":\"invalid_grant\"}", status: 400) : .json("[]")
        }
        let (client, store) = client(transport, session: session(expiresIn: 60))
        await #expect(throws: ConnectWebError.signInRequired) {
            _ = try await client.sendRaw(ConnectWebEndpoints.socialProfile)
        }
        let saved = try #require(try await store.load())
        #expect(saved.signInRequiredAt != nil)
        await #expect(throws: ConnectWebError.signInRequired) {
            _ = try await client.sendRaw(ConnectWebEndpoints.socialProfile)
        }
        #expect(transport.recorded(path: tokenPath).count == 1)
        #expect(transport.recorded(path: profilePath).isEmpty)
    }

    @Test("429 and 427 stop at once, without retrying, and start a cooldown")
    func rateLimitCooldown() async throws {
        for status in [429, 427] {
            let clock = Box(testStart)
            let transport = StubTransport { _ in .json("{}", status: status) }
            let (client, store) = client(transport, session: session(expiresIn: 86400), clock: clock)
            await #expect(throws: ConnectWebError.rateLimited) {
                _ = try await client.sendRaw(ConnectWebEndpoints.socialProfile)
            }
            #expect(transport.recorded.count == 1)
            let saved = try #require(try await store.load())
            #expect(saved.cooldownUntil == testStart.addingTimeInterval(6 * 3600))
            await #expect(throws: ConnectWebError.coolingDown(until: testStart.addingTimeInterval(6 * 3600))) {
                _ = try await client.sendRaw(ConnectWebEndpoints.socialProfile)
            }
            #expect(transport.recorded.count == 1)
            clock.with { $0 = testStart.addingTimeInterval(6 * 3600 + 1) }
            await #expect(throws: ConnectWebError.rateLimited) {
                _ = try await client.sendRaw(ConnectWebEndpoints.socialProfile)
            }
        }
    }

    @Test("Server errors are retried with backoff before giving up")
    func serverErrorsRetry() async throws {
        let calls = Box(0)
        let transport = StubTransport { _ in
            let count = calls.with { $0 += 1; return $0 }
            return count <= 2 ? .json("{\"error\":\"ConnectHBaseRuntimeException\"}", status: 500) : .json("[]")
        }
        let sleeps = Box<[TimeInterval]>([])
        let (client, _) = client(transport, session: session(expiresIn: 86400), sleeps: sleeps)
        let raw = try await client.sendRaw(ConnectWebEndpoints.socialProfile)
        #expect(raw.status == 200)
        #expect(transport.recorded.count == 3)
        #expect(sleeps.current == [2, 4])

        let failing = StubTransport { _ in .json("{\"error\":\"ResourceAccessException\"}", status: 503) }
        let (second, _) = self.client(failing, session: session(expiresIn: 86400))
        await #expect(throws: GarminAPIError.self) {
            _ = try await second.sendRaw(ConnectWebEndpoints.socialProfile)
        }
        #expect(failing.recorded.count == 4)
    }

    @Test("An HTML page instead of JSON is reported as blocked")
    func htmlIsBlocked() async throws {
        let ok = StubTransport { _ in .html(200) }
        let (client, _) = client(ok, session: session(expiresIn: 86400))
        await #expect(throws: ConnectWebError.blocked(status: 200)) {
            _ = try await client.sendRaw(ConnectWebEndpoints.socialProfile)
        }
        let forbidden = StubTransport { _ in .html(403) }
        let (second, _) = self.client(forbidden, session: session(expiresIn: 86400))
        await #expect(throws: ConnectWebError.blocked(status: 403)) {
            _ = try await second.sendRaw(ConnectWebEndpoints.socialProfile)
        }
    }

    @Test("Other client errors surface as HTTP errors")
    func otherErrors() async throws {
        let transport = StubTransport { _ in .json("{\"error\":\"NOT_FOUND\"}", status: 404) }
        let (client, _) = client(transport, session: session(expiresIn: 86400))
        do {
            _ = try await client.sendRaw(ConnectWebEndpoints.socialProfile)
            Issue.record("Expected an error")
        } catch GarminAPIError.http(let status, let body) {
            #expect(status == 404)
            #expect(body?.contains("NOT_FOUND") == true)
        }
    }

    @Test("Session descriptions never contain tokens, and sessions survive encoding")
    func sessionPrivacy() throws {
        let value = session(expiresIn: 3600)
        #expect(!value.description.contains("access-1"))
        #expect(!value.description.contains("refresh-1"))
        #expect(!String(reflecting: value).contains("refresh-1"))
        let decoded = try ConnectWebSession.decode(value.encoded())
        #expect(decoded == value)
    }
}
