import Foundation
import GarminPersonalAPI

public enum DataSourceKind: String, CaseIterable, Codable, Sendable {
    case personalAPI
    case connectWeb

    public var title: String {
        switch self {
        case .personalAPI: return "Garmin Personal API"
        case .connectWeb: return "Garmin Connect web (unofficial)"
        }
    }
}

public enum Dataset: String, CaseIterable, Codable, Sendable {
    case profile
    case activityTypes
    case heartRateZones
    case fitnessAge
    case dailySummaries
    case sleep
    case hrv
    case weight
    case vo2max
    case weightGoals
    case steps
    case stress
    case hydration
    case bodyBattery
    case wellnessActivities
    case activities
    case heartRate
    case spo2
    case hrvReadings
    case nutrition
    case womensHealth
    case stepsIntraday
    case sleepStages

    public enum Kind: Sendable, Equatable {
        case reference
        case range(maxDays: Int)
        case perDay
        case activities
    }

    public var kind: Kind {
        switch self {
        case .profile, .activityTypes, .heartRateZones, .fitnessAge:
            return .reference
        case .dailySummaries, .hrv, .weight, .vo2max, .weightGoals, .wellnessActivities:
            return .range(maxDays: 366)
        case .sleep:
            return .range(maxDays: 32)
        case .steps, .stress:
            return .range(maxDays: 28)
        case .hydration, .bodyBattery:
            return .range(maxDays: 31)
        case .heartRate, .spo2, .hrvReadings, .nutrition, .womensHealth, .stepsIntraday, .sleepStages:
            return .perDay
        case .activities:
            return .activities
        }
    }

    public var source: DataSourceKind {
        switch self {
        case .stepsIntraday, .sleepStages:
            return .connectWeb
        default:
            return .personalAPI
        }
    }

    public var enabledByDefault: Bool {
        switch self {
        case .nutrition, .womensHealth:
            return false
        default:
            return true
        }
    }

    public var title: String {
        switch self {
        case .profile: return "Profile settings"
        case .activityTypes: return "Activity types"
        case .heartRateZones: return "Heart rate zones"
        case .fitnessAge: return "Fitness age"
        case .dailySummaries: return "Daily summaries"
        case .sleep: return "Sleep"
        case .hrv: return "HRV"
        case .weight: return "Weight"
        case .vo2max: return "VO2 max"
        case .weightGoals: return "Weight goals"
        case .steps: return "Steps"
        case .stress: return "Stress"
        case .hydration: return "Hydration"
        case .bodyBattery: return "Body Battery"
        case .wellnessActivities: return "Wellness activities"
        case .activities: return "Activities"
        case .heartRate: return "Heart rate (intraday)"
        case .spo2: return "Pulse Ox"
        case .hrvReadings: return "HRV readings (overnight)"
        case .nutrition: return "Nutrition (Garmin food log)"
        case .womensHealth: return "Women's health"
        case .stepsIntraday: return "Steps (15-minute, Connect web)"
        case .sleepStages: return "Sleep stages (timeline, Connect web)"
        }
    }

    public var isDeviceData: Bool {
        switch self {
        case .sleep, .hrv, .vo2max, .steps, .stress, .bodyBattery, .wellnessActivities, .heartRate, .spo2, .hrvReadings, .stepsIntraday, .sleepStages:
            return true
        default:
            return false
        }
    }

    public var isRawOnly: Bool {
        switch self {
        case .steps, .stress, .hydration, .bodyBattery, .wellnessActivities, .spo2, .hrvReadings, .womensHealth, .activityTypes, .heartRateZones:
            return true
        default:
            return false
        }
    }

    public var isPerDayDeviceData: Bool {
        kind == .perDay && isDeviceData
    }
}

public struct RawItem: Sendable {
    public let key: String
    public let date: CalendarDate?
    public let json: JSONValue

    public init(key: String, date: CalendarDate?, json: JSONValue) {
        self.key = key
        self.date = date
        self.json = json
    }
}

func decodeModel<Model: Decodable>(_ type: Model.Type, from json: JSONValue) -> Model? {
    guard let data = try? json.data() else {
        return nil
    }
    return try? JSONDecoder().decode(Model.self, from: data)
}

extension JSONValue {
    var isEmptyPayload: Bool {
        switch self {
        case .null:
            return true
        case .array(let items):
            return items.isEmpty
        case .object(let object):
            return object.isEmpty || object.values.allSatisfy(\.isNull)
        default:
            return false
        }
    }

    func number(_ path: String...) -> Double? {
        var current: JSONValue? = self
        for key in path {
            current = current?[key]
        }
        return current?.doubleValue
    }

    func string(_ path: String...) -> String? {
        var current: JSONValue? = self
        for key in path {
            current = current?[key]
        }
        return current?.stringValue
    }
}

func rangeKey(_ from: CalendarDate, _ to: CalendarDate) -> String {
    "\(from)..\(to)"
}

func splitByDate(_ json: JSONValue?, items: (JSONValue) -> [JSONValue]?, date: (JSONValue) -> String?) -> [RawItem]? {
    guard let json, let list = items(json) else {
        return nil
    }
    var result: [RawItem] = []
    for item in list {
        guard let text = date(item), let day = CalendarDate(text) else {
            return nil
        }
        result.append(RawItem(key: day.description, date: day, json: item))
    }
    return result
}
