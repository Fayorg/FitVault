import FitVaultCore
import Foundation
import GarminPersonalAPI
import GRDB
import MCP

extension VaultTools {
    static let coverage: [(name: String, table: String, sql: String)] = [
        ("sleep", "sleep", "SELECT date FROM sleep"),
        ("sleep_stages", "sleep_stage", "SELECT DISTINCT date FROM sleep_stage"),
        ("heart_rate", "daily_summary", "SELECT date FROM daily_summary WHERE resting_hr IS NOT NULL UNION SELECT date FROM hrv"),
        ("stress", "daily_summary", "SELECT date FROM daily_summary WHERE stress_avg IS NOT NULL OR body_battery_max IS NOT NULL"),
        ("steps", "daily_summary", "SELECT date FROM daily_summary WHERE steps IS NOT NULL"),
        ("steps_during_day", "steps_interval", "SELECT DISTINCT date FROM steps_interval"),
        ("weight", "weight", "SELECT DISTINCT date FROM weight"),
        ("activities", "activity", "SELECT DISTINCT date FROM activity WHERE date IS NOT NULL UNION SELECT date FROM strength_log"),
        ("food", "meal_log", "SELECT date FROM meal_log UNION SELECT date FROM nutrition_daily"),
        ("training_plan", "training_plan", "SELECT DISTINCT date FROM training_plan"),
    ]

    func overview() async throws -> Value {
        let today = today
        let zone = timeZone.identifier
        return try await reader.read { db in
            var data: [String: Value] = [:]
            for entry in Self.coverage where try db.tableExists(entry.table) {
                data[entry.name] = try Output.record(db, "SELECT COUNT(*) AS days, MIN(date) AS first, MAX(date) AS last FROM (\(entry.sql))")
            }
            let problems = try Row.fetchAll(db, sql: "SELECT dataset, last_error FROM sync_state WHERE last_error IS NOT NULL ORDER BY dataset").compactMap { row -> Value? in
                guard let dataset = Dataset(rawValue: row["dataset"]), dataset != .womensHealth else {
                    return nil
                }
                return ["data": .string(dataset.title), "error": Output.value(row["last_error"])]
            }
            return [
                "today": .string(today.description),
                "weekday": .string(Self.weekdayName(today)),
                "time_zone": .string(zone),
                "data": .object(data),
                "last_sync": try Output.record(db, "SELECT started_at, finished_at, outcome FROM sync_run ORDER BY id DESC LIMIT 1"),
                "sync_problems": .array(problems),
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

    func readSleep(_ arguments: Arguments) async throws -> Value {
        let range = try await sleepRange(arguments)
        let withStages = arguments.bool("stages") ?? false
        let settings = settings()
        let today = today
        return try await reader.read { db in
            let hasStages = try db.tableExists("sleep_stage")
            let flag = hasStages ? "EXISTS(SELECT 1 FROM sleep_stage t WHERE t.date = sleep.date)" : "0"
            var result: [String: Value] = [
                "nights": try Output.table(db, """
                    SELECT date, start_local, end_local, ROUND(duration_s / 3600.0, 2) AS sleep_h, ROUND(deep_s / 3600.0, 2) AS deep_h,
                        ROUND(light_s / 3600.0, 2) AS light_h, ROUND(rem_s / 3600.0, 2) AS rem_h, ROUND(awake_s / 60.0) AS awake_min, awake_count,
                        ROUND(nap_s / 60.0) AS nap_min, ROUND(need_minutes / 60.0, 2) AS need_h, score, score_qualifier, avg_hr, avg_stress,
                        avg_respiration, avg_spo2, lowest_spo2, feedback, \(flag) AS has_stages
                    FROM sleep WHERE date BETWEEN ? AND ? ORDER BY date
                    """, [range.from, range.to]),
                "average": try Output.record(db, """
                    SELECT COUNT(*) AS nights, ROUND(AVG(duration_s) / 3600.0, 2) AS sleep_h, ROUND(AVG(deep_s) / 3600.0, 2) AS deep_h,
                        ROUND(AVG(rem_s) / 3600.0, 2) AS rem_h, ROUND(AVG(score), 1) AS score
                    FROM sleep WHERE date BETWEEN ? AND ?
                    """, [range.from, range.to]),
            ]
            guard withStages else {
                return .object(result)
            }
            let nights = try String.fetchAll(
                db,
                sql: hasStages
                    ? "SELECT date FROM sleep WHERE date BETWEEN ?1 AND ?2 UNION SELECT DISTINCT date FROM sleep_stage WHERE date BETWEEN ?1 AND ?2 ORDER BY date"
                    : "SELECT date FROM sleep WHERE date BETWEEN ?1 AND ?2 ORDER BY date",
                arguments: [range.from, range.to]
            )
            result["stages"] = .array(try nights.map { try stages(of: $0, db: db, settings: settings, today: today) })
            result["about_stages"] = "deep, light, rem and awake, as Garmin scored them. Times are local. Each night's date is the morning it ended. Periods count stretches of one stage; first_*_after_min counts from falling asleep."
            return .object(result)
        }
    }

    func readHeartRate(_ arguments: Arguments) async throws -> Value {
        let range = try range(of: "read_heart_rate", arguments)
        let minutes = try curveMinutes(arguments)
        return try await reader.read { db in
            var result: [String: Value] = [
                "days": try Output.table(db, """
                    \(Self.days)
                    SELECT d.date, s.resting_hr, r.resting_7d_avg_bpm AS resting_hr_7d_avg, s.min_hr, s.max_hr,
                        h.last_night_avg_ms AS hrv_ms, h.last_night_5min_high_ms AS hrv_5min_high_ms, h.weekly_avg_ms AS hrv_weekly_avg_ms,
                        h.baseline_low_ms AS hrv_baseline_low_ms, h.baseline_high_ms AS hrv_baseline_high_ms, h.status AS hrv_status,
                        s.spo2_avg, s.respiration_avg
                    FROM days d
                    LEFT JOIN daily_summary s ON s.date = d.date
                    LEFT JOIN heart_rate_daily r ON r.date = d.date
                    LEFT JOIN hrv h ON h.date = d.date
                    ORDER BY d.date
                    """, [range.from, range.to]),
                "average": try Output.record(db, """
                    SELECT
                        (SELECT ROUND(AVG(resting_hr), 1) FROM daily_summary WHERE date BETWEEN ?1 AND ?2) AS resting_hr,
                        (SELECT ROUND(AVG(last_night_avg_ms), 1) FROM hrv WHERE date BETWEEN ?1 AND ?2) AS hrv_ms
                    """, [range.from, range.to]),
            ]
            if let minutes {
                result["during_day"] = .array(try range.days.map { day in
                    Self.curves(on: day, [
                        ("heart_rate", Self.table(try DayCurve.heartRate(db, on: day, everyMinutes: minutes))),
                        ("hrv", Self.table(try DayCurve.hrv(db, on: day))),
                        ("blood_oxygen", Self.table(try DayCurve.bloodOxygen(db, on: day))),
                    ])
                })
            }
            return .object(result)
        }
    }

    func readStress(_ arguments: Arguments) async throws -> Value {
        let range = try range(of: "read_stress", arguments)
        let minutes = try curveMinutes(arguments)
        return try await reader.read { db in
            var result: [String: Value] = [
                "days": try Output.table(db, """
                    \(Self.days)
                    SELECT d.date, s.stress_avg, s.stress_max, s.stress_qualifier, ROUND(s.stress_rest_s / 3600.0, 2) AS rest_h,
                        ROUND(s.stress_low_s / 3600.0, 2) AS low_stress_h, ROUND(s.stress_medium_s / 3600.0, 2) AS medium_stress_h,
                        ROUND(s.stress_high_s / 3600.0, 2) AS high_stress_h, s.body_battery_max, s.body_battery_min,
                        s.body_battery_charged, s.body_battery_drained, s.body_battery_end
                    FROM days d LEFT JOIN daily_summary s ON s.date = d.date
                    ORDER BY d.date
                    """, [range.from, range.to]),
                "average": try Output.record(db, """
                    SELECT ROUND(AVG(stress_avg), 1) AS stress_avg, ROUND(AVG(body_battery_max), 1) AS body_battery_max, ROUND(AVG(body_battery_min), 1) AS body_battery_min
                    FROM daily_summary WHERE date BETWEEN ? AND ?
                    """, [range.from, range.to]),
            ]
            if let minutes {
                result["during_day"] = .array(try range.days.map { day in
                    Self.curves(on: day, [("body_battery", Self.table(try DayCurve.bodyBattery(db, on: day, everyMinutes: minutes)))])
                })
            }
            return .object(result)
        }
    }

    func readSteps(_ arguments: Arguments) async throws -> Value {
        let range = try range(of: "read_steps", arguments)
        let minutes = try curveMinutes(arguments)
        return try await reader.read { db in
            var result: [String: Value] = [
                "days": try Output.table(db, """
                    \(Self.days)
                    SELECT d.date, s.steps, s.step_goal, s.distance_m, s.floors_ascended, s.floors_descended, s.total_kcal AS kcal_burned,
                        s.active_kcal, s.bmr_kcal AS resting_kcal, s.intensity_minutes_moderate AS moderate_min, s.intensity_minutes_vigorous AS vigorous_min
                    FROM days d LEFT JOIN daily_summary s ON s.date = d.date
                    ORDER BY d.date
                    """, [range.from, range.to]),
                "average": try Output.record(db, """
                    SELECT ROUND(AVG(steps)) AS steps, ROUND(AVG(total_kcal)) AS kcal_burned, ROUND(AVG(active_kcal)) AS active_kcal
                    FROM daily_summary WHERE date BETWEEN ? AND ?
                    """, [range.from, range.to]),
            ]
            if minutes != nil {
                result["during_day"] = .array(try range.days.map { day in
                    let steps = try Output.table(db, "SELECT substr(start_local, 12, 5) AS time, steps FROM steps_interval WHERE date = ? AND steps > 0 ORDER BY start_gmt", [day.description])
                    return Self.curves(on: day, [("steps", Self.isEmpty(steps) ? Value?.none : steps)])
                })
                result["about_during_day"] = "Steps per 15 minutes, without the quarters that had none. Needs Garmin Connect web in FitVault."
            }
            return .object(result)
        }
    }

    func readWeight(_ arguments: Arguments) async throws -> Value {
        let range = try range(of: "read_weight", arguments)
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
                "body_composition": try Output.table(db, """
                    SELECT date, body_fat_pct, muscle_mass_kg, bone_mass_kg, body_water_pct, visceral_fat, bmi FROM weight
                    WHERE date BETWEEN ? AND ? AND COALESCE(body_fat_pct, muscle_mass_kg, body_water_pct) IS NOT NULL ORDER BY ts_gmt
                    """, [range.from, range.to]),
                "garmin_weight_goals": try Output.table(db, "SELECT start_date, end_date, goal_kg, goal_type FROM weight_goal ORDER BY start_date DESC LIMIT 5"),
            ]
        }
    }

    func listActivities(_ arguments: Arguments) async throws -> Value {
        let range = try range(of: "list_activities", arguments)
        let limit = try limit(arguments, default: 50, max: 500)
        let type = arguments.string("type").map { "%\($0)%" }
        let name = settings().shareLocationWithAI ? "name, " : ""
        return try await reader.read { db in
            try Output.table(db, """
                SELECT id, date, start_local, type_key, \(name)ROUND(duration_s / 60.0, 1) AS duration_min,
                    ROUND(distance_m / 1000.0, 2) AS distance_km, kcal, avg_hr, max_hr, aerobic_te, anaerobic_te,
                    training_load, total_sets, total_reps
                FROM activity
                WHERE date BETWEEN ? AND ? AND (? IS NULL OR type_key LIKE ?)
                ORDER BY start_local DESC
                """, [range.from, range.to, type, type], limit: limit)
        }
    }

    func readStrength(_ arguments: Arguments) async throws -> Value {
        let range = try range(of: "read_strength", arguments)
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

    func readFood(_ arguments: Arguments) async throws -> Value {
        let range = try range(of: "read_food", arguments)
        return try await reader.read { db in
            [
                "daily_totals": try Output.table(db, "SELECT date, kcal, protein_g, carbs_g, fat_g, manual_entries, has_garmin_log FROM v_nutrition_daily WHERE date BETWEEN ? AND ? ORDER BY date", [range.from, range.to]),
                "meals": try Output.table(db, "SELECT id, date, time, meal, description, kcal, protein_g, carbs_g, fat_g, fiber_g FROM meal_log WHERE date BETWEEN ? AND ? ORDER BY date, time, id", [range.from, range.to]),
                "garmin_food_log": try Output.table(db, "SELECT date, meal, food_name, servings, kcal, protein_g, carbs_g, fat_g FROM food_log WHERE date BETWEEN ? AND ? ORDER BY date, idx", [range.from, range.to]),
                "water": try Output.table(db, "SELECT date, hydration_ml AS drunk_ml, hydration_goal_ml AS goal_ml FROM daily_summary WHERE date BETWEEN ? AND ? AND hydration_ml > 0 ORDER BY date", [range.from, range.to]),
            ]
        }
    }

    func readGoals(_ arguments: Arguments) async throws -> Value {
        let past = arguments.bool("include_past") ?? false
        return try await reader.read { db in
            try Output.table(db, "SELECT id, kind, target, start_date, target_date, notes, active FROM goal WHERE active = 1 OR ? ORDER BY active DESC, id", [past])
        }
    }

    func readTrainingPlan(_ arguments: Arguments) async throws -> Value {
        let range = try range(of: "read_training_plan", arguments)
        return try await reader.read { db in
            try Output.table(db, "SELECT id, date, title, focus, status, status_notes, details_md, created_by FROM training_plan WHERE date BETWEEN ? AND ? ORDER BY date, id", [range.from, range.to])
        }
    }

    func readMealPlan(_ arguments: Arguments) async throws -> Value {
        let range = try range(of: "read_meal_plan", arguments)
        return try await reader.read { db in
            [
                "meals": try Output.table(db, "SELECT id, date, meal, title, recipe_md, kcal, protein_g, carbs_g, fat_g FROM meal_plan WHERE date BETWEEN ? AND ? ORDER BY date, id", [range.from, range.to]),
                "grocery_lists": try Output.table(db, "SELECT id, week_start, items_md FROM grocery_list WHERE week_start BETWEEN ? AND ? ORDER BY week_start, id", [range.first.monday.description, range.to]),
            ]
        }
    }

    func readNotes(_ arguments: Arguments) async throws -> Value {
        let range = try range(of: "read_notes", arguments)
        let tag = arguments.string("tag").map { "%,\($0.lowercased().replacingOccurrences(of: " ", with: "")),%" }
        return try await reader.read { db in
            try Output.table(db, """
                SELECT id, date, text, tags FROM note
                WHERE date BETWEEN ? AND ? AND (? IS NULL OR ',' || REPLACE(LOWER(COALESCE(tags, '')), ' ', '') || ',' LIKE ?)
                ORDER BY date DESC, id DESC
                """, [range.from, range.to, tag, tag], limit: 200)
        }
    }

    func readProfile() async throws -> Value {
        try await reader.read { db in
            let zones = try Data.fetchOne(db, sql: "SELECT body FROM raw_payload WHERE dataset = 'heartRateZones' AND key = 'current'")
            return [
                "profile": try Output.table(db, "SELECT key, value, updated_at FROM profile ORDER BY key"),
                "vo2max": try Output.table(db, """
                    SELECT date AS since, sport, value FROM (SELECT date, sport, value, LAG(value) OVER (PARTITION BY sport ORDER BY date) AS before FROM vo2max)
                    WHERE before IS NULL OR before <> value ORDER BY date DESC, sport
                    """, limit: 50),
                "heart_rate_zones": zones.flatMap { try? JSONDecoder().decode(Value.self, from: $0) } ?? .null,
            ]
        }
    }

    static let schemaNotes: Value = [
        "period": "run_sql fills these tables only with the days from 'from' to 'to'. goal, profile, vo2max, raw_profile, raw_heart_rate_zones, raw_fitness_age and raw_vo2max have no period and are always complete.",
        "units": "kg, kcal, meters, seconds, ms for HRV; _h and _min columns are hours and minutes. Dates are local YYYY-MM-DD.",
        "data": "What the user is asked for when a query reads the table. In tables with several kinds, columns are grouped by kind: name only the ones you need. * and COUNT(*) ask for all of them.",
        "raw_tables": "Garmin's original JSON, one row per day in body. Use json_extract and json_each. Prefer the other tables, which hold the common fields. raw_activity_details and raw_activity_workouts have one row per activity.",
        "places": "activity.name is empty, and Garmin's JSON has no activity names, places or coordinates, unless the user shares GPS locations in FitVault Settings.",
        "coaching_tables": "goal, training_plan, meal_plan, grocery_list, note, meal_log and strength_log are written through the tools.",
        "summaries": "v_weight_daily: last weigh-in per day with a 7-day average. v_nutrition_daily: meal_log plus Garmin food logs per day. v_week: whole Monday-to-Sunday weeks, so the period starts on a Monday. All are calculated before the period is cut out.",
        "sleep_stage": "Sleep stage timeline from Garmin Connect web (unofficial, only filled when the user turned it on): one row per stretch of deep, light, rem or awake, in order, with GMT and local start and end and duration_s. date is the night's date (the morning it ended) and joins sleep.date; per-stage sums match sleep.deep_s, light_s, rem_s and awake_s. raw_sleep_stages has the full Garmin answer, with heart rate, stress, Body Battery, HRV, respiration and movement during the night. Garmin archives nights after a few months, and FitVault restores them over time.",
        "steps_interval": "15-minute step buckets from Garmin Connect web (unofficial, only filled when the user turned it on). date is the local day; sum steps by date to match daily_summary.steps. Around DST changes Garmin's adjacent days can share an hour of buckets, so sum per date, not across a GMT range spanning two days. Days Garmin returned no steps for have no rows. Garmin archives this data after a few months, and FitVault restores it over time.",
    ]

    func describeSchema() -> Value {
        let tables = QueryTables.all.map { table -> (String, Value) in
            let columns: Value = if table.columnKinds.isEmpty {
                .array(table.columns.map { .string($0) })
            } else {
                .object(Dictionary(grouping: table.columns) { table.columnKinds[QueryTable.name(of: $0)]?.rawValue ?? "any" }
                    .mapValues { .array($0.map { .string($0) }) })
            }
            return (table.name, ["data": .array(table.kinds.map { .string($0.rawValue) }), "columns": columns])
        }
        return ["notes": Self.schemaNotes, "tables": .object(Dictionary(uniqueKeysWithValues: tables))]
    }

    func query(_ arguments: Arguments) throws -> QueryCopy {
        let sql = try arguments.requiredString("sql")
        let keyword = sql.drop { $0.isWhitespace || $0 == "(" }.prefix(6).uppercased()
        guard keyword.hasPrefix("SELECT") || keyword.hasPrefix("WITH") else {
            throw ToolError("Only SELECT queries are allowed.")
        }
        return try QueryCopy(sql: sql, range: range(of: "run_sql", arguments))
    }

    func runSQL(_ arguments: Arguments) async throws -> Value {
        let query = try query(arguments)
        let limit = try limit(arguments, default: 500, max: 2000)
        let showsLocation = settings().shareLocationWithAI
        let reader = reader
        let today = today
        return try await withTimeout(sqlTimeout) {
            let table = try await query.run(on: reader, today: today, showsLocation: showsLocation, limit: limit)
            return .object((table.objectValue ?? [:]).merging(["from": .string(query.range.from), "to": .string(query.range.to)]) { old, _ in old })
        }
    }

    static let days = """
        WITH RECURSIVE days(date) AS (
            SELECT ? UNION ALL SELECT date(date, '+1 day') FROM days WHERE date < ?
        )
        """

    static func curves(on day: CalendarDate, _ curves: [(name: String, table: Value?)]) -> Value {
        var result: [String: Value] = ["date": .string(day.description)]
        for curve in curves {
            result[curve.name] = curve.table ?? "Nothing recorded for this day."
        }
        return .object(result)
    }

    static func table(_ steps: [DayCurve.Step]) -> Value? {
        steps.isEmpty ? nil : [
            "columns": ["time", "avg", "min", "max"],
            "rows": .array(steps.map { [.string($0.time), point($0.average), point($0.lowest), point($0.highest)] }),
        ]
    }

    static func table(_ readings: [DayCurve.Reading]) -> Value? {
        readings.isEmpty ? nil : [
            "columns": ["time", "ms"],
            "rows": .array(readings.map { [.string($0.time), point($0.value)] }),
        ]
    }

    static func point(_ value: Double) -> Value {
        value.rounded() == value ? .int(Int(value)) : .double(value)
    }

    static func isEmpty(_ table: Value) -> Bool {
        table.objectValue?["rows"]?.arrayValue?.isEmpty ?? true
    }
}
