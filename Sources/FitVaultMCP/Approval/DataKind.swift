public enum DataKind: String, Codable, Sendable, Hashable, CaseIterable {
    case sleep
    case heartRate = "heart_rate"
    case stress
    case steps
    case weight
    case activities
    case food
    case goals
    case trainingPlan = "training_plan"
    case mealPlan = "meal_plan"
    case notes
    case profile
    case everything

    public var title: String {
        switch self {
        case .sleep: return "Sleep"
        case .heartRate: return "Heart rate and HRV"
        case .stress: return "Stress and Body Battery"
        case .steps: return "Steps and calories burned"
        case .weight: return "Weight and body composition"
        case .activities: return "Activities and strength sets"
        case .food: return "Food and water"
        case .goals: return "Goals"
        case .trainingPlan: return "Training plan"
        case .mealPlan: return "Meal plan and grocery lists"
        case .notes: return "Notes"
        case .profile: return "Profile and fitness level"
        case .everything: return "Everything in your vault"
        }
    }

    public var changeTitle: String {
        switch self {
        case .activities: return "Strength sets"
        case .food: return "Food log"
        default: return title
        }
    }

    var includes: String? {
        switch self {
        case .sleep: return "Times, stages and score, plus heart rate, breathing, blood oxygen and stress while asleep."
        case .heartRate: return "Heart rate, HRV, blood oxygen and breathing, day and night."
        case .stress, .goals, .trainingPlan, .mealPlan, .notes: return nil
        case .steps: return "Steps, distance, floors, active minutes and calories burned."
        case .weight: return "Weight, body fat, muscle mass and your weight goals in Garmin."
        case .activities: return "Every activity with its laps, heart rate and sets, plus the sets you logged yourself."
        case .food: return "Meals, calories, protein, carbs, fat and water."
        case .profile: return "Age, units, time zone, training days, heart rate zones, VO2 max and fitness age."
        case .everything: return "All your data, including your notes, and women's health if you sync it."
        }
    }

    var noun: String {
        self == .everything ? "everything in your vault" : Self.yours(title)
    }

    var changeNoun: String {
        Self.yours(changeTitle)
    }

    var isDated: Bool {
        self != .goals && self != .profile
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
