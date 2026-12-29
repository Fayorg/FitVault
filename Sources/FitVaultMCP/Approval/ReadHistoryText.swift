import Foundation
import GarminPersonalAPI

public struct ReadSession: Sendable, Hashable, Identifiable {
    public let date: CalendarDate
    public let reads: [AIRead]

    public var id: String {
        "\(date)|\(latest.client)"
    }

    public var app: String {
        latest.app
    }

    public var application: URL? {
        latest.application
    }

    public var allowance: Allowance? {
        let all = Set(reads.map(\.allowed))
        return all.count == 1 ? all.first : nil
    }

    var latest: AIRead {
        reads[reads.count - 1]
    }
}

public struct ReadDay: Sendable, Hashable, Identifiable {
    public let date: CalendarDate
    public let sessions: [ReadSession]

    public var id: CalendarDate {
        date
    }
}

extension Allowance {
    public var title: String {
        switch self {
        case .clicked: return "You clicked Allow"
        case .earlier: return "Allowed earlier"
        case .always: return "Always allowed"
        case .questionsOff: return "Authorization was off"
        }
    }
}

public struct ReadHistoryText: Sendable {
    static let shownKinds = 3

    let access: AccessText
    let timeZone: TimeZone

    public init(now: Date = Date(), timeZone: TimeZone = .current, locale: Locale = .current) {
        access = AccessText(today: CalendarDate(now, in: timeZone), locale: locale)
        self.timeZone = timeZone
    }

    public func days(_ reads: [AIRead]) -> [ReadDay] {
        let newest = reads.sorted { ($0.readAt, $0.id) > ($1.readAt, $1.id) }
        return Dictionary(grouping: newest) { CalendarDate($0.readAt, in: timeZone) }
            .sorted { $0.key > $1.key }
            .map { date, reads in
                var clients: [String] = []
                for read in reads where !clients.contains(read.client) {
                    clients.append(read.client)
                }
                return ReadDay(date: date, sessions: clients.map { client in
                    ReadSession(date: date, reads: reads.filter { $0.client == client }.reversed())
                })
            }
    }

    public func title(_ day: ReadDay) -> String {
        if let near = near(day.date) {
            return near
        }
        let zone = TimeZone(identifier: "UTC")!
        var style = Date.FormatStyle(locale: access.locale, timeZone: zone).weekday(.wide).day().month(.wide)
        if day.date.year != access.today.year {
            style = style.year()
        }
        return day.date.startOfDay(in: zone).formatted(style)
    }

    public func time(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = access.locale
        formatter.timeZone = timeZone
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }

    public func lastRead(_ session: ReadSession) -> String {
        "\(near(session.date) ?? access.calendarDay(session.date)), \(time(session.latest.readAt))"
    }

    public func times(_ session: ReadSession) -> String {
        let (first, last) = (time(session.reads[0].readAt), time(session.latest.readAt))
        return first == last ? first : "\(first) to \(last)"
    }

    public func summary(_ session: ReadSession) -> String {
        let count = Self.count(session.reads.count)
        guard let allowance = session.allowance, allowance == .always || allowance == .questionsOff else {
            return count
        }
        return "\(count), \(allowance.title.prefix(1).lowercased())\(allowance.title.dropFirst())"
    }

    public func kinds(_ session: ReadSession) -> String {
        var titles: [String] = []
        for title in session.reads.flatMap(\.needs).map(\.kind.title) where !titles.contains(title) {
            titles.append(title)
        }
        guard titles.count > Self.shownKinds else {
            return titles.joined(separator: ", ")
        }
        return "\(titles.prefix(2).joined(separator: ", ")) and \(titles.count - 2) more"
    }

    public func total(_ reads: [AIRead]) -> String {
        let apps = Set(reads.map(\.client)).count
        return "\(Self.count(reads.count)) by \(apps) \(apps == 1 ? "app" : "apps")"
    }

    public func headline(_ read: AIRead) -> String {
        read.needs
            .map { need in need.activity.map { "All details of “\($0.name)”" } ?? need.kind.title }
            .joined(separator: "; ")
    }

    public func detail(_ read: AIRead) -> String {
        [
            dates(read.needs),
            read.needs.contains { $0.activity != nil && !$0.showsLocation } ? "without its name" : nil,
            read.usesOwnQuery ? "with its own query" : nil,
            read.savedAs.map { "saved as \($0)" },
        ].compactMap { $0 }.joined(separator: ", ")
    }

    private func dates(_ needs: [DataNeed]) -> String {
        var days: [CalendarDate] = []
        for need in needs {
            switch need.period {
            case .any: return "Any date"
            case .days(let from, let to): days += [from, to]
            case .activity(let activity): days.append(activity.date)
            case .undated: break
            }
        }
        guard let first = days.min(), let last = days.max() else {
            return needs.allSatisfy { $0.kind == .goals } ? "All of them" : "All of it"
        }
        return range(first, last)
    }

    private func range(_ first: CalendarDate, _ last: CalendarDate) -> String {
        let (start, end) = (access.calendarDay(first), access.calendarDay(last))
        guard first != last else {
            return end
        }
        let day = "\(first.day)"
        let sharesMonth = first.year == last.year && first.month == last.month && start.hasPrefix("\(day) ")
        return "\(sharesMonth ? day : start) to \(end)"
    }

    private func near(_ date: CalendarDate) -> String? {
        if date == access.today {
            return "Today"
        }
        return date == access.today.adding(days: -1) ? "Yesterday" : nil
    }

    private static func count(_ reads: Int) -> String {
        "\(reads.formatted()) \(reads == 1 ? "read" : "reads")"
    }
}
