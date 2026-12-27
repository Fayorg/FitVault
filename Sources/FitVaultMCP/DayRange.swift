import FitVaultCore
import Foundation
import GarminPersonalAPI
import GRDB

struct DayRange: Sendable, Equatable {
    let first: CalendarDate
    let last: CalendarDate

    var from: String {
        first.description
    }

    var to: String {
        last.description
    }

    var days: [CalendarDate] {
        (0..<(first...last).dayCount).map(first.adding(days:))
    }
}

extension CalendarDate {
    var monday: CalendarDate {
        adding(days: -((weekday + 5) % 7))
    }
}

extension VaultTools {
    static let maxCurveDays = 3
    static let maxStageNights = 14

    func range(of tool: String, _ arguments: Arguments) throws -> DayRange {
        switch tool {
        case "read_heart_rate", "read_stress", "read_steps":
            guard arguments.bool("during_day") ?? false else {
                return try period(arguments, defaultDays: 7, maxDays: 366)
            }
            return try period(arguments, defaultDays: 1, maxDays: Self.maxCurveDays)
        case "read_food":
            return try period(arguments, defaultDays: 7, maxDays: 366)
        case "read_weight", "read_strength":
            return try period(arguments, defaultDays: 30, maxDays: 3660)
        case "run_sql":
            return try period(arguments, defaultDays: 30, maxDays: 3660)
        case "list_activities", "read_notes":
            return try period(arguments, defaultDays: 30, maxDays: 36600)
        case "read_training_plan":
            return try planned(arguments, before: 7, after: 14)
        case "read_meal_plan":
            return try planned(arguments, before: 0, after: 7)
        case "read_days":
            guard try byWeek(arguments) else {
                return try period(arguments, defaultDays: 7, maxDays: 366)
            }
            let range = try period(arguments, defaultDays: 56, maxDays: 1827)
            return DayRange(first: range.first.monday, last: range.last)
        default:
            throw ToolError("Unknown tool '\(tool)'.")
        }
    }

    func period(_ arguments: Arguments, defaultDays: Int, maxDays: Int) throws -> DayRange {
        let end = try arguments.date("to", today: today) ?? today
        let start = try arguments.date("from", today: today) ?? end.adding(days: -(defaultDays - 1))
        return try checked(start, end, maxDays: maxDays)
    }

    func sleepRange(_ arguments: Arguments) async throws -> DayRange {
        guard arguments.bool("stages") ?? false else {
            return try period(arguments, defaultDays: 7, maxDays: 366)
        }
        guard arguments.string("from") == nil, arguments.string("to") == nil else {
            return try period(arguments, defaultDays: 1, maxDays: Self.maxStageNights)
        }
        let latest = try await reader.read { try String.fetchOne($0, sql: "SELECT MAX(date) FROM sleep") }.flatMap(CalendarDate.init) ?? today
        return DayRange(first: latest, last: latest)
    }

    private func planned(_ arguments: Arguments, before: Int, after: Int) throws -> DayRange {
        let from = try arguments.date("from", today: today)
        let to = try arguments.date("to", today: today)
        let start = from ?? min(today.adding(days: -before), to ?? today)
        let end = to ?? max(today.adding(days: after), start)
        return try checked(start, end, maxDays: 3660)
    }

    private func checked(_ start: CalendarDate, _ end: CalendarDate, maxDays: Int) throws -> DayRange {
        guard start <= end else {
            throw ToolError("'from' must be on or before 'to'.")
        }
        guard (start...end).dayCount <= maxDays else {
            throw ToolError("Ask for at most \(maxDays) days at a time.")
        }
        return DayRange(first: start, last: end)
    }

    func curveMinutes(_ arguments: Arguments) throws -> Int? {
        guard arguments.bool("during_day") ?? false else {
            return nil
        }
        return min(max(try arguments.int("every_min") ?? 15, 2), 60)
    }
}
