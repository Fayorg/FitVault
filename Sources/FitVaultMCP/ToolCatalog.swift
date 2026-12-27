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

    static let requestable = DataKind.allCases.filter { $0 != .everything && $0 != .activityDetails }.map(\.rawValue)

    static let duringDay = "Adds the values during the day (default false). At most 3 days, default today"

    static let requestAccess = Tool(
        name: "request_access",
        title: "Ask for access",
        description: "Ask the user once for several kinds of data, before calling the tools that read them, so they see one question instead of one per tool. Ask only for what you need and for the shortest period. goals and profile have no dates. A night has the date it ended on, so last night is today. The details of an activity can't be asked for in advance: read_activity asks for each one.",
        inputSchema: Schema.object([
            "data": Schema.list(of: Schema.object([
                "kind": Schema.choice(requestable, "Kind of data"),
                "from": from,
                "to": to,
            ], required: ["kind"]), "One item per kind of data, each with its own period"),
        ], required: ["data"]),
        annotations: read
    )

    static let readTools: [Tool] = [
        Tool(
            name: "vault_overview",
            title: "Vault overview",
            description: "Start here. Today's date, which kinds of data exist and for which dates, and the last sync. No values.",
            inputSchema: Schema.object([:]),
            annotations: read
        ),
        Tool(
            name: "read_sleep",
            title: "Sleep",
            description: "Nights with times, stages in hours, score, and heart rate, stress, breathing and blood oxygen while asleep. stages: true adds when each stage started and ended (at most 14 nights, default the latest). Default: the last 7 nights. At most 366.",
            inputSchema: Schema.object([
                "from": from,
                "to": to,
                "stages": Schema.boolean("Add the stage-by-stage timeline (default false)"),
            ]),
            annotations: read
        ),
        Tool(
            name: "read_heart_rate",
            title: "Heart rate and HRV",
            description: "Per day: resting, lowest and highest heart rate, overnight HRV with its baseline, blood oxygen and breathing. during_day: true adds the curves. Default: the last 7 days. At most 366.",
            inputSchema: Schema.object([
                "from": from,
                "to": to,
                "during_day": Schema.boolean(duringDay),
                "every_min": Schema.integer("Minutes per point of the heart rate curve, 2 to 60 (default 15)"),
            ]),
            annotations: read
        ),
        Tool(
            name: "read_stress",
            title: "Stress and Body Battery",
            description: "Per day: stress level, time in each stress level, and Body Battery. during_day: true adds the Body Battery curve; stress has no curve. Default: the last 7 days. At most 366.",
            inputSchema: Schema.object([
                "from": from,
                "to": to,
                "during_day": Schema.boolean(duringDay),
                "every_min": Schema.integer("Minutes per point of the curve, 2 to 60 (default 15)"),
            ]),
            annotations: read
        ),
        Tool(
            name: "read_steps",
            title: "Steps and calories burned",
            description: "Per day: steps, distance, floors, active minutes and calories burned. during_day: true adds steps per 15 minutes. Default: the last 7 days. At most 366.",
            inputSchema: Schema.object(["from": from, "to": to, "during_day": Schema.boolean(duringDay)]),
            annotations: read
        ),
        Tool(
            name: "read_weight",
            title: "Weight and body composition",
            description: "Bodyweight with 7-day averages, the change and rate per week over the period, body composition, and weight goals set in Garmin. Default: the last 30 days.",
            inputSchema: Schema.object(["from": from, "to": to]),
            annotations: read
        ),
        Tool(
            name: "list_activities",
            title: "List activities",
            description: "A preview of the recorded activities, newest first: id, name, type, time, distance, calories, average heart rate and training load. Allowing the list doesn't allow read_activity. Default: the last 30 days, 50 activities.",
            inputSchema: Schema.object([
                "from": from,
                "to": to,
                "type": Schema.string("Part of the activity type, e.g. strength_training, running, cycling"),
                "limit": Schema.integer("Maximum rows (default 50, at most 500)"),
            ]),
            annotations: read
        ),
        Tool(
            name: "read_activity",
            title: "One activity",
            description: "All details of one activity. The user is asked for each activity, so read only the ones you need. Garmin's summary and sets (with edits made in Garmin Connect), the workout, sets the user logged, and under recorded what the watch saved in its FIT file. The file gives summary, laps and sets by default; ask for more with sections. For the time series, add records or set max_points, from_s, to_s or fields. GPS positions are left out unless the user shares locations in FitVault Settings.",
            inputSchema: Schema.object([
                "id": Schema.integer("Activity id, from list_activities"),
                "sections": Schema.list(of: Schema.choice(fitSections, "Section"), "Parts of the file to return (default summary, laps, sets)"),
                "max_points": Schema.integer("Time-series points (default 150, at most 2000)"),
                "from_s": Schema.number("Start of the time series, in seconds since the start"),
                "to_s": Schema.number("End of the time series, in seconds since the start"),
                "fields": Schema.list(of: Schema.string("Field"), "Time-series fields, e.g. heart_rate, speed_mps, altitude_m (default: all)"),
            ], required: ["id"]),
            annotations: read
        ),
        Tool(
            name: "read_strength",
            title: "Strength sets",
            description: "Sets the user logged, a summary per exercise (best weight, estimated 1RM, volume) and the sets the watch counted. Default: the last 30 days.",
            inputSchema: Schema.object([
                "from": from,
                "to": to,
                "exercise": Schema.string("Part of the exercise name"),
            ]),
            annotations: read
        ),
        Tool(
            name: "read_food",
            title: "Food and water",
            description: "Logged meals and water, and daily calories, protein, carbs and fat. Default: the last 7 days. At most 366.",
            inputSchema: Schema.object(["from": from, "to": to]),
            annotations: read
        ),
        Tool(
            name: "read_goals",
            title: "Goals",
            description: "The user's active goals.",
            inputSchema: Schema.object(["include_past": Schema.boolean("Also return goals that are no longer active (default false)")]),
            annotations: read
        ),
        Tool(
            name: "read_training_plan",
            title: "Training plan",
            description: "Planned and completed sessions with their status. Default: 7 days ago to 14 days ahead.",
            inputSchema: Schema.object(["from": Schema.date("First day"), "to": Schema.date("Last day")]),
            annotations: read
        ),
        Tool(
            name: "read_meal_plan",
            title: "Meal plan and grocery lists",
            description: "Planned meals with recipes, and the grocery lists of those weeks. Default: today to 7 days ahead.",
            inputSchema: Schema.object(["from": Schema.date("First day"), "to": Schema.date("Last day")]),
            annotations: read
        ),
        Tool(
            name: "read_notes",
            title: "Notes",
            description: "Notes kept with add_note, newest first. Default: the last 30 days.",
            inputSchema: Schema.object(["from": from, "to": to, "tag": Schema.string("Only notes with this tag, e.g. checkin")]),
            annotations: read
        ),
        Tool(
            name: "read_profile",
            title: "Profile and fitness level",
            description: "Garmin profile settings, heart rate zones, VO2 max over time and fitness age.",
            inputSchema: Schema.object([:]),
            annotations: read
        ),
        Tool(
            name: "read_days",
            title: "Compare several kinds of data",
            description: "One row per day or per Monday-to-Sunday week with the main numbers of the kinds you list, to compare them. The user is asked for each kind, so list only what you need; for one kind use its own tool. Default: the last 7 days, or 8 weeks by week.",
            inputSchema: Schema.object([
                "data": Schema.list(of: Schema.choice(VaultTools.comparable.map(\.rawValue), "Kind of data"), "Kinds of data"),
                "by": Schema.choice(["day", "week"], "One row per day (default) or week"),
                "from": from,
                "to": to,
            ], required: ["data"]),
            annotations: read
        ),
        Tool(
            name: "weekly_checkin",
            title: "Weekly check-in steps",
            description: "Steps for the user's weekly check-in: what to review from the past week and how to plan the next one. Call this first when the user asks for a weekly check-in or review, then follow the steps.",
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
            description: "Run one read-only SQLite SELECT, only for questions the other tools can't answer. The user is asked for every kind of data the query touches, for any date, so name the columns you need. raw_payload (original Garmin JSON per dataset and day) asks for everything. Queries stop after 5 seconds.",
            inputSchema: Schema.object([
                "sql": Schema.string("A single SELECT or WITH … SELECT statement"),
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
            description: "Record something the user ate. Estimate macros when the user does not give them, and say that they are estimates.",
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
            description: "Delete one entry the user or an AI app added. Garmin data cannot be deleted. Confirm with the user first.",
            inputSchema: Schema.object([
                "table": Schema.choice(coachTables, "Table"),
                "id": Schema.integer("Row id"),
            ], required: ["table", "id"]),
            annotations: Tool.Annotations(readOnlyHint: false, destructiveHint: true, idempotentHint: true, openWorldHint: false)
        ),
    ]
}
