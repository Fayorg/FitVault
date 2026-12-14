import Foundation

public struct ConnectWebConfiguration: Sendable {
    public static let defaultClientID = "GARMIN_CONNECT_MOBILE_ANDROID_DI_2025Q2"

    public var apiBaseURL: URL
    public var tokenURL: URL
    public var signInURL: URL
    public var clientID: String
    public var minRequestInterval: TimeInterval
    public var timeout: TimeInterval
    public var maxRetries: Int
    public var retryBaseDelay: TimeInterval
    public var refreshMargin: TimeInterval
    public var rateLimitCooldown: TimeInterval

    public init(
        apiBaseURL: URL = URL(string: "https://connectapi.garmin.com")!,
        tokenURL: URL = URL(string: "https://diauth.garmin.com/di-oauth2-service/oauth/token")!,
        signInURL: URL = URL(string: "https://sso.garmin.com/sso/signin")!,
        clientID: String = ConnectWebConfiguration.defaultClientID,
        minRequestInterval: TimeInterval = 1,
        timeout: TimeInterval = 60,
        maxRetries: Int = 3,
        retryBaseDelay: TimeInterval = 2,
        refreshMargin: TimeInterval = 15 * 60,
        rateLimitCooldown: TimeInterval = 6 * 3600
    ) {
        self.apiBaseURL = apiBaseURL
        self.tokenURL = tokenURL
        self.signInURL = signInURL
        self.clientID = clientID
        self.minRequestInterval = minRequestInterval
        self.timeout = timeout
        self.maxRetries = maxRetries
        self.retryBaseDelay = retryBaseDelay
        self.refreshMargin = refreshMargin
        self.rateLimitCooldown = rateLimitCooldown
    }

    static let serviceTicketGrant = "https://connectapi.garmin.com/di-oauth2-service/oauth/grant/service_ticket"
    static let gauthHost = "https://sso.garmin.com/sso"

    static let nativeHeaders: [String: String] = [
        "User-Agent": "GCM-Android-5.23",
        "X-Garmin-User-Agent": "com.garmin.android.apps.connectmobile/5.23; ; Google/sdk_gphone64_arm64/google; Android/33; Dalvik/2.1.0",
        "X-Garmin-Paired-App-Version": "10861",
        "X-Garmin-Client-Platform": "Android",
        "X-App-Ver": "10861",
        "X-Lang": "en",
        "X-GCExperience": "GC5",
        "Accept-Language": "en-US,en;q=0.9",
    ]

    func signInURL(serviceURL: String) -> URL {
        let query = FormEncoding.encode([
            ("service", serviceURL),
            ("gauthHost", Self.gauthHost),
            ("source", serviceURL),
            ("redirectAfterAccountLoginUrl", serviceURL),
            ("redirectAfterAccountCreationUrl", serviceURL),
        ])
        return URL(string: signInURL.absoluteString + "?" + query)!
    }
}

enum FormEncoding {
    static let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    static func escape(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? value
    }

    static func encode(_ pairs: [(String, String)]) -> String {
        pairs.map { "\(escape($0.0))=\(escape($0.1))" }.joined(separator: "&")
    }
}
