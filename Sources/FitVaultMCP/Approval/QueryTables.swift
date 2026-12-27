import GRDB

enum QueryTables {
    struct Reading: Equatable {
        let table: String
        let columns: Set<String>?
    }

    static let kinds: [String: [DataKind]] = [
        "sleep": [.sleep],
        "sleep_stage": [.sleep],
        "daily_summary": [.heartRate, .stress, .steps, .food],
        "heart_rate_daily": [.heartRate],
        "hrv": [.heartRate],
        "steps_interval": [.steps],
        "vo2max": [.profile],
        "weight": [.weight],
        "weight_goal": [.weight],
        "v_weight_daily": [.weight],
        "activity": [.activities],
        "activity_file": [.activityDetails],
        "exercise_set": [.strengthSets],
        "workout_step": [.activityDetails],
        "strength_log": [.strengthSets],
        "food_log": [.food],
        "meal_log": [.food],
        "nutrition_daily": [.food],
        "v_nutrition_daily": [.food],
        "goal": [.goals],
        "training_plan": [.trainingPlan],
        "meal_plan": [.mealPlan],
        "grocery_list": [.mealPlan],
        "note": [.notes],
        "profile": [.profile],
        "v_week": [.sleep, .heartRate, .steps, .weight, .activities, .strengthSets, .food],
        "raw_payload": [.everything],
        "sync_state": [],
        "sync_run": [],
        "connect_web_restore": [],
        "grdb_migrations": [],
        "sqlite_master": [],
        "sqlite_schema": [],
        "sqlite_temp_master": [],
        "sqlite_temp_schema": [],
        "sqlite_sequence": [],
        "json_each": [],
        "json_tree": [],
    ]

    static let dailySummaryColumns: [String: DataKind] = {
        var columns: [String: DataKind] = [:]
        for name in ["resting_hr", "min_hr", "max_hr", "respiration_avg", "spo2_avg"] {
            columns[name] = .heartRate
        }
        for name in [
            "stress_avg", "stress_max", "stress_rest_s", "stress_low_s", "stress_medium_s", "stress_high_s", "stress_activity_s", "stress_qualifier",
            "body_battery_min", "body_battery_max", "body_battery_charged", "body_battery_drained", "body_battery_end",
        ] {
            columns[name] = .stress
        }
        for name in [
            "steps", "step_goal", "distance_m", "floors_ascended", "floors_descended", "total_kcal", "active_kcal", "bmr_kcal",
            "intensity_minutes_moderate", "intensity_minutes_vigorous", "intensity_minutes_goal",
        ] {
            columns[name] = .steps
        }
        for name in ["consumed_kcal", "hydration_ml", "hydration_goal_ml"] {
            columns[name] = .food
        }
        return columns
    }()

    static let dailySummaryShared: Set<String> = ["date", "source", "includes_wellness", "includes_activity"]

    static func kinds(of statement: Statement) -> [DataKind] {
        guard let readings = readings(in: statement.databaseRegion.description) else {
            return [.everything]
        }
        var found = Set<DataKind>()
        for reading in readings where !reading.table.hasPrefix("pragma_") {
            found.formUnion(kinds(of: reading))
        }
        if found.contains(.everything) {
            return [.everything]
        }
        return DataKind.allCases.filter(found.contains)
    }

    private static func kinds(of reading: Reading) -> [DataKind] {
        guard let all = kinds[reading.table] else {
            return [.everything]
        }
        guard reading.table == "daily_summary", let columns = reading.columns?.subtracting(dailySummaryShared), !columns.isEmpty else {
            return all
        }
        let known = columns.compactMap { dailySummaryColumns[$0] }
        return known.count == columns.count ? known : all
    }

    static func readings(in region: String) -> [Reading]? {
        if region == "empty" {
            return []
        }
        var readings: [Reading] = []
        var rest = Substring(region)
        while !rest.isEmpty {
            guard let match = rest.prefixMatch(of: /([A-Za-z_][A-Za-z0-9_]*)\(([^()]*)\)(?:\[[0-9,]*\])?(,|$)/) else {
                return nil
            }
            let columns = match.2 == "*" ? nil : Set(match.2.split(separator: ",").map { $0.lowercased() })
            readings.append(Reading(table: match.1.lowercased(), columns: columns))
            rest = rest[match.range.upperBound...]
            if match.3 == ",", rest.isEmpty {
                return nil
            }
        }
        return readings.isEmpty ? nil : readings
    }
}
