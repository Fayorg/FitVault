import Foundation
import GarminPersonalAPI
@testable import GarminConnectWeb

final class Box<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) {
        self.value = value
    }

    func with<Result>(_ body: (inout Value) throws -> Result) rethrows -> Result {
        lock.lock()
        defer { lock.unlock() }
        return try body(&value)
    }

    var current: Value {
        with { $0 }
    }
}

struct StubReply: Sendable {
    let status: Int
    let headers: [String: String]
    let body: Data

    static func json(_ text: String, status: Int = 200) -> StubReply {
        StubReply(status: status, headers: ["Content-Type": "application/json"], body: Data(text.utf8))
    }

    static func html(_ status: Int) -> StubReply {
        StubReply(status: status, headers: ["Content-Type": "text/html"], body: Data("<html><body>Just a moment…</body></html>".utf8))
    }
}

final class StubTransport: HTTPTransport {
    let requests = Box<[URLRequest]>([])
    let handler: @Sendable (URLRequest) throws -> StubReply

    init(handler: @escaping @Sendable (URLRequest) throws -> StubReply) {
        self.handler = handler
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        requests.with { $0.append(request) }
        let reply = try handler(request)
        let response = HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: reply.headers)!
        return (reply.body, response)
    }

    var recorded: [URLRequest] {
        requests.current
    }

    func recorded(path: String) -> [URLRequest] {
        recorded.filter { $0.url?.path == path }
    }
}

extension URLRequest {
    var formFields: [String: String] {
        guard let body = httpBody, let text = String(data: body, encoding: .utf8) else {
            return [:]
        }
        var fields: [String: String] = [:]
        for pair in text.split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1).map { String($0).removingPercentEncoding ?? String($0) }
            if parts.count == 2 {
                fields[parts[0]] = parts[1]
            }
        }
        return fields
    }
}

let testStart = Date(timeIntervalSince1970: 1_800_000_000)

func testTiming(_ clock: Box<Date>, sleeps: Box<[TimeInterval]> = Box([])) -> WebTiming {
    WebTiming(
        now: { clock.current },
        uptime: { clock.current.timeIntervalSince1970 },
        sleep: { seconds in sleeps.with { $0.append(seconds) } },
        random: { 1 }
    )
}

func testConfiguration() -> ConnectWebConfiguration {
    ConnectWebConfiguration(minRequestInterval: 0, maxRetries: 3, retryBaseDelay: 2)
}

func session(expiresIn: TimeInterval, from now: Date = testStart) -> ConnectWebSession {
    ConnectWebSession(
        accessToken: "access-1",
        accessTokenExpiresAt: now.addingTimeInterval(expiresIn),
        refreshToken: "refresh-1",
        refreshTokenExpiresAt: now.addingTimeInterval(30 * 86400),
        clientID: ConnectWebConfiguration.defaultClientID,
        displayName: "runner",
        profileID: 42,
        signedInAt: now
    )
}

let tokenPath = "/di-oauth2-service/oauth/token"
let chartPath = "/wellness-service/wellness/dailySummaryChart"
let profilePath = "/userprofile-service/socialProfile"

func tokenJSON(access: String, refresh: String?, expiresIn: Int = 86400) -> StubReply {
    let refreshPart = refresh.map { ",\"refresh_token\":\"\($0)\",\"refresh_token_expires_in\":2591999" } ?? ""
    return .json("{\"access_token\":\"\(access)\",\"token_type\":\"Bearer\",\"expires_in\":\(expiresIn)\(refreshPart)}")
}
