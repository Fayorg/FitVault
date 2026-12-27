import FitVaultCore
import MCP

enum ToolCatalog {
    static let coachTables = ["goal", "training_plan", "meal_plan", "grocery_list", "note", "meal_log", "strength_log"]

    static let read = Tool.Annotations(readOnlyHint: true, openWorldHint: false)
    static let write = Tool.Annotations(readOnlyHint: false, destructiveHint: false, idempotentHint: false, openWorldHint: false)
    static let edit = Tool.Annotations(readOnlyHint: false, destructiveHint: true, idempotentHint: true, openWorldHint: false)

    static let fitSections = ActivityFITOptions.Section.allCases.map(\.rawValue)

    static let from = Schema.date("First day, inclusive")
    static let to = Schema.date("Last day, inclusive (default today)")

    static let all: [Tool] = readTools + writeTools

    static let requestable = DataKind.allCases.filter { $0 != .everything }.map(\.rawValue)

    static let requestAccess = Tool(
        name: "request_access",
        title: "Ask for access",
        description: "Ask the user once for several kinds of data, before calling the tools that read them. FitVault shows one question instead of one per tool. health covers steps, heart rate, HRV, stress and Body Battery. plans covers goals, training and meal plans, grocery lists and notes. Ask only for what you need and for the shortest period. A night has the date it ended on, so for last night use today as from and to.",
        inputSchema: Schema.object([
            "data": Schema.list(of: Schema.choice(requestable, "Kind of data"), "Kinds of data"),
            "from": from,
            "to": to,
        ], required: ["data"]),
        annotations: read
    )

    static let readTools: [Tool] = [
        Tool(
            name: "vault_overview",
            title: "Vault overview",
            description: "Start here. Today's date, which data exists and for which dates, sync health, profile settings and active goals.",
            inputSchema: Schema.object([:]),
            annotations: read
        ),
        Tool(
            name: "daily_metrics",
            title: "Daily metrics",
            description: "One row per day: steps, calories burned, resting heart rate, stress, Body Battery, sleep, HRV, bodyweight (with 7-day average), calories and macros eaten, and training. Default: the last 14 days. At most 366 days.",
            inputSchema: Schema.object(["from": from, "to": to]),
            annotations: read
        ),
        Tool(
            name: "weekly_summary",
            title: "Weekly summary",
            description: "One row per Monday-to-Sunday week: average weight and weekly change, calories in and out, protein, steps, resting heart rate, sleep, HRV, sessions, strength sessions and volume, training minutes.",
            inputSchema: Schema.object([
                "weeks": Schema.integer("Number of weeks (default 12, at most 260)"),
                "to": Schema.date("Last week to include is the one containing this day (default today)"),
            ]),
            annotations: read
        ),
        Tool(
            name: "weight_trend",
            title: "Weight trend",
            description: "Bodyweight entries with 7-day averages and week-over-week change, plus the overall change and rate per week for the period, and weight goals. Default: the last 180 days.",
            inputSchema: Schema.object(["from": from, "to": to]),
            annotations: read
        ),
        Tool(
            name: "list_activities",
            title: "List activities",
            description: "Recorded Garmin activities, newest first. Default: the last 30 days, 50 activities.",
            inputSchema: Schema.object([
                "from": from,
                "to": to,
                "type": Schema.string("Filter on the activity type key, e.g. strength_training, running, cycling (substring match)"),
                "limit": Schema.integer("Maximum rows (default 50, at most 500)"),
            ]),
            annotations: read
        ),
        Tool(
            name: "activity_detail",
            title: "Activity detail",
            description: "Everything about one activity: summary, exercise sets recorded by the watch, workout steps, and manual strength log entries linked to it. Call activity_fit for laps, per-set heart rate and the time series.",
            inputSchema: Schema.object(["id": Schema.integer("Activity id")], required: ["id"]),
            annotations: read
        ),
        Tool(
            name: "activity_fit",
            title: "Activity file (FIT)",
            description: "Everything the watch recorded for one activity, decoded from its original FIT file: session totals, laps, strength sets with reps, weight, rest and heart rate per set, splits, swim lengths, dive summaries, time in heart-rate zones, events, devices, the workout followed, and a downsampled time series (heart rate, speed, cadence, power, altitude, depth, temperature) with full-resolution min/mean/max. It is what the watch recorded: edits made later in Garmin Connect (sets, distance, trimming) show only in activity_detail. GPS positions are left out unless the user shares locations in FitVault Settings. Find ids with list_activities.",
            inputSchema: Schema.object([
                "id": Schema.integer("Activity id"),
                "sections": Schema.list(of: Schema.choice(fitSections, "Section"), "Sections to return (default: all)"),
                "max_points": Schema.integer("Time-series points (default 150, at most 2000, 0 leaves the series out)"),
                "from_s": Schema.number("Start of the time-series window, in seconds since the start"),
                "to_s": Schema.number("End of the time-series window, in seconds since the start"),
                "fields": Schema.list(of: Schema.string("Field"), "Time-series fields to return, e.g. heart_rate, speed_mps, altitude_m (default: all)"),
            ], required: ["id"]),
            annotations: read
        ),
        Tool(
            name: "sleep",
            title: "Sleep",
            description: "Nightly sleep: times, duration and stages in hours, score, heart rate, stress, respiration, SpO2. timeline is 1 when sleep_stages has the night's stage-by-stage timeline. Default: the last 30 nights. At most 366.",
            inputSchema: Schema.object(["from": from, "to": to]),
            annotations: read
        ),
        Tool(
            name: "sleep_stages",
            title: "Sleep stage timeline",
            description: "When each sleep stage (deep, light, REM, awake) started and ended during a night, in order, plus time to the first deep and REM sleep, awake periods and the longest unbroken sleep. Default: the latest night. At most 14 nights. Needs Garmin Connect web in FitVault; a night without a timeline says why.",
            inputSchema: Schema.object([
                "date": Schema.date("One night, by the morning it ended (default: the latest night)"),
                "from": Schema.date("First night, inclusive"),
                "to": Schema.date("Last night, inclusive (default today)"),
            ]),
            annotations: read
        ),
        Tool(
            name: "recovery",
            title: "Recovery",
            description: "Per-day recovery: sleep duration, stages and score, overnight HRV against its baseline, resting heart rate and its 7-day average, stress and Body Battery, plus period averages. Default: the last 14 days. At most 366.",
            inputSchema: Schema.object(["from": from, "to": to]),
            annotations: read
        ),
        Tool(
            name: "training_plan",
            title: "Training plan",
            description: "Planned and completed sessions with their status. Default: 7 days ago to 14 days ahead.",
            inputSchema: Schema.object(["from": Schema.date("First day"), "to": Schema.date("Last day")]),
            annotations: read
        ),
        Tool(
            name: "nutrition_log",
            title: "Nutrition log",
            description: "Logged meals and daily totals (calories, protein, carbs, fat). Default: the last 7 days. At most 366.",
            inputSchema: Schema.object(["from": from, "to": to]),
            annotations: read
        ),
        Tool(
            name: "strength_log",
            title: "Strength log",
            description: "Manually logged lifts, a per-exercise summary (best weight, estimated 1RM, volume) and the exercise sets the watch recorded. Default: the last 90 days.",
            inputSchema: Schema.object([
                "from": from,
                "to": to,
                "exercise": Schema.string("Filter on exercise name (substring match)"),
            ]),
            annotations: read
        ),
        Tool(
            name: "coaching_context",
            title: "Coaching context",
            description: "Active goals, the training plan from 7 days ago to 14 days ahead, the meal plan for the next 7 days, the latest grocery list, recent notes and the latest weight.",
            inputSchema: Schema.object([:]),
            annotations: read
        ),
        Tool(
            name: "weekly_checkin",
            title: "Weekly check-in steps",
            description: "Step-by-step instructions for the user's weekly check-in: what to review from the past week and how to plan the next one. Call this first when the user asks for a weekly check-in or review, then follow the steps.",
            inputSchema: Schema.object(["week_start": Schema.date("Monday of the week to review (default: the last full week)")]),
            annotations: read
        ),
        Tool(
            name: "describe_schema",
            title: "Describe schema",
            description: "Tables, views and columns in the vault, with units. Use before run_sql.",
            inputSchema: Schema.object([:]),
            annotations: read
        ),
        Tool(
            name: "run_sql",
            title: "Run SQL",
            description: "Run one read-only SQLite SELECT (or WITH … SELECT) against the vault. No ATTACH or PRAGMA; rows are capped and queries stop after 5 seconds. raw_payload holds the original Garmin JSON per dataset and day.",
            inputSchema: Schema.object([
                "sql": Schema.string("A single SELECT statement"),
                "limit": Schema.integer("Maximum rows (default 500, at most 2000)"),
            ], required: ["sql"]),
            annotations: read
        ),
    ]

    static let meal = Schema.choice(["breakfast", "lunch", "dinner", "snack", "pre_workout", "post_workout"], "Meal")

    static let writeTools: [Tool] = [
        Tool(
            name: "log_meal",
            title: "Log a meal",
            description: "Record something the user ate. Estimate macros when the user does not give them, and say that they are estimates. Returns the new id and the day's totals.",
            inputSchema: Schema.object([
                "description": Schema.string("What was eaten, with amounts"),
                "date": Schema.date("Day eaten (default today)"),
                "time": Schema.string("Time eaten, HH:MM"),
                "meal": meal,
                "kcal": Schema.integer("Calories"),
                "protein_g": Schema.number("Protein in grams"),
                "carbs_g": Schema.number("Carbohydrates in grams"),
                "fat_g": Schema.number("Fat in grams"),
                "fiber_g": Schema.number("Fiber in grams"),
            ], required: ["description"]),
            annotations: write
        ),
        Tool(
            name: "log_strength",
            title: "Log strength sets",
            description: "Record sets of one exercise. Weights are in kilograms; use 0 for bodyweight exercises.",
            inputSchema: Schema.object([
                "exercise": Schema.string("Exercise name, e.g. Bench press"),
                "sets": Schema.list(of: Schema.object([
                    "reps": Schema.integer("Repetitions"),
                    "weight_kg": Schema.number("Load in kilograms"),
                    "rpe": Schema.number("Rate of perceived exertion, 1-10"),
                ], required: ["reps"]), "One item per set"),
                "date": Schema.date("Day trained (default today)"),
                "activity_id": Schema.integer("Garmin activity id this belongs to"),
                "notes": Schema.string("Notes"),
            ], required: ["exercise", "sets"]),
            annotations: write
        ),
        Tool(
            name: "set_goal",
            title: "Set a goal",
            description: "Create a goal such as a target bodyweight, a lift, or a calorie or protein target. By default the previous active goal of the same kind is retired.",
            inputSchema: Schema.object([
                "kind": Schema.string("Goal kind, e.g. bodyweight, daily_kcal, daily_protein, bench_press_1rm"),
                "target": Schema.string("Target with unit, e.g. 80 kg, 3000 kcal"),
                "start_date": Schema.date("Start (default today)"),
                "target_date": Schema.date("Deadline"),
                "notes": Schema.string("Notes"),
                "replace": Schema.boolean("Retire the current active goal of the same kind (default true)"),
            ], required: ["kind", "target"]),
            annotations: write
        ),
        Tool(
            name: "plan_training",
            title: "Plan training",
            description: "Add sessions to the training plan. Ask the user before replacing existing plans.",
            inputSchema: Schema.object([
                "sessions": Schema.list(of: Schema.object([
                    "date": Schema.date("Day"),
                    "title": Schema.string("Session title, e.g. Upper A"),
                    "focus": Schema.string("Focus, e.g. hypertrophy"),
                    "details_md": Schema.string("Exercises, sets, reps and loads in Markdown"),
                ], required: ["date", "title"]), "Sessions to add"),
                "replace_existing": Schema.boolean("Delete sessions still marked planned on those dates first (default false)"),
            ], required: ["sessions"]),
            annotations: write
        ),
        Tool(
            name: "update_training",
            title: "Update a training session",
            description: "Mark a planned session done, skipped or moved, or change its date, title or details.",
            inputSchema: Schema.object([
                "id": Schema.integer("Training plan id"),
                "status": Schema.choice(["planned", "done", "skipped", "moved"], "New status"),
                "status_notes": Schema.string("How it went or why it changed"),
                "date": Schema.date("New date"),
                "title": Schema.string("New title"),
                "details_md": Schema.string("New details"),
            ], required: ["id"]),
            annotations: edit
        ),
        Tool(
            name: "plan_meals",
            title: "Plan meals",
            description: "Add meals to the meal plan, with recipes and macros.",
            inputSchema: Schema.object([
                "meals": Schema.list(of: Schema.object([
                    "date": Schema.date("Day"),
                    "meal": meal,
                    "title": Schema.string("Dish"),
                    "recipe_md": Schema.string("Ingredients and steps in Markdown"),
                    "kcal": Schema.integer("Calories"),
                    "protein_g": Schema.number("Protein in grams"),
                    "carbs_g": Schema.number("Carbohydrates in grams"),
                    "fat_g": Schema.number("Fat in grams"),
                ], required: ["date", "meal", "title"]), "Meals to add"),
                "replace_existing": Schema.boolean("Delete the existing meal plan for those dates first (default false)"),
            ], required: ["meals"]),
            annotations: write
        ),
        Tool(
            name: "save_grocery_list",
            title: "Save a grocery list",
            description: "Save the grocery list for a week.",
            inputSchema: Schema.object([
                "items_md": Schema.string("The list in Markdown, grouped by aisle"),
                "week_start": Schema.date("Monday of the week (default this week)"),
            ], required: ["items_md"]),
            annotations: write
        ),
        Tool(
            name: "add_note",
            title: "Add a note",
            description: "Keep a note: a check-in summary, how the user felt, an injury, a decision.",
            inputSchema: Schema.object([
                "text": Schema.string("The note"),
                "date": Schema.date("Day (default today)"),
                "tags": Schema.string("Comma-separated tags, e.g. checkin,injury"),
            ], required: ["text"]),
            annotations: write
        ),
        Tool(
            name: "delete_entry",
            title: "Delete an entry",
            description: "Delete one row from a coaching table (goal, training_plan, meal_plan, grocery_list, note, meal_log, strength_log). Garmin data cannot be deleted. Confirm with the user first.",
            inputSchema: Schema.object([
                "table": Schema.choice(coachTables, "Table"),
                "id": Schema.integer("Row id"),
            ], required: ["table", "id"]),
            annotations: Tool.Annotations(readOnlyHint: false, destructiveHint: true, idempotentHint: true, openWorldHint: false)
        ),
    ]
}
