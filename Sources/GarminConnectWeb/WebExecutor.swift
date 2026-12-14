import Foundation
import GarminPersonalAPI
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct WebTiming: Sendable {
    var now: @Sendable () -> Date
    var uptime: @Sendable () -> TimeInterval
    var sleep: @Sendable (TimeInterval) async throws -> Void
    var random: @Sendable () -> Double

    static let live = WebTiming(
        now: { Date() },
        uptime: { ProcessInfo.processInfo.systemUptime },
        sleep: { seconds in
            guard seconds > 0 else { return }
            try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        },
        random: { Double.random(in: 0...1) }
    )
}

actor RequestPacer {
    private let minInterval: TimeInterval
    private let timing: WebTiming
    private var nextSlot: TimeInterval?

    init(minInterval: TimeInterval, timing: WebTiming) {
        self.minInterval = max(0, minInterval)
        self.timing = timing
    }

    func acquire() async throws {
        let now = timing.uptime()
        let slot = max(now, nextSlot ?? now)
        nextSlot = slot + minInterval
        let wait = slot - now
        if wait > 0 {
            try await timing.sleep(wait)
        }
    }
}

struct WebResponse: Sendable {
    let data: Data
    let status: Int
    let headers: [String: String]

    var contentType: String {
        headers["content-type"]?.lowercased() ?? ""
    }

    var looksLikeHTML: Bool {
        if contentType.contains("text/html") {
            return true
        }
        let start = data.prefix(64).drop { $0 == 0x20 || $0 == 0x0A || $0 == 0x0D || $0 == 0x09 }
        return start.first == UInt8(ascii: "<")
    }

    var truncatedBody: String? {
        guard !data.isEmpty else {
            return nil
        }
        let text = String(decoding: data.prefix(512), as: UTF8.self)
        return data.count > 512 ? text + "…" : text
    }
}

final class WebExecutor: Sendable {
    static let retryableStatuses: Set<Int> = [500, 502, 503, 504]

    let transport: any HTTPTransport
    let pacer: RequestPacer
    let timing: WebTiming
    let maxRetries: Int
    let baseDelay: TimeInterval

    init(transport: any HTTPTransport, minRequestInterval: TimeInterval, maxRetries: Int, baseDelay: TimeInterval, timing: WebTiming) {
        self.transport = transport
        self.pacer = RequestPacer(minInterval: minRequestInterval, timing: timing)
        self.timing = timing
        self.maxRetries = max(0, maxRetries)
        self.baseDelay = max(0, baseDelay)
    }

    func perform(_ request: URLRequest) async throws -> WebResponse {
        var retry = 0
        while true {
            try Task.checkCancellation()
            try await pacer.acquire()
            let data: Data
            let response: HTTPURLResponse
            do {
                (data, response) = try await transport.send(request)
            } catch let error as URLError where error.code == .cancelled {
                throw CancellationError()
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if retry < maxRetries, Self.isTransient(error) {
                    retry += 1
                    try await timing.sleep(backoff(retry))
                    continue
                }
                throw GarminAPIError.transport(underlying: error)
            }
            if Self.retryableStatuses.contains(response.statusCode), retry < maxRetries {
                retry += 1
                try await timing.sleep(backoff(retry))
                continue
            }
            var headers: [String: String] = [:]
            for (key, value) in response.allHeaderFields {
                headers[String(describing: key).lowercased()] = String(describing: value)
            }
            return WebResponse(data: data, status: response.statusCode, headers: headers)
        }
    }

    func backoff(_ retry: Int) -> TimeInterval {
        let delay = min(30, baseDelay * pow(2, Double(max(0, retry - 1))))
        return delay * (0.5 + 0.5 * timing.random())
    }

    static func isTransient(_ error: any Error) -> Bool {
        guard let error = error as? URLError else {
            return false
        }
        switch error.code {
        case .timedOut, .networkConnectionLost, .cannotConnectToHost, .dnsLookupFailed, .cannotFindHost, .notConnectedToInternet:
            return true
        default:
            return false
        }
    }
}
