import Foundation
import GarminPersonalAPI
import Testing
@testable import GarminConnectWeb

@Suite("Browser sign-in")
struct BrowserSignInTests {
    @Test("The sign-in URL sends Garmin back to the loopback callback")
    func signInURL() throws {
        let url = ConnectWebConfiguration().signInURL(serviceURL: "http://127.0.0.1:50123")
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        #expect(components.host == "sso.garmin.com")
        #expect(components.path == "/sso/signin")
        let items = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        #expect(items["service"] == "http://127.0.0.1:50123")
        #expect(items["source"] == "http://127.0.0.1:50123")
        #expect(items["redirectAfterAccountLoginUrl"] == "http://127.0.0.1:50123")
        #expect(items["redirectAfterAccountCreationUrl"] == "http://127.0.0.1:50123")
        #expect(items["gauthHost"] == "https://sso.garmin.com/sso")
        #expect(url.absoluteString.contains("service=http%3A%2F%2F127.0.0.1%3A50123"))
    }

    @Test("Only well-formed service tickets are accepted from the callback request")
    func ticketParsing() {
        func request(_ target: String) -> Data {
            Data("GET \(target) HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n".utf8)
        }
        #expect(LoopbackCallback.ticket(fromRequest: request("/?ticket=ST-123456-abcDEF-sso")) == "ST-123456-abcDEF-sso")
        #expect(LoopbackCallback.ticket(fromRequest: request("/favicon.ico")) == nil)
        #expect(LoopbackCallback.ticket(fromRequest: request("/?ticket=TGT-1")) == nil)
        #expect(LoopbackCallback.ticket(fromRequest: request("/?ticket=ST-%3Cscript%3E")) == nil)
        #expect(LoopbackCallback.ticket(fromRequest: Data("POST /?ticket=ST-1 HTTP/1.1\r\n\r\n".utf8)) == nil)
    }

    @Test("The loopback callback listens on 127.0.0.1, ignores other requests and takes the first ticket")
    func loopback() async throws {
        let callback = try LoopbackCallback()
        let port = try await callback.start()
        defer { callback.stop() }
        let session = URLSession(configuration: .ephemeral)
        let (_, favicon) = try await session.data(from: URL(string: "http://127.0.0.1:\(port)/favicon.ico")!)
        #expect((favicon as? HTTPURLResponse)?.statusCode == 200)
        let (body, _) = try await session.data(from: URL(string: "http://127.0.0.1:\(port)/?ticket=ST-1-first-sso")!)
        #expect(String(decoding: body, as: UTF8.self).contains("Signed in"))
        _ = try? await session.data(from: URL(string: "http://127.0.0.1:\(port)/?ticket=ST-2-second-sso")!)
        let ticket = try await callback.waitForTicket(timeout: 5)
        #expect(ticket == "ST-1-first-sso")
    }

    @Test("Waiting for the browser times out")
    func timeout() async throws {
        let callback = try LoopbackCallback()
        _ = try await callback.start()
        defer { callback.stop() }
        await #expect(throws: ConnectWebError.signInTimedOut) {
            _ = try await callback.waitForTicket(timeout: 0.2)
        }
    }

    @Test("A ticket is exchanged for tokens with the same service URL, then checked against the profile")
    func exchange() async throws {
        let transport = StubTransport { request in
            switch request.url?.path {
            case tokenPath:
                return tokenJSON(access: "access-1", refresh: "refresh-1", expiresIn: 78750)
            case profilePath:
                return .json("{\"displayName\":\"runner\",\"profileId\":42,\"fullName\":\"x\"}")
            default:
                return .json("{}", status: 404)
            }
        }
        let clock = Box(testStart)
        let signIn = BrowserSignIn(configuration: testConfiguration(), transport: transport, timing: testTiming(clock))
        let session = try await signIn.complete(ticket: "ST-1-abc-sso", serviceURL: "http://127.0.0.1:50123")

        let exchange = try #require(transport.recorded(path: tokenPath).first)
        #expect(exchange.formFields == [
            "client_id": ConnectWebConfiguration.defaultClientID,
            "service_ticket": "ST-1-abc-sso",
            "grant_type": "https://connectapi.garmin.com/di-oauth2-service/oauth/grant/service_ticket",
            "service_url": "http://127.0.0.1:50123",
        ])
        #expect(transport.recorded(path: tokenPath).count == 1)
        #expect(session.accessToken == "access-1")
        #expect(session.refreshToken == "refresh-1")
        #expect(session.accessTokenExpiresAt == testStart.addingTimeInterval(78750))
        #expect(session.displayName == "runner")
        #expect(session.profileID == 42)
        #expect(session.signedInAt == testStart)
    }

    @Test("Token answers without an access token, a lifetime or a refresh token are rejected")
    func badTokenAnswers() async throws {
        for reply in [StubReply.json("{\"token_type\":\"Bearer\"}"), .json("{\"access_token\":\"a\",\"expires_in\":0,\"refresh_token\":\"r\"}"), tokenJSON(access: "a", refresh: nil)] {
            let transport = StubTransport { _ in reply }
            let signIn = BrowserSignIn(configuration: testConfiguration(), transport: transport, timing: testTiming(Box(testStart)))
            await #expect(throws: ConnectWebError.invalidTokenResponse) {
                _ = try await signIn.complete(ticket: "ST-1", serviceURL: "http://127.0.0.1:1")
            }
        }
        let limited = StubTransport { _ in .json("{}", status: 429) }
        let signIn = BrowserSignIn(configuration: testConfiguration(), transport: limited, timing: testTiming(Box(testStart)))
        await #expect(throws: ConnectWebError.rateLimited) {
            _ = try await signIn.complete(ticket: "ST-1", serviceURL: "http://127.0.0.1:1")
        }
    }
}
