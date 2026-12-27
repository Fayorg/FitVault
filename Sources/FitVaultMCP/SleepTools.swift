import FitVaultCore
import Foundation
import GarminPersonalAPI
import GRDB
import MCP

extension VaultTools {
    func stages(of date: String, db: Database, settings: Settings, today: CalendarDate) throws -> Value {
        var result: [String: Value] = ["date": .string(date)]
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
            return "Connect web is off, so FitVault has no stage timeline. It can be turned on in FitVault Settings › Account."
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
            return "Garmin archived this night. Restoring archived days is off in FitVault Settings › Account."
        }
        return "Garmin archived this night. FitVault restores \(settings.connectWebRestoresPerDay) archived days a day, newest first, and this night is still waiting."
    }
}
