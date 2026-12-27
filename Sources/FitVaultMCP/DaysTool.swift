import FitVaultCore
import Foundation
import GRDB
import MCP

struct DayColumns {
    let source: String
    let day: [String]
    let week: [String]
}

extension VaultTools {
    static let week = "date(d.date, '-6 days', 'weekday 1')"
    static let comparable: [DataKind] = [.sleep, .heartRate, .stress, .steps, .weight, .activities, .food]

    static let dayColumns: [DataKind: [DayColumns]] = [
        .sleep: [DayColumns(
            source: "SELECT date, duration_s / 3600.0 AS sleep_h, score AS sleep_score FROM sleep",
            day: ["ROUND(sleep_h, 2) AS sleep_h", "sleep_score"],
            week: ["ROUND(AVG(sleep_h), 2) AS avg_sleep_h", "ROUND(AVG(sleep_score), 1) AS avg_sleep_score"]
        )],
        .heartRate: [
            DayColumns(
                source: "SELECT date, resting_hr FROM daily_summary",
                day: ["resting_hr"],
                week: ["ROUND(AVG(resting_hr), 1) AS avg_resting_hr"]
            ),
            DayColumns(
                source: "SELECT date, last_night_avg_ms AS hrv_ms, status AS hrv_status FROM hrv",
                day: ["hrv_ms", "hrv_status"],
                week: ["ROUND(AVG(hrv_ms), 1) AS avg_hrv_ms"]
            ),
        ],
        .stress: [DayColumns(
            source: "SELECT date, stress_avg, body_battery_max, body_battery_min FROM daily_summary",
            day: ["stress_avg", "body_battery_max", "body_battery_min"],
            week: ["ROUND(AVG(stress_avg), 1) AS avg_stress", "ROUND(AVG(body_battery_max), 1) AS avg_body_battery_max"]
        )],
        .steps: [DayColumns(
            source: "SELECT date, steps, total_kcal AS kcal_burned, active_kcal, intensity_minutes_moderate AS moderate_min, intensity_minutes_vigorous AS vigorous_min FROM daily_summary",
            day: ["steps", "kcal_burned", "active_kcal", "moderate_min", "vigorous_min"],
            week: ["ROUND(AVG(steps)) AS avg_steps", "ROUND(AVG(kcal_burned)) AS avg_kcal_burned", "SUM(moderate_min) AS moderate_min", "SUM(vigorous_min) AS vigorous_min"]
        )],
        .weight: [DayColumns(
            source: "SELECT date, weight_kg, avg7_kg AS weight_avg7_kg FROM v_weight_daily",
            day: ["weight_kg", "weight_avg7_kg"],
            week: ["ROUND(AVG(weight_kg), 2) AS avg_weight_kg", "ROUND(AVG(weight_kg) - LAG(AVG(weight_kg)) OVER (ORDER BY \(week)), 2) AS weight_change_kg"]
        )],
        .activities: [
            DayColumns(
                source: "SELECT date, GROUP_CONCAT(type_key, ',') AS activities, COUNT(*) AS sessions, SUM(type_key LIKE '%strength%') AS strength_sessions, SUM(duration_s) / 60.0 AS training_min FROM activity GROUP BY date",
                day: ["activities", "ROUND(training_min, 1) AS training_min"],
                week: ["COALESCE(SUM(sessions), 0) AS sessions", "COALESCE(SUM(strength_sessions), 0) AS strength_sessions", "ROUND(COALESCE(SUM(training_min), 0), 1) AS training_min"]
            ),
            DayColumns(
                source: "SELECT date, SUM(reps * weight_kg) AS strength_volume_kg FROM strength_log GROUP BY date",
                day: ["ROUND(strength_volume_kg, 1) AS strength_volume_kg"],
                week: ["ROUND(COALESCE(SUM(strength_volume_kg), 0), 1) AS strength_volume_kg"]
            ),
        ],
        .food: [DayColumns(
            source: "SELECT date, kcal AS kcal_eaten, protein_g, carbs_g, fat_g FROM v_nutrition_daily",
            day: ["kcal_eaten", "protein_g", "carbs_g", "fat_g"],
            week: ["ROUND(AVG(kcal_eaten)) AS avg_kcal_eaten", "ROUND(AVG(protein_g), 1) AS avg_protein_g", "COUNT(kcal_eaten) AS days_with_food"]
        )],
    ]

    func byWeek(_ arguments: Arguments) throws -> Bool {
        switch arguments.string("by")?.lowercased() {
        case nil, "day": return false
        case "week": return true
        default: throw ToolError("'by' must be day or week.")
        }
    }

    func comparedKinds(_ arguments: Arguments) throws -> [DataKind] {
        let names = Self.comparable.map(\.rawValue).joined(separator: ", ")
        let kinds = try arguments.strings("data").map { name -> DataKind in
            guard let kind = DataKind(rawValue: name), Self.comparable.contains(kind) else {
                throw ToolError("'data' can list \(names).")
            }
            return kind
        }
        guard !kinds.isEmpty else {
            throw ToolError("'data' needs at least one of \(names).")
        }
        return Self.comparable.filter(kinds.contains)
    }

    func readDays(_ arguments: Arguments) async throws -> Value {
        let columns = try comparedKinds(arguments).flatMap { Self.dayColumns[$0] ?? [] }
        let range = try range(of: "read_days", arguments)
        let joins = columns.enumerated().map { index, item in
            "LEFT JOIN (\(item.source)) s\(index) ON s\(index).date = d.date"
        }.joined(separator: "\n")
        let sql: String
        if try byWeek(arguments) {
            sql = """
                \(Self.days)
                SELECT \(Self.week) AS week_start, \(columns.flatMap(\.week).joined(separator: ", "))
                FROM days d
                \(joins)
                GROUP BY week_start ORDER BY week_start
                """
        } else {
            sql = "\(Self.days)\nSELECT d.date, \(columns.flatMap(\.day).joined(separator: ", "))\nFROM days d\n\(joins)\nORDER BY d.date"
        }
        return try await reader.read { db in
            try Output.table(db, sql, [range.from, range.to])
        }
    }
}
