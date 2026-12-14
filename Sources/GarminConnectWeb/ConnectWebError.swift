import Foundation

public enum ConnectWebError: Error, LocalizedError, Equatable, Sendable {
    case notSignedIn
    case signInRequired
    case signInTimedOut
    case signInCancelled
    case rateLimited
    case coolingDown(until: Date)
    case blocked(status: Int)
    case tokenRequestFailed(status: Int, body: String?)
    case invalidTokenResponse
    case accountMismatch
    case unexpectedResponse(status: Int)

    public var errorDescription: String? {
        switch self {
        case .notSignedIn:
            return "Not signed in to Garmin Connect."
        case .signInRequired:
            return "The Garmin Connect sign-in has expired. Sign in again to keep syncing."
        case .signInTimedOut:
            return "The Garmin Connect sign-in timed out before the browser came back."
        case .signInCancelled:
            return "The Garmin Connect sign-in was cancelled."
        case .rateLimited:
            return "Garmin Connect asked FitVault to slow down. FitVault will try again later."
        case .coolingDown(let until):
            return "Garmin Connect asked FitVault to slow down. Waiting until \(until.formatted(date: .omitted, time: .shortened))."
        case .blocked(let status):
            return "Garmin Connect answered with a web page instead of data (HTTP \(status)). It may be blocking automated access right now."
        case .tokenRequestFailed(let status, let body):
            if let body, !body.isEmpty {
                return "Garmin's sign-in service returned HTTP \(status): \(body)"
            }
            return "Garmin's sign-in service returned HTTP \(status)."
        case .invalidTokenResponse:
            return "Garmin's sign-in service returned an unexpected answer."
        case .accountMismatch:
            return "This Garmin account is not the one your Personal API key belongs to."
        case .unexpectedResponse(let status):
            return "Garmin Connect returned an unexpected answer (HTTP \(status))."
        }
    }
}
