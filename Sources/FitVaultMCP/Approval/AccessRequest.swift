import FitVaultCore
import Foundation
import GarminPersonalAPI

public struct OneActivity: Sendable, Hashable {
    let id: Int
    let name: String
    let date: CalendarDate
}

public enum DataPeriod: Sendable, Hashable {
    case days(CalendarDate, CalendarDate)
    case activity(OneActivity)
    case undated
    case any

    func covers(_ other: DataPeriod) -> Bool {
        switch (self, other) {
        case (.any, _), (.undated, .undated):
            return true
        case (.days(let from, let to), .days(let otherFrom, let otherTo)):
            return from <= otherFrom && otherTo <= to
        case (.activity(let activity), .activity(let other)):
            return activity.id == other.id
        case (.undated, _), (.days, _), (.activity, _):
            return false
        }
    }
}

public struct DataNeed: Sendable, Hashable {
    public let kind: DataKind
    public let period: DataPeriod
    let showsLocation: Bool

    init(_ kind: DataKind, _ period: DataPeriod, showsLocation: Bool = false) {
        self.kind = kind
        self.period = period
        self.showsLocation = showsLocation && kind.namesPlaces
    }

    var activity: OneActivity? {
        if case .activity(let activity) = period {
            return activity
        }
        return nil
    }

    func covers(_ other: DataNeed) -> Bool {
        kind.covers(other.kind) && period.covers(other.period) && (showsLocation || !other.showsLocation)
    }
}

public struct DataChange: Sendable, Hashable {
    public let kind: DataKind
    public let deletes: Bool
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

    var deletes: Bool {
        if case .change(let change) = self {
            return change.deletes
        }
        return false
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
        case .undated:
            return nil
        case .activity(let activity):
            return day(activity.date)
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

    func when(_ need: DataNeed) -> String {
        period(need).map { " \(need.kind.isPlan ? "for" : "from") \($0)" } ?? ""
    }

    private func data(_ need: DataNeed) -> String {
        need.activity.map { "all details of “\($0.name)” from \(day($0.date))" } ?? need.kind.noun + when(need)
    }

    private func data(_ needs: [DataNeed]) -> String {
        let kinds = Set(needs.map(\.kind))
        guard kinds.count == 1, let kind = kinds.first else {
            return "\(kinds.count) kinds of your data"
        }
        return needs.allSatisfy { $0.activity != nil } ? "all details of \(needs.count) activities" : kind.noun
    }

    public func headline(_ request: AccessRequest) -> String {
        switch request {
        case .change(let change):
            return change.title
        case .read(let needs, let subject, let query, let format):
            let verb = query == nil ? "see" : "run its own query on"
            guard needs.count == 1, let need = needs.first else {
                return "\(verb) \(data(needs))"
            }
            if let format {
                return "save \(subject ?? need.kind.noun)\(need.period == .any ? "" : when(need)) as \(format)"
            }
            return "\(verb) \(data(need))"
        }
    }

    public func includes(_ request: AccessRequest) -> String? {
        guard case .read(let needs, _, _, nil) = request, let kind = needs.first?.kind, needs.allSatisfy({ $0.kind == kind }) else {
            return nil
        }
        let showsLocation = needs.contains(where: \.showsLocation)
        switch kind {
        case .activities:
            return kind.includes.map { "\($0) \(showsLocation ? "Names are included, often with the place." : "Names are left out.") FitVault asks again before it shows the details of one." }
        case .activityDetails:
            return kind.includes.map { "\($0) \(showsLocation ? "Names are included, and GPS positions if there are any." : "Names and GPS positions are left out.")" }
        default:
            return kind.includes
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
            let mixed = Set(needs.map(\.kind)).count > 1
            return needs.map { need in
                if !mixed, let activity = need.activity {
                    return Line(text: "“\(activity.name)”", detail: period(need))
                }
                let title = need.activity.map { "All details of “\($0.name)”" } ?? need.kind.title
                let places = need.kind == .activities ? " with names" : " with GPS positions"
                return Line(text: title + (need.showsLocation ? places : ""), detail: period(need))
            }
        }
    }
}
