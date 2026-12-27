import FitVaultCore
import Foundation
import GarminPersonalAPI

public enum DataKind: String, Codable, Sendable, Hashable, CaseIterable {
    case sleep
    case health
    case weight
    case activities
    case strength
    case food
    case plans
    case profile
    case everything

    public var title: String {
        switch self {
        case .sleep: return "Sleep"
        case .health: return "Steps, heart rate and stress"
        case .weight: return "Weight"
        case .activities: return "Activities"
        case .strength: return "Strength training"
        case .food: return "Food"
        case .plans: return "Goals, plans and notes"
        case .profile: return "Profile"
        case .everything: return "Everything in your vault"
        }
    }

    var noun: String {
        self == .everything ? "everything in your vault" : "your \(title.prefix(1).lowercased())\(title.dropFirst())"
    }

    func covers(_ other: DataKind) -> Bool {
        self == other || self == .everything
    }
}

public enum DataPeriod: Sendable, Hashable {
    case days(CalendarDate, CalendarDate)
    case current
    case any

    func covers(_ other: DataPeriod) -> Bool {
        switch (self, other) {
        case (.any, _), (_, .current):
            return true
        case (.days(let from, let to), .days(let otherFrom, let otherTo)):
            return from <= otherFrom && otherTo <= to
        case (.current, _), (.days, .any):
            return false
        }
    }
}

public struct DataNeed: Sendable, Hashable {
    public let kind: DataKind
    public let period: DataPeriod

    init(_ kind: DataKind, _ period: DataPeriod) {
        self.kind = kind
        self.period = period
    }

    func covers(_ other: DataNeed) -> Bool {
        kind.covers(other.kind) && period.covers(other.period)
    }
}

public struct DataChange: Sendable, Hashable {
    public let title: String
    public let lines: [String]
    let fingerprint: String
}

public enum AccessRequest: Sendable, Hashable {
    case read([DataNeed], subject: String? = nil, query: String? = nil, savedAs: String? = nil)
    case change(DataChange)

    public var isChange: Bool {
        if case .change = self {
            return true
        }
        return false
    }

    public var query: String? {
        if case .read(_, _, let query, _) = self {
            return query
        }
        return nil
    }
}

public struct AccessText: Sendable {
    public struct Line: Sendable, Hashable {
        public let text: String
        public let detail: String?
    }

    public let today: CalendarDate
    public var locale: Locale = .current

    public init(today: CalendarDate, locale: Locale = .current) {
        self.today = today
        self.locale = locale
    }

    func day(_ date: CalendarDate) -> String {
        if date == today {
            return "today"
        }
        if date == today.adding(days: -1) {
            return "yesterday"
        }
        if date == today.adding(days: 1) {
            return "tomorrow"
        }
        return calendarDay(date)
    }

    func calendarDay(_ date: CalendarDate) -> String {
        let zone = TimeZone(identifier: "UTC")!
        var style = Date.FormatStyle(locale: locale, timeZone: zone).day().month(.abbreviated)
        if date.year != today.year {
            style = style.year()
        }
        return date.startOfDay(in: zone).formatted(style)
    }

    func period(_ need: DataNeed) -> String? {
        switch need.period {
        case .any:
            return "any date"
        case .current:
            return need.kind == .weight ? "latest" : nil
        case .days(let from, let to):
            let nights = need.kind == .sleep
            guard from != to else {
                return nights && to == today ? "last night" : day(to)
            }
            guard to == today else {
                return "\(calendarDay(from)) to \(calendarDay(to))"
            }
            return "the last \((from...to).dayCount) \(nights ? "nights" : "days")"
        }
    }

    public func headline(_ request: AccessRequest) -> String {
        switch request {
        case .change(let change):
            return change.title
        case .read(let needs, let subject, _, let format):
            guard needs.count == 1, let need = needs.first else {
                return "see some of your data"
            }
            if let format {
                let when = need.period == .any ? "" : period(need).map { " from \($0)" } ?? ""
                return "save \(need.kind.noun)\(when) as \(format)"
            }
            if let subject {
                return "see \(subject)"
            }
            if need.period == .current, need.kind == .weight {
                return "see your latest weight"
            }
            let when = period(need).map { " from \($0)" } ?? ""
            return "see \(need.kind.noun)\(when)"
        }
    }

    public func lines(_ request: AccessRequest) -> [Line] {
        switch request {
        case .change(let change):
            return change.lines.map { Line(text: $0, detail: nil) }
        case .read(let needs, _, _, let format):
            if format != nil {
                return [Line(text: "The file isn't encrypted. Every app on this Mac can read it.", detail: nil)]
            }
            guard needs.count > 1 else {
                return []
            }
            return needs.map { Line(text: $0.kind.title, detail: period($0)) }
        }
    }
}
