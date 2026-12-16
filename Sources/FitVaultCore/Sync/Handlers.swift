import Foundation
import GarminConnectWeb
import GarminPersonalAPI
import GRDB

public protocol GarminDataSource: Sendable {
    func fetch<Response: Sendable>(_ endpoint: Endpoint<Response>) async throws -> RawResponse
}

extension GarminPersonalAPIClient: GarminDataSource {
    public func fetch<Response: Sendable>(_ endpoint: Endpoint<Response>) async throws -> RawResponse {
        try await sendRaw(endpoint)
    }
}

extension ConnectWebClient: GarminDataSource {
    public func fetch<Response: Sendable>(_ endpoint: Endpoint<Response>) async throws -> RawResponse {
        try await sendRaw(endpoint)
    }
}

struct RangeHandler: Sendable {
    let fetch: @Sendable (any GarminDataSource, CalendarDate, CalendarDate) async throws -> RawResponse
    let split: @Sendable (JSONValue?) -> [RawItem]?
    let isMeaningful: @Sendable (JSONValue) -> Bool
    let normalize: @Sendable (Database, [RawItem], CalendarDate, CalendarDate) throws -> Int
}

struct PerDayHandler: Sendable {
    let fetch: @Sendable (any GarminDataSource, CalendarDate) async throws -> RawResponse
    let isMeaningful: @Sendable (JSONValue) -> Bool
    let normalize: @Sendable (Database, CalendarDate, JSONValue) throws -> Int
    var keepsEarlierData = false
    var wanted: (@Sendable (Database, CalendarDate) throws -> Bool)?
}

struct ReferenceHandler: Sendable {
    let fetch: @Sendable (any GarminDataSource, CalendarDate) async throws -> RawResponse
    let key: @Sendable (CalendarDate) -> String
    let normalize: @Sendable (Database, JSONValue, Date) throws -> Int
}

private func positive(_ value: Double?) -> Bool {
    (value ?? 0) > 0
}

private func perItem(_ normalize: @escaping @Sendable (Database, RawItem) throws -> Int) -> @Sendable (Database, [RawItem], CalendarDate, CalendarDate) throws -> Int {
    { db, items, _, _ in
        try items.reduce(0) { $0 + (try normalize(db, $1)) }
    }
}

private let rawOnly: @Sendable (Database, [RawItem], CalendarDate, CalendarDate) throws -> Int = { _, _, _, _ in 0 }

enum Handlers {
    static func range(_ dataset: Dataset) -> RangeHandler? {
        switch dataset {
        case .dailySummaries:
            return RangeHandler(
                fetch: { try await $0.fetch(.dailySummaries(from: $1, to: $2)) },
                split: { splitByDate($0, items: { $0["data"]?.arrayValue }, date: { $0.string("calendarDate") }) },
                isMeaningful: { $0["includesWellnessData"]?.boolValue == true || positive($0.number("movement", "steps", "value")) || $0.number("heartRate", "restingValue") != nil },
                normalize: perItem(Normalize.dailySummary)
            )
        case .sleep:
            return RangeHandler(
                fetch: { try await $0.fetch(.sleepSummaries(from: $1, to: $2)) },
                split: { splitByDate($0, items: { $0.arrayValue }, date: { $0.string("calendarDate") }) },
                isMeaningful: { positive($0.number("sleepTimeSeconds")) },
                normalize: perItem(Normalize.sleep)
            )
        case .hrv:
            return RangeHandler(
                fetch: { try await $0.fetch(.hrvDaily(from: $1, to: $2)) },
                split: { json in
                    guard let json else { return [] }
                    return splitByDate(json, items: { $0["hrvSummaries"]?.arrayValue }, date: { $0.string("calendarDate") })
                },
                isMeaningful: { $0.number("lastNightAvg") != nil || $0.number("weeklyAvg") != nil },
                normalize: perItem(Normalize.hrv)
            )
        case .weight:
            return RangeHandler(
                fetch: { try await $0.fetch(.weightRange(from: $1, to: $2, includeAll: true)) },
                split: { splitByDate($0, items: { $0["dailyWeightSummaries"]?.arrayValue }, date: { $0.string("summaryDate") }) },
                isMeaningful: { !($0["allWeightMetrics"]?.arrayValue ?? []).isEmpty || $0["latestWeight"]?.isEmptyPayload == false },
                normalize: { db, items, from, to in try Normalize.weight(db, items, from: from, to: to) }
            )
        case .vo2max:
            return RangeHandler(
                fetch: { try await $0.fetch(.maxMet(from: $1, to: $2)) },
                split: {
                    splitByDate($0, items: { $0.arrayValue }, date: {
                        $0.string("generic", "calendarDate") ?? $0.string("cycling", "calendarDate") ?? $0.string("rowing", "calendarDate")
                    })
                },
                isMeaningful: { $0.number("generic", "vo2MaxValue") != nil || $0.number("cycling", "vo2MaxValue") != nil || $0.number("rowing", "vo2MaxValue") != nil },
                normalize: perItem(Normalize.vo2max)
            )
        case .weightGoals:
            return RangeHandler(
                fetch: { try await $0.fetch(.weightGoals(from: $1, to: $2)) },
                split: { _ in nil },
                isMeaningful: { !($0["userGoals"]?.arrayValue ?? []).isEmpty },
                normalize: { db, items, _, _ in try items.reduce(0) { $0 + (try Normalize.weightGoals(db, $1.json)) } }
            )
        case .steps:
            return RangeHandler(
                fetch: { try await $0.fetch(.steps(from: $1, to: $2)) },
                split: { splitByDate($0, items: { $0.arrayValue }, date: { $0.string("calendarDate") }) },
                isMeaningful: { positive($0.number("totalSteps")) },
                normalize: rawOnly
            )
        case .stress:
            return RangeHandler(
                fetch: { try await $0.fetch(.stress(from: $1, to: $2)) },
                split: { splitByDate($0, items: { $0.arrayValue }, date: { $0.string("calendarDate") }) },
                isMeaningful: { ($0["values"]?.objectValue ?? [:]).values.contains { positive($0.doubleValue) } },
                normalize: rawOnly
            )
        case .hydration:
            return RangeHandler(
                fetch: { try await $0.fetch(.hydration(from: $1, to: $2)) },
                split: { splitByDate($0, items: { $0.arrayValue }, date: { $0.string("calendarDate") }) },
                isMeaningful: { positive($0.number("valueInML")) },
                normalize: rawOnly
            )
        case .bodyBattery:
            return RangeHandler(
                fetch: { try await $0.fetch(.bodyBatteryReports(from: $1, to: $2)) },
                split: { splitByDate($0, items: { $0.arrayValue }, date: { $0.string("date") }) },
                isMeaningful: { json in
                    positive(json.number("charged")) || positive(json.number("drained"))
                        || (json["bodyBatteryValuesArray"]?.arrayValue ?? []).contains { ($0.arrayValue ?? []).dropFirst().contains { !$0.isNull } }
                },
                normalize: rawOnly
            )
        case .wellnessActivities:
            return RangeHandler(
                fetch: { try await $0.fetch(.wellnessActivitySummaries(from: $1, to: $2)) },
                split: { _ in nil },
                isMeaningful: { !$0.isEmptyPayload },
                normalize: rawOnly
            )
        default:
            return nil
        }
    }

    static func perDay(_ dataset: Dataset) -> PerDayHandler? {
        switch dataset {
        case .heartRate:
            return PerDayHandler(
                fetch: { try await $0.fetch(.dailyHeartRate(on: $1)) },
                isMeaningful: { $0.number("restingHeartRate") != nil || !($0["heartRateValues"]?.arrayValue ?? []).isEmpty },
                normalize: Normalize.heartRate
            )
        case .spo2:
            return PerDayHandler(
                fetch: { try await $0.fetch(.spo2Acclimation(on: $1)) },
                isMeaningful: { $0.number("averageSpO2") != nil || !($0["spO2SingleValues"]?.arrayValue ?? []).isEmpty },
                normalize: { _, _, _ in 0 }
            )
        case .hrvReadings:
            return PerDayHandler(
                fetch: { try await $0.fetch(.hrv(on: $1)) },
                isMeaningful: { !($0["hrvReadings"]?.arrayValue ?? []).isEmpty || $0["hrvSummary"]?.isEmptyPayload == false },
                normalize: { _, _, _ in 0 }
            )
        case .nutrition:
            return PerDayHandler(
                fetch: { try await $0.fetch(.foodLogs(on: $1, includeGoals: true, includeNutrition: true, includeMedia: false)) },
                isMeaningful: { $0.number("dailyNutritionContent", "calories") != nil || !($0["mealDetails"]?.arrayValue ?? []).isEmpty },
                normalize: Normalize.nutrition
            )
        case .womensHealth:
            return PerDayHandler(
                fetch: { try await $0.fetch(.menstrualCycleSummary(on: $1)) },
                isMeaningful: { !$0.isEmptyPayload },
                normalize: { _, _, _ in 0 }
            )
        case .stepsIntraday:
            return PerDayHandler(
                fetch: { try await $0.fetch(ConnectWebEndpoints.dailySummaryChart(on: $1)) },
                isMeaningful: Normalize.hasSteps,
                normalize: Normalize.stepsIntraday,
                keepsEarlierData: true
            )
        case .sleepStages:
            return PerDayHandler(
                fetch: { try await $0.fetch(ConnectWebEndpoints.dailySleepData(on: $1)) },
                isMeaningful: Normalize.hasSleepLevels,
                normalize: Normalize.sleepStages,
                keepsEarlierData: true,
                wanted: { db, day in
                    try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM sleep WHERE date = ?)", arguments: [day.description]) ?? false
                }
            )
        default:
            return nil
        }
    }

    static func reference(_ dataset: Dataset) -> ReferenceHandler? {
        switch dataset {
        case .profile:
            return ReferenceHandler(
                fetch: { source, _ in try await source.fetch(.profileSettings) },
                key: { _ in "current" },
                normalize: Normalize.profile
            )
        case .activityTypes:
            return ReferenceHandler(
                fetch: { source, _ in try await source.fetch(.activityTypes) },
                key: { _ in "current" },
                normalize: { _, _, _ in 0 }
            )
        case .heartRateZones:
            return ReferenceHandler(
                fetch: { source, _ in try await source.fetch(.heartRateZones()) },
                key: { _ in "current" },
                normalize: { _, _, _ in 0 }
            )
        case .fitnessAge:
            return ReferenceHandler(
                fetch: { source, today in try await source.fetch(.fitnessAge(on: today)) },
                key: { $0.description },
                normalize: Normalize.fitnessAge
            )
        default:
            return nil
        }
    }
}
