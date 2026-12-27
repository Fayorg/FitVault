import Foundation
import GarminPersonalAPI
import GRDB

public struct DayCurve: Sendable, Equatable {
    public struct Step: Sendable, Equatable {
        public let time: String
        public let average: Double
        public let lowest: Double
        public let highest: Double
    }

    public struct Reading: Sendable, Equatable {
        public let time: String
        public let value: Double
    }

    public static func heartRate(_ db: Database, on date: CalendarDate, everyMinutes minutes: Int) throws -> [Step] {
        try steps(db, dataset: .heartRate, key: "heartRateValues", on: date, everyMinutes: minutes)
    }

    public static func bodyBattery(_ db: Database, on date: CalendarDate, everyMinutes minutes: Int) throws -> [Step] {
        try steps(db, dataset: .bodyBattery, key: "bodyBatteryValuesArray", on: date, everyMinutes: minutes)
    }

    public static func bloodOxygen(_ db: Database, on date: CalendarDate) throws -> [Step] {
        try steps(db, dataset: .spo2, key: "spO2HourlyAverages", on: date, everyMinutes: 60)
    }

    public static func hrv(_ db: Database, on date: CalendarDate) throws -> [Reading] {
        (try body(db, .hrvReadings, date)?["hrvReadings"]?.arrayValue ?? []).compactMap { reading in
            guard let time = Timestamp.garminLocal(reading.string("readingTimeLocal")), let value = reading.number("hrvValue") else {
                return nil
            }
            return Reading(time: String(time.prefix(16)), value: value)
        }
    }

    static func body(_ db: Database, _ dataset: Dataset, _ date: CalendarDate) throws -> JSONValue? {
        try Data.fetchOne(db, sql: "SELECT body FROM raw_payload WHERE dataset = ? AND date = ?", arguments: [dataset.rawValue, date.description])
            .flatMap { try? JSONDecoder().decode(JSONValue.self, from: $0) }
    }

    static func steps(_ db: Database, dataset: Dataset, key: String, on date: CalendarDate, everyMinutes minutes: Int) throws -> [Step] {
        guard let json = try body(db, dataset, date) else {
            return []
        }
        let points = (json[key]?.arrayValue ?? []).compactMap { pair -> (at: Date, value: Double)? in
            let items = pair.arrayValue ?? []
            guard let milliseconds = items.first?.doubleValue, let value = items.dropFirst().lazy.compactMap(\.doubleValue).first, value >= 0 else {
                return nil
            }
            return (Date(epochMilliseconds: milliseconds), value)
        }.sorted { $0.at < $1.at }
        guard let first = points.first?.at, let last = points.last?.at else {
            return []
        }
        let offset = try localOffset(db, json: json, date: date, first: first, last: last)
        let length = max(minutes, 1) * 60
        var result: [Step] = []
        var slot: Int?
        var values: [Double] = []
        func close() {
            guard let slot, let lowest = values.min(), let highest = values.max() else {
                return
            }
            let seconds = ((slot * length) % 86400 + 86400) % 86400
            let average = (values.reduce(0, +) / Double(values.count)).rounded()
            result.append(Step(time: String(format: "%02d:%02d", seconds / 3600, seconds % 3600 / 60), average: average, lowest: lowest, highest: highest))
        }
        for point in points {
            let local = Int(point.at.timeIntervalSince1970) + offset(point.at)
            let next = Int((Double(local) / Double(length)).rounded(.down))
            if next != slot {
                close()
                slot = next
                values = []
            }
            values.append(point.value)
        }
        close()
        return result
    }

    static func localOffset(_ db: Database, json: JSONValue, date: CalendarDate, first: Date, last: Date) throws -> (Date) -> Int {
        let zone = try String.fetchOne(db, sql: "SELECT value FROM profile WHERE key = 'time_zone'").flatMap(TimeZone.init(identifier:))
        let text = json.string("startTimestampGMT") ?? json.string("startTimestampGMT", "date")
        guard let start = Timestamp.garminLocal(text).flatMap({ Timestamp.parse($0 + "Z") }) else {
            let zone = zone ?? .current
            return { zone.secondsFromGMT(for: $0) }
        }
        return Normalize.localOffset(for: date, first: start, last: max(last, start), zone: zone)
    }
}
