import Foundation
import GarminPersonalAPI

public struct ConnectWebThrottle: Sendable, Equatable {
    public enum Reason: Sendable, Hashable {
        case rateLimited
        case restoresRefused
        case restoreQuotaUsed
    }

    public var reason: Reason
    public var until: Date

    public init(reason: Reason, until: Date) {
        self.reason = reason
        self.until = until
    }

    public var isGarmin: Bool {
        reason != .restoreQuotaUsed
    }
}

public struct ConnectWebPace: Sendable, Equatable {
    public var requestInterval: TimeInterval
    public var throttles: [ConnectWebThrottle]
    public var restoring: Bool
    public var restoresPerDay: Int
    public var restoresUsed: Int
    public var restore: RestoreProgress?
    public var restoreFinish: Date?

    public init(state: ConnectWebState?, progress: RestoreProgress?, settings: Settings, now: Date = Date()) {
        requestInterval = settings.connectWebPace
        restoring = settings.connectWebEnabled && settings.connectWebRestoreArchived
        restoresPerDay = settings.connectWebRestoresPerDay
        restore = restoring ? progress : nil
        restoresUsed = restore?.requestsUsed(now: now) ?? 0
        throttles = []
        restoreFinish = nil

        var resumesAt: Date?
        if settings.connectWebEnabled, case .coolingDown(let until)? = state?.session, until > now {
            throttles.append(ConnectWebThrottle(reason: .rateLimited, until: until))
            resumesAt = until
        }
        guard let restore else {
            return
        }
        if let paused = restore.pausedUntil, paused > now {
            throttles.append(ConnectWebThrottle(reason: .restoresRefused, until: paused))
        } else if restore.remaining > 0, let next = restore.nextRequestAt(perDay: restoresPerDay, now: now) {
            throttles.append(ConnectWebThrottle(reason: .restoreQuotaUsed, until: next))
        }
        restoreFinish = restore.estimatedFinish(perDay: restoresPerDay, now: now, notBefore: resumesAt)
    }

    public var garminThrottle: ConnectWebThrottle? {
        throttles.first(where: \.isGarmin)
    }

    public func throttle(_ reason: ConnectWebThrottle.Reason) -> ConnectWebThrottle? {
        throttles.first { $0.reason == reason }
    }
}

public struct DownloadEstimate: Sendable, Equatable {
    public let target: CalendarDate
    public let secondsPerDay: TimeInterval
    private var mark: CalendarDate?
    private var markedAt: Date?

    public init(target: CalendarDate, secondsPerDay: TimeInterval) {
        self.target = target
        self.secondsPerDay = secondsPerDay
    }

    public mutating func secondsLeft(after day: CalendarDate, now: Date) -> TimeInterval {
        let left = max(target.distance(to: day), 0)
        var pace = secondsPerDay
        if let mark, let markedAt, mark > day, now > markedAt {
            pace = now.timeIntervalSince(markedAt) / Double(day.distance(to: mark))
        } else if mark == nil {
            mark = day
            markedAt = now
        }
        return Double(left) * pace
    }
}
