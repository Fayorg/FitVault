import Foundation
import GarminPersonalAPI
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct TokenGrant: Sendable, Equatable {
    let accessToken: String
    let accessTokenExpiresAt: Date
    let refreshToken: String?
    let refreshTokenExpiresAt: Date?
}

enum TokenRequests {
    struct Payload: Decodable {
        let access_token: String?
        let refresh_token: String?
        let expires_in: Double?
        let refresh_token_expires_in: Double?
    }

    static func exchange(ticket: String, serviceURL: String, configuration: ConnectWebConfiguration, executor: WebExecutor) async throws -> TokenGrant {
        let response = try await post([
            ("client_id", configuration.clientID),
            ("service_ticket", ticket),
            ("grant_type", ConnectWebConfiguration.serviceTicketGrant),
            ("service_url", serviceURL),
        ], configuration: configuration, executor: executor)
        guard response.status == 200 else {
            throw failure(response, refreshing: false)
        }
        return try grant(from: response, now: executor.timing.now())
    }

    static func refresh(_ refreshToken: String, clientID: String, configuration: ConnectWebConfiguration, executor: WebExecutor) async throws -> TokenGrant {
        let response = try await post([
            ("grant_type", "refresh_token"),
            ("client_id", clientID),
            ("refresh_token", refreshToken),
        ], clientID: clientID, configuration: configuration, executor: executor)
        guard response.status == 200 else {
            throw failure(response, refreshing: true)
        }
        return try grant(from: response, now: executor.timing.now())
    }

    static func post(_ fields: [(String, String)], clientID: String? = nil, configuration: ConnectWebConfiguration, executor: WebExecutor) async throws -> WebResponse {
        let client = clientID ?? configuration.clientID
        var request = URLRequest(url: configuration.tokenURL)
        request.httpMethod = "POST"
        request.timeoutInterval = configuration.timeout
        for (key, value) in ConnectWebConfiguration.nativeHeaders {
            request.setValue(value, forHTTPHeaderField: key)
        }
        request.setValue("Basic " + Data("\(client):".utf8).base64EncodedString(), forHTTPHeaderField: "Authorization")
        request.setValue("application/json,text/html;q=0.9,*/*;q=0.8", forHTTPHeaderField: "Accept")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        request.httpBody = Data(FormEncoding.encode(fields).utf8)
        return try await executor.perform(request)
    }

    static func grant(from response: WebResponse, now: Date) throws -> TokenGrant {
        guard let payload = try? JSONDecoder().decode(Payload.self, from: response.data),
              let access = payload.access_token, !access.isEmpty,
              let expiresIn = payload.expires_in, expiresIn > 0
        else {
            throw ConnectWebError.invalidTokenResponse
        }
        return TokenGrant(
            accessToken: access,
            accessTokenExpiresAt: now.addingTimeInterval(expiresIn),
            refreshToken: payload.refresh_token.flatMap { $0.isEmpty ? nil : $0 },
            refreshTokenExpiresAt: payload.refresh_token_expires_in.flatMap { $0 > 0 ? now.addingTimeInterval($0) : nil }
        )
    }

    static func failure(_ response: WebResponse, refreshing: Bool) -> ConnectWebError {
        switch response.status {
        case 429, 427:
            return .rateLimited
        case 400 where refreshing, 401 where refreshing:
            return .signInRequired
        default:
            if response.looksLikeHTML, response.status == 403 {
                return .blocked(status: response.status)
            }
            return .tokenRequestFailed(status: response.status, body: response.looksLikeHTML ? nil : response.truncatedBody)
        }
    }
}
