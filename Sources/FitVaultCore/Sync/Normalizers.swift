import Foundation
import GarminPersonalAPI
import GRDB

enum Normalize {
    static func seconds(fromMilliseconds value: Int?) -> Int? {
        value.map { $0 / 1000 }
    }

    static func kilograms(fromGrams value: Double?) -> Double? {
        value.map { ($0 / 1000 * 1000).rounded() / 1000 }
    }

    static func kilograms(fromGrams value: Int?) -> Double? {
        kilograms(fromGrams: value.map(Double.init))
    }

    static func dailySummary(_ db: Database, _ item: RawItem) throws -> Int {
        guard let date = item.date, let summary = decodeModel(UserDailySummaryV2DTO.self, from: item.json) else {
            return 0
        }
        let stress = summary.stress
        try db.upsert("daily_summary", [
            ("date", date.description),
            ("steps", summary.movement?.steps?.value),
            ("step_goal", summary.movement?.steps?.goal),
            ("distance_m", summary.movement?.steps?.distanceInMeters),
            ("floors_ascended", summary.movement?.floorsAscended?.value),
            ("floors_descended", summary.movement?.floorsDescended?.value),
            ("total_kcal", summary.calories?.burnedTotal),
            ("active_kcal", summary.calories?.burnedActive),
            ("bmr_kcal", summary.calories?.burnedResting),
            ("consumed_kcal", summary.calories?.consumedValue),
            ("resting_hr", summary.heartRate?.restingValue),
            ("min_hr", summary.heartRate?.minValue),
            ("max_hr", summary.heartRate?.maxValue),
            ("intensity_minutes_moderate", summary.intensityMinutes?.moderate),
            ("intensity_minutes_vigorous", summary.intensityMinutes?.vigorous),
            ("intensity_minutes_goal", summary.intensityMinutes?.goal),
            ("stress_avg", stress?.avgLevel),
            ("stress_max", stress?.maxLevel),
            ("stress_rest_s", seconds(fromMilliseconds: stress?.restDurationInMillis)),
            ("stress_low_s", seconds(fromMilliseconds: stress?.lowStressDurationInMillis)),
            ("stress_medium_s", seconds(fromMilliseconds: stress?.mediumStressDurationInMillis)),
            ("stress_high_s", seconds(fromMilliseconds: stress?.highStressDurationInMillis)),
            ("stress_activity_s", seconds(fromMilliseconds: stress?.activityDurationInMillis)),
            ("stress_qualifier", stress?.qualifier),
            ("body_battery_min", summary.bodyBattery?.minValue),
            ("body_battery_max", summary.bodyBattery?.maxValue),
            ("body_battery_charged", summary.bodyBattery?.chargedValue),
            ("body_battery_drained", summary.bodyBattery?.drainedValue),
            ("body_battery_end", summary.bodyBattery?.endOfDayValue),
            ("respiration_avg", summary.respiration?.avgValue),
            ("spo2_avg", summary.pulseOx?.avgValue),
            ("hydration_ml", summary.hydration?.consumedInMl),
            ("hydration_goal_ml", summary.hydration?.goalInMl),
            ("includes_wellness", summary.includesWellnessData),
            ("includes_activity", summary.includesActivityData),
            ("source", summary.source),
        ], conflict: ["date"])
        return 1
    }

    static func sleep(_ db: Database, _ item: RawItem) throws -> Int {
        guard let date = item.date, let sleep = decodeModel(DailySleepDTO.self, from: item.json) else {
            return 0
        }
        guard (sleep.sleepTimeSeconds ?? 0) > 0 || sleep.sleepStartTimestampGMT != nil else {
            try db.execute(sql: "DELETE FROM sleep WHERE date = ?", arguments: [date.description])
            return 0
        }
        let overall = sleep.sleepScores?["overall"]
        try db.upsert("sleep", [
            ("date", date.description),
            ("start_gmt", Timestamp.gmt(epochMilliseconds: sleep.sleepStartTimestampGMT)),
            ("end_gmt", Timestamp.gmt(epochMilliseconds: sleep.sleepEndTimestampGMT)),
            ("start_local", Timestamp.local(epochMilliseconds: sleep.sleepStartTimestampLocal)),
            ("end_local", Timestamp.local(epochMilliseconds: sleep.sleepEndTimestampLocal)),
            ("duration_s", sleep.sleepTimeSeconds),
            ("deep_s", sleep.deepSleepSeconds),
            ("light_s", sleep.lightSleepSeconds),
            ("rem_s", sleep.remSleepSeconds),
            ("awake_s", sleep.awakeSleepSeconds),
            ("nap_s", sleep.napTimeSeconds),
            ("unmeasurable_s", sleep.unmeasurableSleepSeconds),
            ("score", overall?.value),
            ("score_qualifier", overall?.qualifierKey),
            ("avg_hr", sleep.avgHeartRate),
            ("avg_stress", sleep.avgSleepStress),
            ("avg_respiration", sleep.averageRespirationValue),
            ("avg_spo2", sleep.averageSpO2Value),
            ("lowest_spo2", sleep.lowestSpO2Value),
            ("awake_count", sleep.awakeCount),
            ("need_minutes", sleep.sleepNeed?.actual),
            ("feedback", sleep.sleepScoreFeedback),
        ], conflict: ["date"])
        return 1
    }

    static func hrv(_ db: Database, _ item: RawItem) throws -> Int {
        guard let date = item.date, let summary = decodeModel(HrvSummaryDTO.self, from: item.json) else {
            return 0
        }
        try db.upsert("hrv", [
            ("date", date.description),
            ("last_night_avg_ms", summary.lastNightAvg),
            ("last_night_5min_high_ms", summary.lastNight5MinHigh),
            ("weekly_avg_ms", summary.weeklyAvg),
            ("baseline_low_ms", summary.baseline?.balancedLow),
            ("baseline_high_ms", summary.baseline?.balancedUpper),
            ("status", summary.status),
            ("feedback", summary.feedbackPhrase),
        ], conflict: ["date"])
        return 1
    }

    static func weight(_ db: Database, _ items: [RawItem], from: CalendarDate, to: CalendarDate) throws -> Int {
        try db.execute(sql: "DELETE FROM weight WHERE date BETWEEN ? AND ?", arguments: [from.description, to.description])
        var count = 0
        for item in items {
            guard let summary = decodeModel(DailyWeightSummary.self, from: item.json) else {
                continue
            }
            for entry in summary.allWeightMetrics ?? [] {
                guard let timestamp = entry.timestampGMT ?? entry.date else {
                    continue
                }
                let day = entry.calendarDate.flatMap { CalendarDate($0) } ?? item.date
                guard let day else {
                    continue
                }
                try db.upsert("weight", [
                    ("ts_gmt", Int(timestamp)),
                    ("date", day.description),
                    ("weight_kg", kilograms(fromGrams: entry.weight)),
                    ("bmi", entry.bmi),
                    ("body_fat_pct", entry.bodyFat),
                    ("body_water_pct", entry.bodyWater),
                    ("muscle_mass_kg", kilograms(fromGrams: entry.muscleMass)),
                    ("bone_mass_kg", kilograms(fromGrams: entry.boneMass)),
                    ("visceral_fat", entry.visceralFat),
                    ("metabolic_age", entry.metabolicAge),
                    ("physique_rating", entry.physiqueRating),
                    ("source", entry.sourceType),
                    ("sample_pk", entry.samplePk),
                ], conflict: ["ts_gmt"])
                count += 1
            }
        }
        return count
    }

    static func vo2max(_ db: Database, _ item: RawItem) throws -> Int {
        guard let metrics = decodeModel(MaxMetDTO.self, from: item.json) else {
            return 0
        }
        var count = 0
        for (sport, value) in [("generic", metrics.generic), ("cycling", metrics.cycling), ("rowing", metrics.rowing)] {
            guard let value, value.vo2MaxValue != nil || value.vo2MaxPreciseValue != nil,
                  let date = value.calendarDate.flatMap({ CalendarDate($0) }) ?? item.date
            else {
                continue
            }
            try db.upsert("vo2max", [
                ("date", date.description),
                ("sport", sport),
                ("value", value.vo2MaxValue),
                ("precise_value", value.vo2MaxPreciseValue),
            ], conflict: ["date", "sport"])
            count += 1
        }
        return count
    }

    static func weightGoals(_ db: Database, _ json: JSONValue) throws -> Int {
        guard let goals = decodeModel(UserGoalsRangeDTO.self, from: json) else {
            return 0
        }
        var count = 0
        for goal in goals.userGoals ?? [] {
            guard let start = goal.startDate?.localDate ?? goal.startDate?.date.map({ String($0.prefix(10)) }) else {
                continue
            }
            let value = goal.goalValue.map { $0 > 1000 ? $0 / 1000 : $0 }
            try db.upsert("weight_goal", [
                ("start_date", start),
                ("end_date", goal.endDate?.localDate ?? goal.endDate?.date.map { String($0.prefix(10)) }),
                ("goal_kg", value),
                ("goal_type", goal.userGoalType ?? goal.userGoalCategory),
            ], conflict: ["start_date"])
            count += 1
        }
        return count
    }

    static func heartRate(_ db: Database, _ date: CalendarDate, _ json: JSONValue) throws -> Int {
        guard let day = decodeModel(DailyHeartRateDTO.self, from: json),
              day.restingHeartRate != nil || day.minHeartRate != nil || day.maxHeartRate != nil
        else {
            return 0
        }
        try db.upsert("heart_rate_daily", [
            ("date", date.description),
            ("resting_bpm", day.restingHeartRate),
            ("min_bpm", day.minHeartRate),
            ("max_bpm", day.maxHeartRate),
            ("resting_7d_avg_bpm", day.lastSevenDaysAvgRestingHeartRate),
        ], conflict: ["date"])
        return 1
    }

    static func nutrition(_ db: Database, _ date: CalendarDate, _ json: JSONValue) throws -> Int {
        guard let log = decodeModel(DailyNutritionSummaryDTO.self, from: json) else {
            return 0
        }
        try db.execute(sql: "DELETE FROM food_log WHERE date = ?", arguments: [date.description])
        let content = log.dailyNutritionContent
        let goals = log.dailyNutritionGoals
        guard content?.calories != nil || !(log.mealDetails ?? []).isEmpty else {
            try db.execute(sql: "DELETE FROM nutrition_daily WHERE date = ?", arguments: [date.description])
            return 0
        }
        try db.upsert("nutrition_daily", [
            ("date", date.description),
            ("kcal", content?.calories),
            ("protein_g", content?.protein),
            ("carbs_g", content?.carbs),
            ("fat_g", content?.fat),
            ("goal_kcal", goals?.adjustedCalories ?? goals?.calories),
            ("goal_protein_g", goals?.adjustedProtein ?? goals?.protein),
            ("goal_carbs_g", goals?.adjustedCarbs ?? goals?.carbs),
            ("goal_fat_g", goals?.adjustedFat ?? goals?.fat),
        ], conflict: ["date"])
        var index = 0
        for meal in log.mealDetails ?? [] {
            for food in meal.loggedFoods ?? [] {
                let nutrition = food.nutritionContent
                try db.upsert("food_log", [
                    ("date", date.description),
                    ("idx", index),
                    ("meal", meal.meal?.mealName ?? meal.meal?.defaultMealName),
                    ("food_name", food.foodMetaData?.foodName),
                    ("servings", food.servingQty),
                    ("kcal", nutrition?.calories),
                    ("protein_g", nutrition?.protein),
                    ("carbs_g", nutrition?.carbs),
                    ("fat_g", nutrition?.fat),
                    ("fiber_g", nutrition?.fiber),
                ], conflict: ["date", "idx"])
                index += 1
            }
        }
        return 1 + index
    }

    static func hasSteps(_ json: JSONValue) -> Bool {
        (json.arrayValue ?? []).contains { ($0.number("steps") ?? 0) > 0 || ($0.number("pushes") ?? 0) > 0 }
    }

    static func stepsIntraday(_ db: Database, _ date: CalendarDate, _ json: JSONValue) throws -> Int {
        try db.execute(sql: "DELETE FROM steps_interval WHERE date = ?", arguments: [date.description])
        guard hasSteps(json) else {
            return 0
        }
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.timeZone = TimeZone(identifier: "UTC")
        parser.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        let buckets: [StepsBucket] = (json.arrayValue ?? []).compactMap { entry in
            guard let start = Timestamp.garminLocal(entry.string("startGMT")).flatMap(parser.date(from:)) else {
                return nil
            }
            let end = Timestamp.garminLocal(entry.string("endGMT")).flatMap(parser.date(from:)).flatMap { $0 > start ? $0 : nil }
            return StepsBucket(
                start: start,
                end: end ?? start.addingTimeInterval(900),
                steps: Int((entry.number("steps") ?? 0).rounded()),
                pushes: entry.number("pushes").map { Int($0.rounded()) },
                level: entry.string("primaryActivityLevel"),
                constant: entry["activityLevelConstant"]?.boolValue
            )
        }
        guard let first = buckets.map(\.start).min(), let last = buckets.map(\.end).max() else {
            return 0
        }
        let zone = try String.fetchOne(db, sql: "SELECT value FROM profile WHERE key = 'time_zone'").flatMap(TimeZone.init(identifier:))
        let offset = localOffset(for: date, first: first, last: last, zone: zone)
        for bucket in buckets {
            let seconds = TimeInterval(offset(bucket.start))
            try db.upsert("steps_interval", [
                ("date", date.description),
                ("start_gmt", Timestamp.iso(bucket.start)),
                ("end_gmt", Timestamp.iso(bucket.end)),
                ("start_local", parser.string(from: bucket.start.addingTimeInterval(seconds))),
                ("end_local", parser.string(from: bucket.end.addingTimeInterval(seconds))),
                ("steps", bucket.steps),
                ("pushes", bucket.pushes),
                ("activity_level", bucket.level),
                ("activity_level_constant", bucket.constant.map { $0 ? 1 : 0 }),
            ], conflict: ["date", "start_gmt"])
        }
        return buckets.count
    }

    static func hasSleepLevels(_ json: JSONValue) -> Bool {
        !(json["sleepLevels"]?.arrayValue ?? []).isEmpty
    }

    static func sleepStage(_ level: Double?) -> SleepStage {
        switch level.map({ Int($0.rounded()) }) {
        case 0: return .deep
        case 1: return .light
        case 2: return .rem
        case 3: return .awake
        default: return .unknown
        }
    }

    static func sleepStages(_ db: Database, _ date: CalendarDate, _ json: JSONValue) throws -> Int {
        try db.execute(sql: "DELETE FROM sleep_stage WHERE date = ?", arguments: [date.description])
        guard hasSleepLevels(json) else {
            return 0
        }
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.timeZone = TimeZone(identifier: "UTC")
        parser.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        let segments: [(start: Date, end: Date, stage: SleepStage)] = (json["sleepLevels"]?.arrayValue ?? []).compactMap { entry in
            guard let start = Timestamp.garminLocal(entry.string("startGMT")).flatMap(parser.date(from:)),
                  let end = Timestamp.garminLocal(entry.string("endGMT")).flatMap(parser.date(from:)),
                  end > start else {
                return nil
            }
            return (start, end, sleepStage(entry.number("activityLevel")))
        }
        let offset = try sleepOffset(db, json)
        for segment in segments {
            let seconds = TimeInterval(offset(segment.start))
            try db.upsert("sleep_stage", [
                ("date", date.description),
                ("start_gmt", Timestamp.iso(segment.start)),
                ("end_gmt", Timestamp.iso(segment.end)),
                ("start_local", parser.string(from: segment.start.addingTimeInterval(seconds))),
                ("end_local", parser.string(from: segment.end.addingTimeInterval(seconds))),
                ("stage", segment.stage.rawValue),
                ("duration_s", Int(segment.end.timeIntervalSince(segment.start).rounded())),
            ], conflict: ["date", "start_gmt"])
        }
        return segments.count
    }

    static func sleepOffset(_ db: Database, _ json: JSONValue) throws -> (Date) -> Int {
        if let local = json.number("dailySleepDTO", "sleepStartTimestampLocal"), let gmt = json.number("dailySleepDTO", "sleepStartTimestampGMT") {
            let seconds = Int(((local - gmt) / 1000).rounded())
            return { _ in seconds }
        }
        if let zone = try String.fetchOne(db, sql: "SELECT value FROM profile WHERE key = 'time_zone'").flatMap(TimeZone.init(identifier:)) {
            return { zone.secondsFromGMT(for: $0) }
        }
        return { _ in 0 }
    }

    static func localOffset(for date: CalendarDate, first: Date, last: Date, zone: TimeZone?) -> (Date) -> Int {
        let dayOffset = Int(date.startOfDay(in: TimeZone(identifier: "UTC")!).timeIntervalSince(first).rounded())
        if let zone, zone.secondsFromGMT(for: first) == dayOffset || zone.secondsFromGMT(for: last.addingTimeInterval(-1)) == dayOffset {
            return { zone.secondsFromGMT(for: $0) }
        }
        return { _ in dayOffset }
    }

    static func profile(_ db: Database, _ json: JSONValue, now: Date) throws -> Int {
        guard let settings = decodeModel(UserSettingsDTO.self, from: json) else {
            return 0
        }
        let values: [(String, String?)] = [
            ("measurement_system", settings.measurementSystem),
            ("time_zone", settings.timeZone),
            ("locale", settings.preferredLocale),
            ("first_day_of_week", settings.firstDayOfWeek?.dayName),
            ("available_training_days", settings.availableTrainingDays?.joined(separator: ",")),
            ("preferred_long_training_days", settings.preferredLongTrainingDays?.joined(separator: ",")),
            ("hydration_unit", settings.hydrationMeasurementUnit),
        ]
        return try storeProfile(db, values, source: "garmin", now: now)
    }

    static func fitnessAge(_ db: Database, _ json: JSONValue, now: Date) throws -> Int {
        guard let age = decodeModel(FitnessAgeDTO.self, from: json) else {
            return 0
        }
        let format: (Double?) -> String? = { $0.map { String(format: "%.1f", $0) } }
        let values: [(String, String?)] = [
            ("chronological_age", age.chronologicalAge.map(String.init)),
            ("fitness_age", format(age.fitnessAge)),
            ("achievable_fitness_age", format(age.achievableFitnessAge)),
        ]
        return try storeProfile(db, values, source: "garmin", now: now)
    }

    static func storeProfile(_ db: Database, _ values: [(String, String?)], source: String, now: Date) throws -> Int {
        var count = 0
        for (key, value) in values {
            guard let value, !value.isEmpty else {
                continue
            }
            try db.upsert("profile", [
                ("key", key),
                ("value", value),
                ("source", source),
                ("updated_at", Timestamp.iso(now)),
            ], conflict: ["key"])
            count += 1
        }
        return count
    }

    static func activity(_ db: Database, _ activity: SummarizedActivityDTO) throws -> Int {
        guard let id = activity.activityId else {
            return 0
        }
        let startLocal = Timestamp.garminLocal(activity.startTimeLocal)
        try db.upsert("activity", [
            ("id", id),
            ("date", startLocal.map { String($0.prefix(10)) }),
            ("start_local", startLocal),
            ("start_gmt", activity.startTimeGMT.map { Timestamp.garminLocal($0).map { $0 + "Z" } ?? $0 }),
            ("type_key", activity.activityType?.typeKey),
            ("parent_type_id", activity.activityType?.parentTypeId),
            ("name", activity.activityName),
            ("duration_s", activity.duration),
            ("elapsed_s", activity.elapsedDuration),
            ("moving_s", activity.movingDuration),
            ("distance_m", activity.distance),
            ("kcal", activity.calories),
            ("avg_hr", activity.averageHR),
            ("max_hr", activity.maxHR),
            ("aerobic_te", activity.aerobicTrainingEffect),
            ("anaerobic_te", activity.anaerobicTrainingEffect),
            ("training_load", activity.activityTrainingLoad),
            ("training_effect_label", activity.trainingEffectLabel),
            ("total_sets", activity.totalSets),
            ("active_sets", activity.activeSets),
            ("total_reps", activity.totalReps),
            ("elevation_gain_m", activity.elevationGain),
            ("steps", activity.steps),
            ("avg_speed_mps", activity.averageSpeed),
            ("moderate_minutes", activity.moderateIntensityMinutes),
            ("vigorous_minutes", activity.vigorousIntensityMinutes),
            ("body_battery_delta", activity.differenceBodyBattery),
            ("manufacturer", activity.manufacturer),
            ("is_manual", activity.isManualActivity),
        ], conflict: ["id"])

        try db.execute(sql: "DELETE FROM exercise_set WHERE activity_id = ?", arguments: [id])
        var count = 1
        for (index, set) in (activity.summarizedExerciseSets ?? []).enumerated() {
            try db.upsert("exercise_set", [
                ("activity_id", id),
                ("idx", index),
                ("category", set.category),
                ("sub_category", set.subCategory),
                ("sets", set.sets),
                ("reps", set.reps),
                ("max_weight_kg", kilograms(fromGrams: set.maxWeight)),
                ("volume_kg", kilograms(fromGrams: set.volume)),
                ("duration_s", set.duration.map { $0 / 1000 }),
            ], conflict: ["activity_id", "idx"])
            count += 1
        }
        return count
    }

    static func workouts(_ db: Database, activityId: Int, _ json: JSONValue) throws -> Int {
        guard let workouts = decodeModel([ActivityWorkoutDTO].self, from: json) else {
            return 0
        }
        try db.execute(sql: "DELETE FROM workout_step WHERE activity_id = ?", arguments: [activityId])
        var count = 0
        for (workoutIndex, workout) in workouts.enumerated() {
            for (position, step) in (workout.steps ?? []).enumerated() {
                try db.upsert("workout_step", [
                    ("activity_id", activityId),
                    ("workout_idx", workout.index ?? workoutIndex),
                    ("step_idx", step.stepIndex ?? position),
                    ("workout_name", workout.workoutName),
                    ("name", step.name),
                    ("intensity", step.intensity),
                    ("exercise_category", step.exerciseCategory),
                    ("exercise_name", step.exerciseName),
                    ("exercise_weight_value", step.exerciseWeightValue),
                    ("weight_display_unit", step.weightDisplayUnit),
                    ("duration_type", step.durationType),
                    ("duration_value", step.durationValue),
                    ("target_type", step.targetType),
                    ("target_value", step.targetValue),
                    ("notes", step.notes),
                ], conflict: ["activity_id", "workout_idx", "step_idx"])
                count += 1
            }
        }
        return count
    }
}

struct StepsBucket {
    let start: Date
    let end: Date
    let steps: Int
    let pushes: Int?
    let level: String?
    let constant: Bool?
}
