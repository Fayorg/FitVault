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
                messages: [.user(.text(text: weeklyCheckin(start: start)))]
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
            return date.adding(days: -((date.weekday + 5) % 7))
        }
        let thisMonday = today.adding(days: -((today.weekday + 5) % 7))
        return thisMonday.adding(days: -7)
    }

    static func weeklyCheckin(start: CalendarDate) -> String {
        let end = start.adding(days: 6)
        return """
        Run my weekly check-in for \(start) to \(end) using the FitVault tools.

        If there is a request_access tool, call it first with data \(ToolCatalog.requestable.joined(separator: ", ")) from \(start.adding(days: -84)) to today, so I'm asked once.

        1. Call coaching_context for my goals, plan and notes. If I have no bodyweight goal yet, ask me for one before going further.
        2. Pull the data: weight_trend for the last 12 weeks; weekly_summary for 8 weeks up to \(end); daily_metrics, recovery, list_activities, strength_log and nutrition_log for the last 14 days up to \(end); training_plan for this week and next.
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
        Today is \(today). Log the following with the FitVault tools: meals with log_meal (estimate calories and macros when I don't give them and tell me they are estimates), lifts with log_strength (weights in kg). Check list_activities for today first so lifts can be linked to the watch activity. Then show me today's totals.

        \(notes)
        """
    }
}
