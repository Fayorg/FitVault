public enum DataKind: String, Codable, Sendable, Hashable, CaseIterable {
    case sleep
    case heartRate = "heart_rate"
    case stress
    case steps
    case weight
    case activities
    case activityDetails = "activity_details"
    case strengthSets = "strength_sets"
    case food
    case goals
    case trainingPlan = "training_plan"
    case mealPlan = "meal_plan"
    case notes
    case womensHealth = "womens_health"
    case profile
    case everything

    public var title: String {
        switch self {
        case .sleep: return "Sleep"
        case .heartRate: return "Heart rate and HRV"
        case .stress: return "Stress and Body Battery"
        case .steps: return "Steps and calories burned"
        case .weight: return "Weight and body composition"
        case .activities: return "Activity list"
        case .activityDetails: return "Activity details"
        case .strengthSets: return "Strength sets"
        case .food: return "Food and water"
        case .goals: return "Goals"
        case .trainingPlan: return "Training plan"
        case .mealPlan: return "Meal plan and grocery lists"
        case .notes: return "Notes"
        case .womensHealth: return "Women's health"
        case .profile: return "Profile and fitness level"
        case .everything: return "Everything in your vault"
        }
    }

    public var changeTitle: String {
        self == .food ? "Food log" : title
    }

    var includes: String? {
        switch self {
        case .sleep: return "Times, stages and score, plus heart rate, breathing, blood oxygen and stress while asleep."
        case .heartRate: return "Heart rate, HRV, blood oxygen and breathing, per day and during the day."
        case .stress: return "Stress and Body Battery, per day and during the day."
        case .goals, .trainingPlan, .mealPlan, .notes, .everything: return nil
        case .womensHealth: return "What Garmin stores about your cycle."
        case .steps: return "Steps, distance, floors, active minutes and calories burned, per day and during the day."
        case .weight: return "Weight, body fat, muscle mass and your weight goals in Garmin."
        case .activities: return "Only a preview of each activity: type, time, distance, calories, average heart rate and training load."
        case .activityDetails: return "Everything your watch recorded, such as laps, heart rate and sets."
        case .strengthSets: return "Exercises, sets, reps and weights, from your watch and the ones you logged yourself."
        case .food: return "Meals, calories, protein, carbs, fat and water."
        case .profile: return "Age, units, time zone, training days, heart rate zones, VO2 max and fitness age."
        }
    }

    var noun: String {
        switch self {
        case .everything: return "everything in your vault"
        case .womensHealth: return "your women's health data"
        default: return Self.yours(title)
        }
    }

    var changeNoun: String {
        Self.yours(changeTitle)
    }

    var isDated: Bool {
        self != .goals && self != .profile
    }

    var namesPlaces: Bool {
        self == .activities || self == .activityDetails || self == .everything
    }

    var isPlan: Bool {
        self == .trainingPlan || self == .mealPlan
    }

    func covers(_ other: DataKind) -> Bool {
        self == other || self == .everything
    }

    private static func yours(_ title: String) -> String {
        "your \(title.prefix(1).lowercased())\(title.dropFirst())"
    }
}
