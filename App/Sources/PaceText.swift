import FitVaultCore
import Foundation

enum PaceText {
    static func requestPace(_ interval: TimeInterval) -> String {
        interval == 1 ? "1 request per second" : "1 request every \(interval.formatted(.number.precision(.fractionLength(0...1)))) seconds"
    }

    static func clock(_ date: Date, now: Date) -> String {
        let calendar = Calendar.current
        let time = date.formatted(date: .omitted, time: .shortened)
        if calendar.isDate(date, inSameDayAs: now) {
            return time
        }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(date, inSameDayAs: tomorrow) {
            return "tomorrow \(time)"
        }
        return "\(dayName(date)), \(time)"
    }

    static func dayName(_ date: Date) -> String {
        date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
    }

    static func countdown(_ interval: TimeInterval) -> String {
        guard interval >= 60 else {
            return "less than a minute"
        }
        let units: Set<Duration.UnitsFormatStyle.Unit> = interval >= 86_400 ? [.days, .hours] : [.hours, .minutes]
        return Duration.seconds(interval).formatted(.units(allowed: units, width: .abbreviated, maximumUnitCount: 2))
    }

    static func resumes(_ until: Date, now: Date) -> String {
        "\(clock(until, now: now)) (in \(countdown(until.timeIntervalSince(now))))"
    }

    static func finish(_ pace: ConnectWebPace, restore: RestoreProgress, now: Date) -> String {
        guard let finish = pace.restoreFinish else {
            return restore.waiting > 0 ? "Waiting for Garmin" : "All done"
        }
        let interval = finish.timeIntervalSince(now)
        if interval < 60 {
            return "With the next sync"
        }
        if interval < 2 * 86_400 {
            return "Around \(clock(finish, now: now))"
        }
        return "Around \(dayName(finish)) (in \(Int((interval / 86_400).rounded())) days)"
    }

    static func archived(_ restore: RestoreProgress) -> String {
        var parts = ["\(restore.restored) restored", "\(restore.waiting) waiting", "\(restore.remaining) to go"]
        if restore.unavailable > 0 {
            parts.append("\(restore.unavailable) not available")
        }
        return parts.joined(separator: " · ")
    }

    static func menuLine(_ throttle: ConnectWebThrottle, now: Date) -> String {
        switch throttle.reason {
        case .rateLimited:
            return "Garmin is rate-limiting Connect web. It resumes \(resumes(throttle.until, now: now))."
        case .restoresRefused:
            return "Garmin's restore limit is reached. Restores resume \(resumes(throttle.until, now: now))."
        case .restoreQuotaUsed:
            return "Today's restores are used. More start \(resumes(throttle.until, now: now))."
        }
    }
}
