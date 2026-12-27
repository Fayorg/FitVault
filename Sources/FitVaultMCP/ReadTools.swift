import FitVaultCore
import Foundation
import GarminPersonalAPI
import GRDB
import MCP

extension VaultTools {
    func overview() async throws -> Value {
        let today = today
        let zone = timeZone.identifier
        return try await reader.read { db in
            var coverage: [String: Value] = [:]
            for table in ["daily_summary", "sleep", "sleep_stage", "hrv", "weight", "heart_rate_daily", "steps_interval", "vo2max", "activity", "meal_log", "strength_log", "training_plan"] {
                guard try db.tableExists(table) else {
                    continue
                }
                coverage[table] = try Output.record(db, "SELECT COUNT(*) AS rows, MIN(date) AS first, MAX(date) AS last FROM \(table)")
            }
            return [
                "today": .string(today.description),
                "weekday": .string(Self.weekdayName(today)),
                "time_zone": .string(zone),
                "coverage": .object(coverage),
                "sync": try Output.table(db, "SELECT dataset, newest_synced, data_floor AS data_from, backfill_done, last_success_at, last_error FROM sync_state ORDER BY dataset"),
                "last_sync_run": try Output.record(db, "SELECT started_at, finished_at, mode, requests, records, errors, outcome FROM sync_run ORDER BY id DESC LIMIT 1"),
                "profile": try Output.table(db, "SELECT key, value, source, updated_at FROM profile ORDER BY key"),
                "active_goals": try Output.table(db, "SELECT id, kind, target, start_date, target_date, notes FROM goal WHERE active = 1 ORDER BY id"),
                "units": "Weights in kg, energy in kcal, distances in meters, durations in seconds unless the column name says _h or _min. Dates are local days.",
            ]
        }
    }

    static func weekdayName(_ date: CalendarDate) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "EEEE"
        return formatter.string(from: date.startOfDay(in: TimeZone(identifier: "UTC")!))
    }

    func dailyMetrics(_ arguments: Arguments) async throws -> Value {
        let range = try period(arguments, defaultDays: 14, maxDays: 366)
        return try await reader.read { db in
            try Output.table(db, VaultQueries.dailyMetrics, [range.from, range.to])
        }
    }

    func weeklySummary(_ arguments: Arguments) async throws -> Value {
        let weeks = min(max(try arguments.int("weeks") ?? 12, 1), 260)
        let end = try arguments.date("to", today: today) ?? today
        let firstWeek = end.adding(days: -7 * (weeks - 1)).description
        return try await reader.read { db in
            try Output.table(db, VaultQueries.weeks, [firstWeek, end.description])
        }
    }

    func weightTrend(_ arguments: Arguments) async throws -> Value {
        let range = try period(arguments, defaultDays: 180, maxDays: 3660)
        return try await reader.read { db in
            let first = try Row.fetchOne(db, sql: "SELECT date, avg7_kg, weight_kg FROM v_weight_daily WHERE date BETWEEN ? AND ? ORDER BY date LIMIT 1", arguments: [range.from, range.to])
            let last = try Row.fetchOne(db, sql: "SELECT date, avg7_kg, weight_kg FROM v_weight_daily WHERE date BETWEEN ? AND ? ORDER BY date DESC LIMIT 1", arguments: [range.from, range.to])
            var summary: [String: Value] = [:]
            if let first, let last {
                let firstDate: String = first["date"]
                let lastDate: String = last["date"]
                let firstWeight: Double = first["avg7_kg"] ?? first["weight_kg"]
                let lastWeight: Double = last["avg7_kg"] ?? last["weight_kg"]
                let days = (CalendarDate(firstDate)!...CalendarDate(lastDate)!).dayCount - 1
                summary["first"] = .object(["date": .string(firstDate), "avg7_kg": .double((firstWeight * 100).rounded() / 100)])
                summary["last"] = .object(["date": .string(lastDate), "avg7_kg": .double((lastWeight * 100).rounded() / 100)])
                summary["change_kg"] = .double(((lastWeight - firstWeight) * 100).rounded() / 100)
                if days >= 7 {
                    let perWeek = (lastWeight - firstWeight) / Double(days) * 7
                    summary["rate_kg_per_week"] = .double((perWeek * 1000).rounded() / 1000)
                    summary["rate_pct_bodyweight_per_week"] = .double((perWeek / firstWeight * 100 * 100).rounded() / 100)
                }
            }
            return [
                "period": ["from": .string(range.from), "to": .string(range.to)],
                "summary": .object(summary),
                "entries": try Output.table(db, "SELECT date, weight_kg, avg7_kg, delta_week_kg FROM v_weight_daily WHERE date BETWEEN ? AND ? ORDER BY date", [range.from, range.to]),
                "goals": try Output.table(db, "SELECT id, kind, target, start_date, target_date, notes FROM goal WHERE active = 1 AND (kind LIKE '%weight%' OR kind LIKE '%mass%') ORDER BY id"),
                "garmin_weight_goals": try Output.table(db, "SELECT * FROM weight_goal ORDER BY start_date DESC LIMIT 5"),
            ]
        }
    }

    func listActivities(_ arguments: Arguments) async throws -> Value {
        let range = try period(arguments, defaultDays: 30, maxDays: 36600)
        let limit = try limit(arguments, default: 50, max: 500)
        let type = arguments.string("type").map { "%\($0)%" }
        return try await reader.read { db in
            try Output.table(db, """
                SELECT id, date, start_local, type_key, name, ROUND(duration_s / 60.0, 1) AS duration_min,
                    ROUND(distance_m / 1000.0, 2) AS distance_km, kcal, avg_hr, max_hr, aerobic_te, anaerobic_te,
                    training_load, total_sets, total_reps
                FROM activity
                WHERE date BETWEEN ? AND ? AND (? IS NULL OR type_key LIKE ?)
                ORDER BY start_local DESC
                """, [range.from, range.to, type, type], limit: limit)
        }
    }

    func activityDetail(_ arguments: Arguments) async throws -> Value {
        guard let id = try arguments.int("id") else {
            throw ToolError("'id' is required.")
        }
        return try await reader.read { db in
            let activity = try Output.record(db, "SELECT * FROM activity WHERE id = ?", [id])
            guard !activity.isNull else {
                throw ToolError("No activity with id \(id).")
            }
            return [
                "activity": activity,
                "exercise_sets": try Output.table(db, "SELECT idx, category, sub_category, sets, reps, max_weight_kg, volume_kg, duration_s FROM exercise_set WHERE activity_id = ? ORDER BY idx", [id]),
                "workout_steps": try Output.table(db, "SELECT workout_name, step_idx, name, intensity, exercise_category, exercise_name, exercise_weight_value, weight_display_unit, duration_type, duration_value, target_type, target_value, notes FROM workout_step WHERE activity_id = ? ORDER BY workout_idx, step_idx", [id]),
                "strength_log": try Output.table(db, "SELECT id, exercise, set_number, reps, weight_kg, rpe, notes FROM strength_log WHERE activity_id = ? ORDER BY exercise, set_number", [id]),
                "has_fit_file": .bool(try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM activity_file WHERE activity_id = ?)", arguments: [id]) ?? false),
            ]
        }
    }

    func sleep(_ arguments: Arguments) async throws -> Value {
        let range = try period(arguments, defaultDays: 30, maxDays: 366)
        return try await reader.read { db in
            let timeline = try db.tableExists("sleep_stage") ? "EXISTS(SELECT 1 FROM sleep_stage t WHERE t.date = sleep.date)" : "0"
            return [
                "nights": try Output.table(db, """
                    SELECT date, start_local, end_local, ROUND(duration_s / 3600.0, 2) AS sleep_h, ROUND(deep_s / 3600.0, 2) AS deep_h,
                        ROUND(light_s / 3600.0, 2) AS light_h, ROUND(rem_s / 3600.0, 2) AS rem_h, ROUND(awake_s / 60.0) AS awake_min,
                        score, score_qualifier, avg_hr, avg_stress, avg_respiration, avg_spo2, feedback, \(timeline) AS timeline
                    FROM sleep WHERE date BETWEEN ? AND ? ORDER BY date
                    """, [range.from, range.to]),
                "average": try Output.record(db, """
                    SELECT COUNT(*) AS nights, ROUND(AVG(duration_s) / 3600.0, 2) AS sleep_h, ROUND(AVG(deep_s) / 3600.0, 2) AS deep_h,
                        ROUND(AVG(rem_s) / 3600.0, 2) AS rem_h, ROUND(AVG(score), 1) AS score
                    FROM sleep WHERE date BETWEEN ? AND ?
                    """, [range.from, range.to]),
            ]
        }
    }

    func nutritionLog(_ arguments: Arguments) async throws -> Value {
        let range = try period(arguments, defaultDays: 7, maxDays: 366)
        return try await reader.read { db in
            [
                "daily_totals": try Output.table(db, "SELECT date, kcal, protein_g, carbs_g, fat_g, manual_entries, has_garmin_log FROM v_nutrition_daily WHERE date BETWEEN ? AND ? ORDER BY date", [range.from, range.to]),
                "meals": try Output.table(db, "SELECT id, date, time, meal, description, kcal, protein_g, carbs_g, fat_g, fiber_g FROM meal_log WHERE date BETWEEN ? AND ? ORDER BY date, time, id", [range.from, range.to]),
                "garmin_food_log": try Output.table(db, "SELECT date, meal, food_name, servings, kcal, protein_g, carbs_g, fat_g FROM food_log WHERE date BETWEEN ? AND ? ORDER BY date, idx", [range.from, range.to]),
                "targets": try Output.table(db, "SELECT id, kind, target, target_date FROM goal WHERE active = 1 AND (kind LIKE '%kcal%' OR kind LIKE '%calorie%' OR kind LIKE '%protein%' OR kind LIKE '%carb%' OR kind LIKE '%fat%') ORDER BY id"),
            ]
        }
    }

    func strengthLog(_ arguments: Arguments) async throws -> Value {
        let range = try period(arguments, defaultDays: 90, maxDays: 3660)
        let exercise = arguments.string("exercise").map { "%\($0)%" }
        return try await reader.read { db in
            [
                "summary": try Output.table(db, """
                    SELECT exercise, COUNT(*) AS sets, SUM(reps) AS reps, MAX(weight_kg) AS best_weight_kg,
                        ROUND(MAX(weight_kg * (1 + reps / 30.0)), 1) AS best_e1rm_kg, ROUND(SUM(reps * weight_kg), 1) AS volume_kg,
                        MIN(date) AS first_date, MAX(date) AS last_date
                    FROM strength_log
                    WHERE date BETWEEN ? AND ? AND (? IS NULL OR exercise LIKE ?)
                    GROUP BY exercise ORDER BY exercise
                    """, [range.from, range.to, exercise, exercise]),
                "sets": try Output.table(db, """
                    SELECT id, date, exercise, set_number, reps, weight_kg, rpe, activity_id, notes
                    FROM strength_log
                    WHERE date BETWEEN ? AND ? AND (? IS NULL OR exercise LIKE ?)
                    ORDER BY date DESC, exercise, set_number
                    """, [range.from, range.to, exercise, exercise], limit: 1000),
                "watch_sets": try Output.table(db, """
                    SELECT a.date, e.activity_id, e.category, e.sub_category, e.sets, e.reps, e.max_weight_kg, e.volume_kg
                    FROM exercise_set e JOIN activity a ON a.id = e.activity_id
                    WHERE a.date BETWEEN ? AND ? AND (? IS NULL OR e.category LIKE ? OR e.sub_category LIKE ?)
                    ORDER BY a.date DESC, e.activity_id, e.idx
                    """, [range.from, range.to, exercise, exercise, exercise], limit: 1000),
            ]
        }
    }

    func coachingContext() async throws -> Value {
        let today = today
        let past = today.adding(days: -7).description
        let ahead = today.adding(days: 14).description
        let week = today.adding(days: 7).description
        return try await reader.read { db in
            [
                "today": .string(today.description),
                "weekday": .string(Self.weekdayName(today)),
                "goals": try Output.table(db, "SELECT id, kind, target, start_date, target_date, notes FROM goal WHERE active = 1 ORDER BY id"),
                "training_plan": try Output.table(db, "SELECT id, date, title, focus, status, status_notes, details_md FROM training_plan WHERE date BETWEEN ? AND ? ORDER BY date, id", [past, ahead]),
                "meal_plan": try Output.table(db, "SELECT id, date, meal, title, kcal, protein_g, carbs_g, fat_g FROM meal_plan WHERE date BETWEEN ? AND ? ORDER BY date, meal", [today.description, week]),
                "grocery_list": try Output.record(db, "SELECT id, week_start, items_md FROM grocery_list ORDER BY week_start DESC, id DESC LIMIT 1"),
                "recent_notes": try Output.table(db, "SELECT id, date, text, tags FROM note ORDER BY date DESC, id DESC LIMIT 15"),
                "latest_weight": try Output.record(db, "SELECT date, weight_kg, avg7_kg, delta_week_kg FROM v_weight_daily ORDER BY date DESC LIMIT 1"),
                "profile": try Output.table(db, "SELECT key, value FROM profile ORDER BY key"),
            ]
        }
    }

    static let schemaNotes: Value = [
        "units": "kg, kcal, meters, seconds, ms for HRV; _h and _min columns are hours and minutes. Dates are local YYYY-MM-DD.",
        "layers": "raw_payload keeps the original Garmin JSON (dataset, key, date, body). Normalized tables hold the common fields. goal, training_plan, meal_plan, grocery_list, note, meal_log and strength_log are coaching tables written through the tools.",
        "views": "v_weight_daily: last weigh-in per day with a 7-day average. v_nutrition_daily: meal_log plus Garmin food logs per day. v_week: Monday-to-Sunday weekly rollup.",
        "sleep_stage": "Sleep stage timeline from Garmin Connect web (unofficial, only filled when the user turned it on): one row per stretch of deep, light, rem or awake, in order, with GMT and local start and end and duration_s. date is the night's date (the morning it ended) and joins sleep.date; per-stage sums match sleep.deep_s, light_s, rem_s and awake_s. The full Garmin answer, with heart rate, stress, Body Battery, HRV, respiration and movement during the night, is in raw_payload with dataset 'sleepStages'. Garmin archives nights after a few months; archived nights come back as the restore in connect_web_restore reaches them.",
        "steps_interval": "15-minute step buckets from Garmin Connect web (unofficial, only filled when the user turned it on). date is the local day; sum steps by date to match daily_summary.steps. Around DST changes Garmin's adjacent days can share an hour of buckets, so sum per date, not across a GMT range spanning two days. Days Garmin returned no steps for have no rows; their raw JSON is in raw_payload with dataset 'stepsIntraday'. Garmin archives this data after a few months; archived days are restored a few per day while restore is on, and connect_web_restore tracks that.",
    ]

    func describeSchema() async throws -> Value {
        try await reader.read { db in
            let objects = try Row.fetchAll(db, sql: """
                SELECT name, type FROM sqlite_master
                WHERE type IN ('table', 'view') AND name NOT LIKE 'sqlite_%' AND name NOT LIKE 'grdb_%'
                ORDER BY type, name
                """)
            var tables: [String: Value] = [:]
            for object in objects {
                let name: String = object["name"]
                let type: String = object["type"]
                let columns = try Row.fetchAll(db, sql: "SELECT name, type FROM pragma_table_info(?)", arguments: [name]).map { column -> Value in
                    let columnName: String = column["name"]
                    let columnType: String = column["type"] ?? ""
                    return .string(columnType.isEmpty ? columnName : "\(columnName) \(columnType)")
                }
                tables[name] = ["kind": .string(type), "columns": .array(columns)]
            }
            return ["notes": Self.schemaNotes, "objects": .object(tables)]
        }
    }

    func checkedSQL(_ arguments: Arguments) throws -> String {
        let sql = try arguments.requiredString("sql")
        let keyword = sql.drop { $0.isWhitespace || $0 == "(" }.prefix(6).uppercased()
        guard keyword.hasPrefix("SELECT") || keyword.hasPrefix("WITH") else {
            throw ToolError("Only SELECT queries are allowed.")
        }
        guard sql.range(of: #"\b(ATTACH|DETACH|PRAGMA)\b"#, options: [.regularExpression, .caseInsensitive]) == nil else {
            throw ToolError("ATTACH, DETACH and PRAGMA are not allowed.")
        }
        try LocationPrivacy.check(sql, sharing: locationSharing.isOn)
        return sql
    }

    func runSQL(_ arguments: Arguments) async throws -> Value {
        let sql = try checkedSQL(arguments)
        let limit = try limit(arguments, default: 500, max: 2000)
        let reader = reader
        return try await withTimeout(sqlTimeout) {
            try await reader.read { db in
                let statement = try db.makeStatement(sql: sql)
                guard statement.isReadonly else {
                    throw ToolError("Only read-only queries are allowed.")
                }
                return try Output.table(db, sql, limit: limit)
            }
        }
    }

    func recovery(_ arguments: Arguments) async throws -> Value {
        let range = try period(arguments, defaultDays: 14, maxDays: 366)
        return try await reader.read { db in
            [
                "days": try Output.table(db, """
                    WITH RECURSIVE days(date) AS (
                        SELECT ? UNION ALL SELECT date(date, '+1 day') FROM days WHERE date < ?
                    )
                    SELECT
                        d.date,
                        ROUND(sl.duration_s / 3600.0, 2) AS sleep_h,
                        ROUND(sl.deep_s / 3600.0, 2) AS deep_h,
                        ROUND(sl.rem_s / 3600.0, 2) AS rem_h,
                        sl.score AS sleep_score,
                        h.last_night_avg_ms AS hrv_ms,
                        h.baseline_low_ms AS hrv_baseline_low_ms,
                        h.baseline_high_ms AS hrv_baseline_high_ms,
                        h.status AS hrv_status,
                        s.resting_hr,
                        r.resting_7d_avg_bpm AS resting_hr_7d_avg,
                        s.stress_avg,
                        s.body_battery_max,
                        s.body_battery_min,
                        s.body_battery_charged,
                        s.body_battery_drained
                    FROM days d
                    LEFT JOIN sleep sl ON sl.date = d.date
                    LEFT JOIN hrv h ON h.date = d.date
                    LEFT JOIN daily_summary s ON s.date = d.date
                    LEFT JOIN heart_rate_daily r ON r.date = d.date
                    ORDER BY d.date
                    """, [range.from, range.to]),
                "averages": try Output.record(db, """
                    SELECT
                        (SELECT ROUND(AVG(duration_s) / 3600.0, 2) FROM sleep WHERE date BETWEEN ?1 AND ?2) AS sleep_h,
                        (SELECT ROUND(AVG(score), 1) FROM sleep WHERE date BETWEEN ?1 AND ?2) AS sleep_score,
                        (SELECT ROUND(AVG(last_night_avg_ms), 1) FROM hrv WHERE date BETWEEN ?1 AND ?2) AS hrv_ms,
                        (SELECT ROUND(AVG(resting_hr), 1) FROM daily_summary WHERE date BETWEEN ?1 AND ?2) AS resting_hr,
                        (SELECT ROUND(AVG(stress_avg), 1) FROM daily_summary WHERE date BETWEEN ?1 AND ?2) AS stress_avg
                    """, [range.from, range.to]),
            ]
        }
    }

    func trainingPlan(_ arguments: Arguments) async throws -> Value {
        let today = today
        let end = try arguments.date("to", today: today) ?? today.adding(days: 14)
        let start = try arguments.date("from", today: today) ?? today.adding(days: -7)
        guard start <= end, (start...end).dayCount <= 366 else {
            throw ToolError("Use a range of at most 366 days with 'from' before 'to'.")
        }
        return try await reader.read { db in
            try Output.table(db, "SELECT id, date, title, focus, status, status_notes, details_md, created_by FROM training_plan WHERE date BETWEEN ? AND ? ORDER BY date, id", [start.description, end.description])
        }
    }

    func profileResource() async throws -> Value {
        try await reader.read { db in
            [
                "profile": try Output.table(db, "SELECT key, value, source, updated_at FROM profile ORDER BY key"),
                "goals": try Output.table(db, "SELECT id, kind, target, start_date, target_date, notes FROM goal WHERE active = 1 ORDER BY id"),
                "latest_weight": try Output.record(db, "SELECT date, weight_kg, avg7_kg, delta_week_kg FROM v_weight_daily ORDER BY date DESC LIMIT 1"),
            ]
        }
    }
}
