import Foundation

public enum WatchStatus: String, Codable, Sendable {
    case bluetoothOff
    case notAllowed
    case unsupported
    case searching
    case waiting
    case connecting
    case connected
}

public enum WatchEvent: Codable, Equatable, Sendable {
    case status(WatchStatus)
    case sensor(id: UUID, name: String)
    case heartRate(Int?)

    public init(line: String) throws {
        self = try JSONDecoder().decode(WatchEvent.self, from: Data(line.utf8))
    }

    public func line() throws -> String {
        String(decoding: try JSONEncoder().encode(self), as: UTF8.self)
    }
}
