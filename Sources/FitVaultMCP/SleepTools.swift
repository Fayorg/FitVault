import FitVaultCore
import Foundation
import GarminPersonalAPI
import GRDB
import MCP

extension VaultTools {
    static let maxTimelineNights = 14

    func sleepStages(_ arguments: Arguments) async throws -> Value {
        let settings = settings()
        let today = today
        let requested = try arguments.date("date", today: today)
        let hasRange = arguments.string("from") != nil || arguments.string("to") != nil
        if requested != nil, hasRange {
            throw ToolError("Give either 'date' or 'from'/'to', not both.")
        }
        let range: (from: String, to: String)? = try requested.map { ($0.description, $0.description) }
            ?? (hasRange ? period(arguments, defaultDays: 7, maxDays: Self.maxTimelineNights) : nil)
        return try await reader.read { db in
            let hasStages = try db.tableExists("sleep_stage")
            let span: (from: String, to: String)
            if let range {
                span = range
            } else if let latest = try String.fetchOne(db, sql: "SELECT MAX(date) FROM sleep") {
                span = (latest, latest)
            } else {
                return ["nights": [], "note": "No sleep is recorded yet."]
            }
            let nights = try String.fetchAll(
                db,
                sql: hasStages
                    ? "SELECT date FROM sleep WHERE date BETWEEN ?1 AND ?2 UNION SELECT DISTINCT date FROM sleep_stage WHERE date BETWEEN ?1 AND ?2 ORDER BY date"
                    : "SELECT date FROM sleep WHERE date BETWEEN ?1 AND ?2 ORDER BY date",
                arguments: [span.from, span.to]
            )
            guard !nights.isEmpty else {
                let when = span.from == span.to ? "on \(span.from)" : "between \(span.from) and \(span.to)"
                return ["nights": [], "note": .string("No sleep is recorded \(when).")]
            }
            let values = try nights.map { try night($0, db: db, settings: settings, today: today) }
            return [
                "nights": .array(values),
                "stages": "deep, light, rem and awake, as Garmin scored them. Times are local. Each night's date is the morning it ended. Periods count stretches of one stage; first_*_after_min counts from falling asleep.",
            ]
        }
    }

    func night(_ date: String, db: Database, settings: Settings, today: CalendarDate) throws -> Value {
        var result: [String: Value] = ["date": .string(date)]
        if let row = try Row.fetchOne(db, sql: "SELECT start_local, end_local, duration_s, score FROM sleep WHERE date = ?", arguments: [date]) {
            result["bedtime"] = Output.value(row[0] as DatabaseValue)
            result["wake"] = Output.value(row[1] as DatabaseValue)
            result["sleep_h"] = (row["duration_s"] as Double?).map { .double(($0 / 36).rounded() / 100) } ?? .null
            result["score"] = Output.value(row[3] as DatabaseValue)
        }
        let segments = try SleepTimeline.segments(db, night: date)
        guard !segments.isEmpty else {
            result["segments"] = []
            result["missing"] = .string(try timelineGap(date, db: db, settings: settings, today: today))
            return .object(result)
        }
        result["segments"] = .object([
            "columns": ["stage", "start", "end", "min"],
            "rows": .array(SleepTimeline.merged(segments).map { segment in
                [
                    .string(segment.stage.rawValue),
                    .string(String(segment.startLocal.prefix(16))),
                    .string(String(segment.endLocal.prefix(16))),
                    .double(Self.minutes(segment.seconds)),
                ]
            }),
        ])
        let summary = SleepTimeline.summary(segments)
        var totals: [String: Value] = [:]
        for stage in SleepStage.allCases {
            if let seconds = summary.seconds[stage] {
                totals["\(stage.rawValue)_min"] = .double(Self.minutes(seconds))
            }
        }
        totals["first_deep_after_min"] = summary.firstDeepAfterSeconds.map { .double(Self.minutes($0)) } ?? .null
        totals["first_rem_after_min"] = summary.firstREMAfterSeconds.map { .double(Self.minutes($0)) } ?? .null
        totals["awake_periods"] = .int(summary.awakePeriods)
        totals["longest_awake_min"] = .double(Self.minutes(summary.longestAwakeSeconds))
        totals["longest_sleep_min"] = .double(Self.minutes(summary.longestSleepSeconds))
        totals["deep_periods"] = .int(summary.deepPeriods)
        totals["rem_periods"] = .int(summary.remPeriods)
        totals["stage_changes"] = .int(summary.stageChanges)
        result["summary"] = .object(totals)
        return .object(result)
    }

    static func minutes(_ seconds: Int) -> Double {
        (Double(seconds) / 6).rounded() / 10
    }

    func timelineGap(_ date: String, db: Database, settings: Settings, today: CalendarDate) throws -> String {
        guard settings.connectWebEnabled else {
            return "Connect web is off, so FitVault has no stage timeline. It can be turned on in FitVault Settings › Connect web."
        }
        let downloaded = try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM raw_payload WHERE dataset = 'sleepStages' AND key = ?)", arguments: [date]) ?? false
        guard downloaded else {
            if let error = try String.fetchOne(db, sql: "SELECT last_error FROM sync_state WHERE dataset = 'sleepStages'") {
                return "Not downloaded yet. The last Connect web sync said: \(error)"
            }
            return "Not downloaded yet. It comes with the next sync."
        }
        let previous = CalendarDate(date).map { $0.adding(days: -1).description } ?? date
        let statuses = Set(try String.fetchAll(db, sql: "SELECT status FROM connect_web_restore WHERE date IN (?, ?)", arguments: [date, previous]))
        if statuses.contains("requested") {
            return "Garmin archived this night. FitVault asked Garmin to restore it, and it downloads with a coming sync."
        }
        if statuses.contains("unavailable") {
            return "Garmin archived this night and couldn't restore it."
        }
        guard let night = CalendarDate(date), night <= today.adding(days: -30) else {
            return "Garmin returned no stage timeline for this night."
        }
        guard settings.connectWebRestoreArchived else {
            return "Garmin archived this night. Restoring archived days is off in FitVault Settings › Connect web."
        }
        return "Garmin archived this night. FitVault restores \(settings.connectWebRestoresPerDay) archived days a day, newest first, and this night is still waiting."
    }
}
