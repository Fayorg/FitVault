import Foundation

public struct HeartRateArbiter: Equatable, Sendable {
    public enum Verdict: Sendable {
        case use
        case confirmsPairing
        case ignore
    }

    public static let patience: TimeInterval = 15

    private var pairedValue: Int?
    private var pairedAt: Date?

    public init() {}

    public mutating func receivePaired(_ value: Int, at now: Date) {
        pairedValue = value
        pairedAt = now
    }

    public mutating func receiveBroadcast(_ value: Int?, at now: Date) -> Verdict {
        guard let pairedValue, let pairedAt else {
            return .use
        }
        if value == pairedValue {
            self.pairedAt = now
            return .confirmsPairing
        }
        guard now.timeIntervalSince(pairedAt) > Self.patience else {
            return .ignore
        }
        self = HeartRateArbiter()
        return .use
    }
}
