import Foundation
import GRDB

enum Migrations {
    static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1-schema") { db in
            try db.execute(sql: rawSchema)
            try db.execute(sql: normalizedSchema)
            try db.execute(sql: coachSchema)
            try db.execute(sql: views)
        }
        migrator.registerMigration("v2-steps-interval") { db in
            try db.execute(sql: stepsIntervalSchema)
        }
        migrator.registerMigration("v3-connect-web-restore") { db in
            try db.execute(sql: restoreSchema)
        }
        migrator.registerMigration("v4-sleep-stage") { db in
            try db.execute(sql: sleepStageSchema)
        }
        migrator.registerMigration("v5-ai-read") { db in
            try db.execute(sql: aiReadSchema)
        }
        return migrator
    }

    static let aiReadSchema = """
    CREATE TABLE ai_read (
        id INTEGER PRIMARY KEY,
        read_at TEXT NOT NULL,
        client TEXT NOT NULL,
        app TEXT NOT NULL,
        app_path TEXT,
        data TEXT NOT NULL,
        allowed TEXT NOT NULL,
        own_query INTEGER NOT NULL DEFAULT 0,
        saved_as TEXT
    );
    CREATE INDEX ai_read_read_at ON ai_read(read_at);
    """

    static let sleepStageSchema = """
    CREATE TABLE sleep_stage (
        date TEXT NOT NULL,
        start_gmt TEXT NOT NULL,
        end_gmt TEXT NOT NULL,
        start_local TEXT NOT NULL,
        end_local TEXT NOT NULL,
        stage TEXT NOT NULL,
        duration_s INTEGER NOT NULL,
        PRIMARY KEY (date, start_gmt)
    );
    """

    static let restoreSchema = """
    CREATE TABLE connect_web_restore (
        date TEXT PRIMARY KEY,
        status TEXT NOT NULL,
        attempts INTEGER NOT NULL DEFAULT 0,
        requested_at TEXT,
        checked_at TEXT,
        garmin_status TEXT
    );
    """

    static let stepsIntervalSchema = """
    CREATE TABLE steps_interval (
        date TEXT NOT NULL,
        start_gmt TEXT NOT NULL,
        end_gmt TEXT NOT NULL,
        start_local TEXT NOT NULL,
        end_local TEXT NOT NULL,
        steps INTEGER NOT NULL,
        pushes INTEGER,
        activity_level TEXT,
        activity_level_constant INTEGER,
        PRIMARY KEY (date, start_gmt)
    );
    CREATE INDEX steps_interval_start_gmt ON steps_interval(start_gmt);
    """

    static let rawSchema = """
    CREATE TABLE raw_payload (
        dataset TEXT NOT NULL,
        key TEXT NOT NULL,
        date TEXT,
        fetched_at TEXT NOT NULL,
        changed_at TEXT NOT NULL,
        http_status INTEGER NOT NULL,
        sha256 TEXT NOT NULL,
        body BLOB NOT NULL,
        PRIMARY KEY (dataset, key)
    );
    CREATE INDEX raw_payload_dataset_date ON raw_payload(dataset, date);

    CREATE TABLE activity_file (
        activity_id INTEGER PRIMARY KEY,
        path TEXT NOT NULL,
        bytes INTEGER NOT NULL,
        sha256 TEXT NOT NULL,
        downloaded_at TEXT NOT NULL
    );

    CREATE TABLE sync_state (
        dataset TEXT PRIMARY KEY,
        newest_synced TEXT,
        oldest_synced TEXT,
        data_floor TEXT,
        backfill_done INTEGER NOT NULL DEFAULT 0,
        chunk_days INTEGER,
        last_success_at TEXT,
        last_error TEXT,
        last_error_at TEXT,
        updated_at TEXT
    );

    CREATE TABLE sync_run (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        started_at TEXT NOT NULL,
        finished_at TEXT,
        mode TEXT NOT NULL,
        requests INTEGER NOT NULL DEFAULT 0,
        records INTEGER NOT NULL DEFAULT 0,
        errors INTEGER NOT NULL DEFAULT 0,
        outcome TEXT
    );
    """

    static let normalizedSchema = """
    CREATE TABLE daily_summary (
        date TEXT PRIMARY KEY,
        steps INTEGER,
        step_goal INTEGER,
        distance_m REAL,
        floors_ascended INTEGER,
        floors_descended INTEGER,
        total_kcal INTEGER,
        active_kcal INTEGER,
        bmr_kcal INTEGER,
        consumed_kcal INTEGER,
        resting_hr INTEGER,
        min_hr INTEGER,
        max_hr INTEGER,
        intensity_minutes_moderate INTEGER,
        intensity_minutes_vigorous INTEGER,
        intensity_minutes_goal INTEGER,
        stress_avg INTEGER,
        stress_max INTEGER,
        stress_rest_s INTEGER,
        stress_low_s INTEGER,
        stress_medium_s INTEGER,
        stress_high_s INTEGER,
        stress_activity_s INTEGER,
        stress_qualifier TEXT,
        body_battery_min INTEGER,
        body_battery_max INTEGER,
        body_battery_charged INTEGER,
        body_battery_drained INTEGER,
        body_battery_end INTEGER,
        respiration_avg INTEGER,
        spo2_avg INTEGER,
        hydration_ml INTEGER,
        hydration_goal_ml INTEGER,
        includes_wellness INTEGER,
        includes_activity INTEGER,
        source TEXT
    );

    CREATE TABLE sleep (
        date TEXT PRIMARY KEY,
        start_gmt TEXT,
        end_gmt TEXT,
        start_local TEXT,
        end_local TEXT,
        duration_s INTEGER,
        deep_s INTEGER,
        light_s INTEGER,
        rem_s INTEGER,
        awake_s INTEGER,
        nap_s INTEGER,
        unmeasurable_s INTEGER,
        score INTEGER,
        score_qualifier TEXT,
        avg_hr REAL,
        avg_stress REAL,
        avg_respiration REAL,
        avg_spo2 REAL,
        lowest_spo2 INTEGER,
        awake_count INTEGER,
        need_minutes INTEGER,
        feedback TEXT
    );

    CREATE TABLE hrv (
        date TEXT PRIMARY KEY,
        last_night_avg_ms INTEGER,
        last_night_5min_high_ms INTEGER,
        weekly_avg_ms INTEGER,
        baseline_low_ms INTEGER,
        baseline_high_ms INTEGER,
        status TEXT,
        feedback TEXT
    );

    CREATE TABLE weight (
        ts_gmt INTEGER PRIMARY KEY,
        date TEXT NOT NULL,
        weight_kg REAL,
        bmi REAL,
        body_fat_pct REAL,
        body_water_pct REAL,
        muscle_mass_kg REAL,
        bone_mass_kg REAL,
        visceral_fat INTEGER,
        metabolic_age REAL,
        physique_rating INTEGER,
        source TEXT,
        sample_pk INTEGER
    );
    CREATE INDEX weight_date ON weight(date);

    CREATE TABLE vo2max (
        date TEXT NOT NULL,
        sport TEXT NOT NULL,
        value REAL,
        precise_value REAL,
        PRIMARY KEY (date, sport)
    );

    CREATE TABLE heart_rate_daily (
        date TEXT PRIMARY KEY,
        resting_bpm INTEGER,
        min_bpm INTEGER,
        max_bpm INTEGER,
        resting_7d_avg_bpm INTEGER
    );

    CREATE TABLE activity (
        id INTEGER PRIMARY KEY,
        date TEXT,
        start_local TEXT,
        start_gmt TEXT,
        type_key TEXT,
        parent_type_id INTEGER,
        name TEXT,
        duration_s REAL,
        elapsed_s REAL,
        moving_s REAL,
        distance_m REAL,
        kcal REAL,
        avg_hr REAL,
        max_hr REAL,
        aerobic_te REAL,
        anaerobic_te REAL,
        training_load REAL,
        training_effect_label TEXT,
        total_sets INTEGER,
        active_sets INTEGER,
        total_reps INTEGER,
        elevation_gain_m REAL,
        steps INTEGER,
        avg_speed_mps REAL,
        moderate_minutes INTEGER,
        vigorous_minutes INTEGER,
        body_battery_delta INTEGER,
        manufacturer TEXT,
        is_manual INTEGER
    );
    CREATE INDEX activity_date ON activity(date);

    CREATE TABLE exercise_set (
        activity_id INTEGER NOT NULL,
        idx INTEGER NOT NULL,
        category TEXT,
        sub_category TEXT,
        sets INTEGER,
        reps INTEGER,
        max_weight_kg REAL,
        volume_kg REAL,
        duration_s REAL,
        PRIMARY KEY (activity_id, idx)
    );

    CREATE TABLE workout_step (
        activity_id INTEGER NOT NULL,
        workout_idx INTEGER NOT NULL,
        step_idx INTEGER NOT NULL,
        workout_name TEXT,
        name TEXT,
        intensity TEXT,
        exercise_category TEXT,
        exercise_name TEXT,
        exercise_weight_value REAL,
        weight_display_unit TEXT,
        duration_type TEXT,
        duration_value REAL,
        target_type TEXT,
        target_value REAL,
        notes TEXT,
        PRIMARY KEY (activity_id, workout_idx, step_idx)
    );

    CREATE TABLE nutrition_daily (
        date TEXT PRIMARY KEY,
        kcal INTEGER,
        protein_g REAL,
        carbs_g REAL,
        fat_g REAL,
        goal_kcal INTEGER,
        goal_protein_g REAL,
        goal_carbs_g REAL,
        goal_fat_g REAL
    );

    CREATE TABLE food_log (
        date TEXT NOT NULL,
        idx INTEGER NOT NULL,
        meal TEXT,
        food_name TEXT,
        servings REAL,
        kcal INTEGER,
        protein_g REAL,
        carbs_g REAL,
        fat_g REAL,
        fiber_g REAL,
        PRIMARY KEY (date, idx)
    );

    CREATE TABLE weight_goal (
        start_date TEXT NOT NULL,
        end_date TEXT,
        goal_kg REAL,
        goal_type TEXT,
        PRIMARY KEY (start_date)
    );

    CREATE TABLE profile (
        key TEXT PRIMARY KEY,
        value TEXT,
        source TEXT NOT NULL,
        updated_at TEXT NOT NULL
    );
    """

    static let coachSchema = """
    CREATE TABLE goal (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        kind TEXT NOT NULL,
        target TEXT,
        start_date TEXT,
        target_date TEXT,
        notes TEXT,
        active INTEGER NOT NULL DEFAULT 1,
        created_at TEXT NOT NULL
    );

    CREATE TABLE training_plan (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        date TEXT NOT NULL,
        title TEXT NOT NULL,
        focus TEXT,
        details_md TEXT,
        status TEXT NOT NULL DEFAULT 'planned' CHECK (status IN ('planned', 'done', 'skipped', 'moved')),
        status_notes TEXT,
        created_by TEXT,
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL
    );
    CREATE INDEX training_plan_date ON training_plan(date);

    CREATE TABLE meal_plan (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        date TEXT NOT NULL,
        meal TEXT NOT NULL,
        title TEXT NOT NULL,
        recipe_md TEXT,
        kcal INTEGER,
        protein_g REAL,
        carbs_g REAL,
        fat_g REAL,
        created_at TEXT NOT NULL
    );
    CREATE INDEX meal_plan_date ON meal_plan(date);

    CREATE TABLE grocery_list (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        week_start TEXT NOT NULL,
        items_md TEXT NOT NULL,
        created_at TEXT NOT NULL
    );

    CREATE TABLE note (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        date TEXT NOT NULL,
        text TEXT NOT NULL,
        tags TEXT,
        created_at TEXT NOT NULL
    );

    CREATE TABLE meal_log (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        date TEXT NOT NULL,
        time TEXT,
        meal TEXT,
        description TEXT NOT NULL,
        kcal INTEGER,
        protein_g REAL,
        carbs_g REAL,
        fat_g REAL,
        fiber_g REAL,
        source TEXT,
        created_at TEXT NOT NULL
    );
    CREATE INDEX meal_log_date ON meal_log(date);

    CREATE TABLE strength_log (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        date TEXT NOT NULL,
        exercise TEXT NOT NULL,
        set_number INTEGER,
        reps INTEGER,
        weight_kg REAL,
        rpe REAL,
        activity_id INTEGER,
        notes TEXT,
        created_at TEXT NOT NULL
    );
    CREATE INDEX strength_log_date ON strength_log(date);
    """

    static let views = """
    CREATE VIEW v_weight_daily AS
    WITH day AS (
        SELECT date, weight_kg FROM (
            SELECT date, weight_kg, ROW_NUMBER() OVER (PARTITION BY date ORDER BY ts_gmt DESC) AS rn
            FROM weight WHERE weight_kg IS NOT NULL
        ) WHERE rn = 1
    )
    SELECT
        d.date,
        d.weight_kg,
        (SELECT AVG(x.weight_kg) FROM day x WHERE x.date BETWEEN date(d.date, '-6 days') AND d.date) AS avg7_kg,
        (SELECT AVG(x.weight_kg) FROM day x WHERE x.date BETWEEN date(d.date, '-6 days') AND d.date)
            - (SELECT AVG(x.weight_kg) FROM day x WHERE x.date BETWEEN date(d.date, '-13 days') AND date(d.date, '-7 days')) AS delta_week_kg
    FROM day d;

    CREATE VIEW v_nutrition_daily AS
    WITH manual AS (
        SELECT date, SUM(kcal) AS kcal, SUM(protein_g) AS protein_g, SUM(carbs_g) AS carbs_g, SUM(fat_g) AS fat_g, COUNT(*) AS entries
        FROM meal_log GROUP BY date
    ),
    dates AS (SELECT date FROM manual UNION SELECT date FROM nutrition_daily WHERE kcal IS NOT NULL)
    SELECT
        dates.date,
        COALESCE(m.kcal, 0) + COALESCE(n.kcal, 0) AS kcal,
        COALESCE(m.protein_g, 0) + COALESCE(n.protein_g, 0) AS protein_g,
        COALESCE(m.carbs_g, 0) + COALESCE(n.carbs_g, 0) AS carbs_g,
        COALESCE(m.fat_g, 0) + COALESCE(n.fat_g, 0) AS fat_g,
        COALESCE(m.entries, 0) AS manual_entries,
        n.kcal IS NOT NULL AS has_garmin_log
    FROM dates
    LEFT JOIN manual m ON m.date = dates.date
    LEFT JOIN nutrition_daily n ON n.date = dates.date;

    CREATE VIEW v_week AS
    WITH days AS (
        SELECT date FROM daily_summary
        UNION SELECT date FROM sleep
        UNION SELECT date FROM weight
        UNION SELECT date FROM activity WHERE date IS NOT NULL
        UNION SELECT date FROM v_nutrition_daily
    ),
    weeks AS (
        SELECT DISTINCT date(date, '-6 days', 'weekday 1') AS week_start FROM days
    )
    SELECT
        w.week_start,
        (SELECT AVG(weight_kg) FROM v_weight_daily x WHERE x.date BETWEEN w.week_start AND date(w.week_start, '+6 days')) AS avg_weight_kg,
        (SELECT AVG(weight_kg) FROM v_weight_daily x WHERE x.date BETWEEN w.week_start AND date(w.week_start, '+6 days'))
            - (SELECT AVG(weight_kg) FROM v_weight_daily x WHERE x.date BETWEEN date(w.week_start, '-7 days') AND date(w.week_start, '-1 days')) AS weight_change_kg,
        (SELECT AVG(kcal) FROM v_nutrition_daily x WHERE x.date BETWEEN w.week_start AND date(w.week_start, '+6 days')) AS avg_kcal_in,
        (SELECT AVG(protein_g) FROM v_nutrition_daily x WHERE x.date BETWEEN w.week_start AND date(w.week_start, '+6 days')) AS avg_protein_g,
        (SELECT AVG(total_kcal) FROM daily_summary x WHERE x.date BETWEEN w.week_start AND date(w.week_start, '+6 days')) AS avg_kcal_out,
        (SELECT AVG(steps) FROM daily_summary x WHERE x.date BETWEEN w.week_start AND date(w.week_start, '+6 days')) AS avg_steps,
        (SELECT AVG(resting_hr) FROM daily_summary x WHERE x.date BETWEEN w.week_start AND date(w.week_start, '+6 days')) AS avg_resting_hr,
        (SELECT AVG(duration_s) / 3600.0 FROM sleep x WHERE x.date BETWEEN w.week_start AND date(w.week_start, '+6 days')) AS avg_sleep_h,
        (SELECT AVG(score) FROM sleep x WHERE x.date BETWEEN w.week_start AND date(w.week_start, '+6 days')) AS avg_sleep_score,
        (SELECT AVG(last_night_avg_ms) FROM hrv x WHERE x.date BETWEEN w.week_start AND date(w.week_start, '+6 days')) AS avg_hrv_ms,
        (SELECT COUNT(*) FROM activity x WHERE x.date BETWEEN w.week_start AND date(w.week_start, '+6 days')) AS sessions,
        (SELECT COUNT(*) FROM activity x WHERE x.date BETWEEN w.week_start AND date(w.week_start, '+6 days') AND x.type_key LIKE '%strength%') AS strength_sessions,
        (SELECT COALESCE(SUM(reps * weight_kg), 0) FROM strength_log x WHERE x.date BETWEEN w.week_start AND date(w.week_start, '+6 days')) AS strength_volume_kg,
        (SELECT SUM(duration_s) / 60.0 FROM activity x WHERE x.date BETWEEN w.week_start AND date(w.week_start, '+6 days')) AS training_minutes
    FROM weeks w;
    """
}
