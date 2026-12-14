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

        1. Call coaching_context for my goals, plan and notes. If I have no bodyweight goal yet, ask me for one before going further.
        2. Call weight_trend for the last 12 weeks, weekly_summary for 8 weeks up to \(end), and daily_metrics, list_activities, strength_log and nutrition_log for \(start) to \(end).
        3. Report briefly:
           - Bodyweight: this week's 7-day average against last week's, the weekly rate of change, and whether that pace reaches my goal by its deadline. For a lean bulk, about 0.25-0.5% of bodyweight per week is a sensible default unless my goals say otherwise.
           - Training: sessions done against planned, top sets and estimated 1RMs against previous weeks, weekly volume.
           - Recovery: sleep, HRV, resting heart rate and stress, flagging anything trending the wrong way.
           - Nutrition: average calories and protein against my targets, and days with missing logs.
        4. Propose concrete changes for next week (calorie target, training adjustments). Ask me before saving anything. Once I agree, save next week's sessions with plan_training, update this week's sessions with update_training, and save a short summary with add_note tagged "checkin".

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
