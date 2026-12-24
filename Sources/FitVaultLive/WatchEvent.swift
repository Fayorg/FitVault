import Foundation

public enum WatchStatus: String, Codable, Sendable {
    case bluetoothOff
    case notAllowed
    case unsupported
    case searching
    case waiting
    case connecting
    case connected
    case holding
    case pausing
    case sampling
}

public enum WatchPairing: String, Codable, Sendable {
    case requesting
    case paired
    case refused
}

public enum WatchSource: String, Codable, Sendable {
    case broadcast
    case pairing
}

public enum WatchMetric: String, Codable, Sendable, CaseIterable {
    case heartRate
    case restingHeartRate
    case stress
    case bodyBattery
    case respiration
    case steps
    case stepGoal
    case calories
    case activeCalories
    case floorsClimbed
}

public struct WatchReading: Codable, Equatable, Sendable {
    public let metric: WatchMetric
    public let value: Int

    public init(_ metric: WatchMetric, _ value: Int) {
        self.metric = metric
        self.value = value
    }
}

public enum WatchEvent: Codable, Equatable, Sendable {
    case status(WatchStatus)
    case sensor(id: UUID, name: String)
    case heartRate(Int?)
    case reading(WatchReading)
    case pairing(WatchPairing)
    case source(WatchSource)

    public init(line: String) throws {
        self = try JSONDecoder().decode(WatchEvent.self, from: Data(line.utf8))
    }

    public func line() throws -> String {
        String(decoding: try JSONEncoder().encode(self), as: UTF8.self)
    }
}
