import Foundation
import GarminPersonalAPI
import MCP

enum Prompts {
    static let all: [Prompt] = [
        Prompt(
            name: "weekly_checkin",
            title: "Weekly check-in",
            description: "Review the past week against your goals and plan the next one.",
            arguments: [
                .init(name: "week_start", description: "Monday of the week to review (default: last full week)"),
            ]
        ),
        Prompt(
            name: "daily_log",
            title: "Log today",
            description: "Log meals and lifts from a free-form description of your day.",
            arguments: [
                .init(name: "notes", description: "What you ate and trained", required: true),
            ]
        ),
    ]

    static func get(_ name: String, arguments: [String: String]?, today: CalendarDate) throws -> GetPrompt.Result {
        switch name {
        case "weekly_checkin":
            let start = try weekStart(arguments?["week_start"], today: today)
            return GetPrompt.Result(
                description: "Weekly check-in for the week starting \(start)",
                messages: [.user(.text(text: weeklyCheckin(start: start, today: today)))]
            )
        case "daily_log":
            let notes = arguments?["notes"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !notes.isEmpty else {
                throw MCPError.invalidParams("'notes' is required.")
            }
            return GetPrompt.Result(
                description: "Log today's meals and training",
                messages: [.user(.text(text: dailyLog(notes: notes, today: today)))]
            )
        default:
            throw MCPError.invalidParams("Unknown prompt '\(name)'.")
        }
    }

    static func weekStart(_ text: String?, today: CalendarDate) throws -> CalendarDate {
        if let text = text?.trimmingCharacters(in: .whitespaces), !text.isEmpty {
            guard let date = CalendarDate(text) else {
                throw MCPError.invalidParams("'week_start' must be a date like 2026-01-26.")
            }
            return min(date.monday, today.monday)
        }
        return today.monday.adding(days: -7)
    }

    struct Checkin {
        let start: CalendarDate
        let end: CalendarDate
        let access: [String: Value]
        let plans: [Call]
        let readings: [Call]
    }

    struct Call {
        let tool: String
        let arguments: [String: Value]

        var text: String {
            "   - \(tool) \(Output.json(.object(arguments)))"
        }
    }

    static func checkin(start: CalendarDate, today: CalendarDate) -> Checkin {
        let end = start.adding(days: 6)
        let last = today <= end.adding(days: 7) ? today : end
        func days(_ from: CalendarDate, _ to: CalendarDate) -> [String: Value] {
            ["from": .string(from.description), "to": .string(to.description)]
        }
        let weight = days(start.adding(days: -77), last)
        let weeks = days(start.adding(days: -49), last)
        let fortnight = days(start.adding(days: -7), last)
        let notes = days(start.adding(days: -21), last)
        let plans = days(start, max(end, last.monday.adding(days: 6)).adding(days: 7))
        let compared: [DataKind] = [.sleep, .heartRate, .stress, .activities, .strengthSets, .food]
        let kinds: Value = .array(compared.map { .string($0.rawValue) })
        let access: [(DataKind, [String: Value])] = [(.weight, weight)] + compared.map { ($0, weeks) }
            + [(.goals, [:]), (.notes, notes), (.trainingPlan, plans), (.mealPlan, plans)]
        return Checkin(
            start: start,
            end: end,
            access: ["data": .array(access.map { kind, period in
                .object(period.merging(["kind": .string(kind.rawValue)]) { old, _ in old })
            })],
            plans: [
                Call(tool: "read_goals", arguments: [:]),
                Call(tool: "read_notes", arguments: notes),
                Call(tool: "read_training_plan", arguments: plans),
                Call(tool: "read_meal_plan", arguments: plans),
            ],
            readings: [
                Call(tool: "read_weight", arguments: weight),
                Call(tool: "read_days", arguments: weeks.merging(["data": kinds, "by": "week"]) { old, _ in old }),
                Call(tool: "read_days", arguments: fortnight.merging(["data": kinds]) { old, _ in old }),
                Call(tool: "read_heart_rate", arguments: fortnight),
                Call(tool: "list_activities", arguments: fortnight),
                Call(tool: "read_strength", arguments: weeks),
            ]
        )
    }

    static func weeklyCheckin(start: CalendarDate, today: CalendarDate) -> String {
        let checkin = checkin(start: start, today: today)
        return """
        Run my weekly check-in for \(checkin.start) to \(checkin.end) using the FitVault tools.

        If there is a request_access tool, call it first with exactly this, so I'm asked once:
        \(Output.json(.object(checkin.access)))

        1. Read my goals, notes and plans. If I have no bodyweight goal yet, ask me for one before going further.
        \(checkin.plans.map(\.text).joined(separator: "\n"))
        2. Read the data, with the same dates:
        \(checkin.readings.map(\.text).joined(separator: "\n"))
        3. Report briefly:
           - Bodyweight: this week's 7-day average against last week's, the weekly rate in kg and % of bodyweight, against my target rate. For a lean bulk, about 0.25-0.5% of bodyweight per week is a sensible default unless my goals say otherwise.
           - Recovery: sleep, HRV against its baseline, resting heart rate and stress, flagging anything trending the wrong way.
           - Training: sessions done against planned, top sets and estimated 1RMs against previous weeks, weekly volume.
           - Nutrition: average calories and protein against my targets, and days with missing logs.
        4. Adjust calories by 100-200 kcal per day if the weight trend is off target; leave them alone if it is on track or the data is too thin.
        5. Plan next week's sessions with progressive overload, and schedule a deload week every 4-6 weeks or sooner if recovery is poor.
        6. Plan next week's meals to hit the calorie and protein targets, and write a grocery list.
        7. Show me the plan and ask before saving. Once I agree, save the sessions with plan_training, mark this week's sessions with update_training, save meals with plan_meals and the list with save_grocery_list, update targets with set_goal if they changed, and save a short summary with add_note tagged "checkin".

        Keep it short and use numbers from the tools; say clearly when data is missing.
        """
    }

    static func dailyLog(notes: String, today: CalendarDate) -> String {
        """
        Today is \(today). Log the following with the FitVault tools: meals with log_meal (estimate calories and macros when I don't give them and tell me they are estimates), lifts with log_strength (weights in kg). Check list_activities from today first so lifts can be linked to the watch activity. Then show me today's totals from read_food.

        \(notes)
        """
    }
}
