import Foundation

public enum WatchSchedule: Equatable, Sendable {
    case checkIn(every: Int)
    case stayConnected(pauseEvery: Int?)

    public enum Ending: Sendable, CaseIterable {
        case finished
        case unreachable
        case lost
    }

    public static let standard = WatchSchedule.checkIn(every: 30)
    public static let shortestCheckIn = 10
    public static let shortestStay = 60
    public static let pauseLength = 30
    public static let retryDelay = 30

    public var pauseInterval: TimeInterval? {
        guard case .stayConnected(let every?) = self else {
            return nil
        }
        return TimeInterval(every)
    }

    public func secondsUntilNext(after ending: Ending, elapsed: TimeInterval) -> TimeInterval {
        switch (self, ending) {
        case (.checkIn(let every), _):
            return max(TimeInterval(every) - elapsed, 1)
        case (.stayConnected, .finished):
            return TimeInterval(Self.pauseLength)
        case (.stayConnected, .unreachable), (.stayConnected, .lost):
            return TimeInterval(Self.retryDelay)
        }
    }

    public var readingsLast: TimeInterval {
        switch self {
        case .checkIn(let every):
            return TimeInterval(every) * 2 + 30
        case .stayConnected:
            return TimeInterval(Self.pauseLength) + 60
        }
    }
}

public struct WatchOptions: Equatable, Sendable {
    public var identifier: UUID?
    public var name: String?
    public var pairing: Bool
    public var schedule: WatchSchedule

    public init(identifier: UUID? = nil, name: String? = nil, pairing: Bool = false, schedule: WatchSchedule = .standard) {
        self.identifier = identifier
        self.name = name
        self.pairing = pairing
        self.schedule = schedule
    }

    public init?(arguments: [String]) {
        self.init()
        var checkIn: Int?
        var stays = false
        var pause: Int?
        var remaining = arguments.makeIterator()
        while let argument = remaining.next() {
            switch argument {
            case "--id":
                guard let value = remaining.next().flatMap(UUID.init(uuidString:)) else {
                    return nil
                }
                identifier = value
            case "--name":
                guard let value = remaining.next() else {
                    return nil
                }
                name = value
            case "--pair":
                pairing = true
            case "--check-every":
                guard let value = remaining.next().flatMap(Int.init), value >= WatchSchedule.shortestCheckIn else {
                    return nil
                }
                checkIn = value
            case "--stay-connected":
                stays = true
            case "--pause-every":
                guard let value = remaining.next().flatMap(Int.init), value >= WatchSchedule.shortestStay else {
                    return nil
                }
                pause = value
            default:
                return nil
            }
        }
        guard stays ? checkIn == nil : pause == nil else {
            return nil
        }
        if stays {
            schedule = .stayConnected(pauseEvery: pause)
        } else if let checkIn {
            schedule = .checkIn(every: checkIn)
        }
    }

    public var arguments: [String] {
        var arguments: [String] = []
        if let identifier {
            arguments += ["--id", identifier.uuidString]
        }
        if let name {
            arguments += ["--name", name]
        }
        guard pairing else {
            return arguments
        }
        arguments.append("--pair")
        switch schedule {
        case .checkIn(let every):
            arguments += ["--check-every", String(every)]
        case .stayConnected(let pause):
            arguments.append("--stay-connected")
            if let pause {
                arguments += ["--pause-every", String(pause)]
            }
        }
        return arguments
    }
}
