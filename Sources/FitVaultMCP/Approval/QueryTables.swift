import GRDB

enum QueryTables {
    static let kinds: [String: [DataKind]] = [
        "sleep": [.sleep],
        "sleep_stage": [.sleep],
        "daily_summary": [.health],
        "heart_rate_daily": [.health],
        "hrv": [.health],
        "steps_interval": [.health],
        "vo2max": [.health],
        "weight": [.weight],
        "weight_goal": [.weight],
        "v_weight_daily": [.weight],
        "activity": [.activities],
        "activity_file": [.activities],
        "exercise_set": [.activities],
        "workout_step": [.activities],
        "strength_log": [.strength],
        "food_log": [.food],
        "meal_log": [.food],
        "nutrition_daily": [.food],
        "v_nutrition_daily": [.food],
        "goal": [.plans],
        "training_plan": [.plans],
        "meal_plan": [.plans],
        "grocery_list": [.plans],
        "note": [.plans],
        "profile": [.profile],
        "v_week": [.sleep, .health, .weight, .activities, .strength, .food],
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

    static func kinds(of statement: Statement) -> [DataKind] {
        guard let tables = tables(in: statement.databaseRegion.description) else {
            return [.everything]
        }
        var found = Set<DataKind>()
        for table in tables where !table.hasPrefix("pragma_") {
            found.formUnion(kinds[table] ?? [.everything])
        }
        if found.contains(.everything) {
            return [.everything]
        }
        return DataKind.allCases.filter(found.contains)
    }

    static func tables(in region: String) -> [String]? {
        if region == "empty" {
            return []
        }
        var tables: [String] = []
        var rest = Substring(region)
        while !rest.isEmpty {
            guard let match = rest.prefixMatch(of: /([A-Za-z_][A-Za-z0-9_]*)\([^()]*\)(?:\[[0-9,]*\])?(,|$)/) else {
                return nil
            }
            tables.append(match.1.lowercased())
            rest = rest[match.range.upperBound...]
            if match.2 == ",", rest.isEmpty {
                return nil
            }
        }
        return tables.isEmpty ? nil : tables
    }
}
