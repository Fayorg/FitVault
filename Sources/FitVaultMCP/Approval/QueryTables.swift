import FitVaultCore
import GRDB

struct QueryTable: Sendable {
    let name: String
    let columns: [String]
    let kinds: [DataKind]
    var columnKinds: [String: DataKind] = [:]
    let source: String
    let filter: String?

    init(_ name: String, _ kind: DataKind, filter: String? = QueryTables.dated) {
        self.name = name
        self.columns = QueryTables.vaultColumns[name] ?? []
        self.kinds = [kind]
        self.source = name
        self.filter = filter
    }

    init(_ name: String, _ columnKinds: [DataKind: [String]], filter: String? = QueryTables.dated) {
        self.name = name
        self.columns = QueryTables.vaultColumns[name] ?? []
        self.kinds = DataKind.allCases.filter(columnKinds.keys.contains)
        self.columnKinds = Dictionary(uniqueKeysWithValues: columnKinds.flatMap { kind, names in names.map { ($0, kind) } })
        self.source = name
        self.filter = filter
    }

    init(original name: String, _ kinds: [DataKind], columns: [String] = ["date TEXT", "body TEXT"], source: String, filter: String? = QueryTables.dated) {
        self.name = name
        self.columns = columns
        self.kinds = kinds
        self.source = "(\(source))"
        self.filter = filter
    }

    static func name(of column: String) -> String {
        String(column.prefix { $0 != " " })
    }

    var columnNames: [String] {
        columns.map(Self.name(of:))
    }

    func kinds(reading names: Set<String>?) -> [DataKind] {
        let found = Set((names ?? []).compactMap { columnKinds[$0] })
        return found.isEmpty ? kinds : kinds.filter(found.contains)
    }
}

enum QueryTables {
    struct Reading: Equatable {
        let table: String
        let columns: Set<String>?
    }

    static let dated = "date BETWEEN :from AND :to"
    static let ofActivities = "activity_id IN (SELECT id FROM activity WHERE \(dated))"
    static let byWeek = "week_start BETWEEN :from AND :to AND (date(week_start, '+6 days') <= :to OR :to >= :today)"

    static let hidden: Set<String> = ["raw_payload", "sync_state", "sync_run", "connect_web_restore", "ai_read", "grdb_migrations", "sqlite_sequence"]

    static let vaultColumns: [String: [String]] = try! AppDatabase.inMemory().reader.read { db in
        let names = try String.fetchAll(db, sql: "SELECT name FROM sqlite_master WHERE type IN ('table', 'view')")
        return try Dictionary(uniqueKeysWithValues: names.map { name in
            (name, try Row.fetchAll(db, sql: "SELECT name, type FROM pragma_table_info(?)", arguments: [name]).map { row in
                [row["name"], row["type"]].compactMap { $0 as String? }.filter { !$0.isEmpty }.joined(separator: " ")
            })
        })
    }

    static let all: [QueryTable] = [
        QueryTable("sleep", .sleep),
        QueryTable("sleep_stage", .sleep),
        QueryTable("daily_summary", [
            .heartRate: ["resting_hr", "min_hr", "max_hr", "respiration_avg", "spo2_avg"],
            .stress: [
                "stress_avg", "stress_max", "stress_rest_s", "stress_low_s", "stress_medium_s", "stress_high_s", "stress_activity_s", "stress_qualifier",
                "body_battery_min", "body_battery_max", "body_battery_charged", "body_battery_drained", "body_battery_end",
            ],
            .steps: [
                "steps", "step_goal", "distance_m", "floors_ascended", "floors_descended", "total_kcal", "active_kcal", "bmr_kcal",
                "intensity_minutes_moderate", "intensity_minutes_vigorous", "intensity_minutes_goal",
            ],
            .food: ["consumed_kcal", "hydration_ml", "hydration_goal_ml"],
        ]),
        QueryTable("heart_rate_daily", .heartRate),
        QueryTable("hrv", .heartRate),
        QueryTable("steps_interval", .steps),
        QueryTable("vo2max", .profile, filter: nil),
        QueryTable("weight", .weight),
        QueryTable("weight_goal", .weight, filter: "start_date <= :to AND COALESCE(end_date, :to) >= :from"),
        QueryTable("v_weight_daily", .weight),
        QueryTable("activity", .activities),
        QueryTable("activity_file", .activityDetails, filter: ofActivities),
        QueryTable("workout_step", .activityDetails, filter: ofActivities),
        QueryTable("exercise_set", .strengthSets, filter: ofActivities),
        QueryTable("strength_log", .strengthSets),
        QueryTable("food_log", .food),
        QueryTable("meal_log", .food),
        QueryTable("nutrition_daily", .food),
        QueryTable("v_nutrition_daily", .food),
        QueryTable("goal", .goals, filter: nil),
        QueryTable("training_plan", .trainingPlan),
        QueryTable("meal_plan", .mealPlan),
        QueryTable("grocery_list", .mealPlan, filter: "week_start <= :to AND date(week_start, '+6 days') >= :from"),
        QueryTable("note", .notes),
        QueryTable("profile", .profile, filter: nil),
        QueryTable("v_week", [
            .sleep: ["avg_sleep_h", "avg_sleep_score"],
            .heartRate: ["avg_resting_hr", "avg_hrv_ms"],
            .steps: ["avg_kcal_out", "avg_steps"],
            .weight: ["avg_weight_kg", "weight_change_kg"],
            .activities: ["sessions", "strength_sessions", "training_minutes"],
            .strengthSets: ["strength_volume_kg"],
            .food: ["avg_kcal_in", "avg_protein_g"],
        ], filter: byWeek),
        original("raw_sleep", .sleep, .sleep),
        original("raw_sleep_stages", .sleepStages, .sleep),
        original("raw_heart_rate", .heartRate, .heartRate),
        original("raw_hrv", .hrv, .heartRate),
        original("raw_hrv_readings", .hrvReadings, .heartRate),
        original("raw_spo2", .spo2, .heartRate),
        original("raw_stress", .stress, .stress),
        original("raw_body_battery", .bodyBattery, .stress),
        original("raw_steps", .steps, .steps),
        original("raw_steps_intraday", .stepsIntraday, .steps),
        original("raw_daily_summaries", .dailySummaries, .heartRate, .stress, .steps, .food),
        original("raw_weight", .weight, .weight),
        original("raw_hydration", .hydration, .food),
        original("raw_nutrition", .nutrition, .food),
        original("raw_womens_health", .womensHealth, .womensHealth),
        original("raw_profile", .profile, .profile),
        original("raw_heart_rate_zones", .heartRateZones, .profile),
        original("raw_fitness_age", .fitnessAge, .profile),
        original("raw_vo2max", .vo2max, .profile),
        QueryTable(original: "raw_wellness_activities", [.activityDetails], source: """
            SELECT substr(json_extract(item.value, '$.calendarDate'), 1, 10) AS date, item.value AS body, MAX(fetched_at)
            FROM raw_payload, json_each(CASE WHEN json_valid(CAST(body AS TEXT)) THEN CAST(body AS TEXT) ELSE '[]' END) item
            WHERE dataset = 'wellnessActivities' AND item.type = 'object'
            GROUP BY COALESCE(json_extract(item.value, '$.activityUuid'), item.value)
            """),
        activities("raw_activities", "activities"),
        activities("raw_activity_details", "activity_details"),
        activities("raw_activity_workouts", "activity_workouts"),
    ]

    static let byName = Dictionary(uniqueKeysWithValues: all.map { ($0.name, $0) })

    static func original(_ name: String, _ dataset: Dataset, _ kinds: DataKind...) -> QueryTable {
        QueryTable(
            original: name, kinds,
            source: "SELECT date, CAST(body AS TEXT) AS body FROM raw_payload WHERE dataset = '\(dataset.rawValue)'",
            filter: kinds.allSatisfy(\.isDated) ? dated : nil
        )
    }

    static func activities(_ name: String, _ dataset: String) -> QueryTable {
        QueryTable(original: name, [.activityDetails], columns: ["activity_id INTEGER", "date TEXT", "body TEXT"], source: """
            SELECT activity.id AS activity_id, activity.date AS date, CAST(body AS TEXT) AS body
            FROM activity JOIN raw_payload ON dataset = '\(dataset)' AND key = CAST(activity.id AS TEXT)
            """)
    }

    static func kinds(of readings: [Reading]) -> [DataKind] {
        let found = Set(readings.flatMap { byName[$0.table]?.kinds(reading: $0.columns) ?? [] })
        return DataKind.allCases.filter(found.contains)
    }

    static func readings(of statement: Statement) -> [Reading]? {
        readings(in: statement.databaseRegion.description)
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
