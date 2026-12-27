import Foundation
import GarminPersonalAPI
import GRDB
import Testing
@testable import FitVaultCore

@Suite("Values during the day")
struct DayCurveTests {
    func database(_ dataset: String, on date: String, body: String, zone: String? = "Europe/Paris") throws -> AppDatabase {
        let database = try AppDatabase.inMemory()
        try database.writer.write { db in
            try db.execute(sql: """
                INSERT INTO raw_payload (dataset, key, date, fetched_at, changed_at, http_status, sha256, body) VALUES (?, ?, ?, '', '', 200, 'x', ?)
                """, arguments: [dataset, date, date, Data(body.utf8)])
            if let zone {
                try db.execute(sql: "INSERT INTO profile (key, value, source, updated_at) VALUES ('time_zone', ?, 'test', '')", arguments: [zone])
            }
        }
        return database
    }

    func heartRate(_ start: String, _ points: [(String, Int)], on date: String, zone: String? = "Europe/Paris", minutes: Int = 15) throws -> [DayCurve.Step] {
        let values = points.map { "[\(Int(Timestamp.parse($0.0)!.timeIntervalSince1970) * 1000),\($0.1)]" }.joined(separator: ",")
        let body = #"{"startTimestampGMT":"\#(start)","heartRateValues":[\#(values)]}"#
        return try database("heartRate", on: date, body: body, zone: zone).writer.read {
            try DayCurve.heartRate($0, on: CalendarDate(date)!, everyMinutes: minutes)
        }
    }

    @Test("Times are local, with and without a time zone in the profile", arguments: ["Europe/Paris", nil])
    func localTimes(zone: String?) throws {
        let steps = try heartRate("2026-12-15T23:00:00.0", [
            ("2026-12-15T23:00:00Z", 50), ("2026-12-15T23:14:00Z", 53), ("2026-12-15T23:15:00Z", 60), ("2026-12-16T11:00:00Z", 90),
        ], on: "2026-12-16", zone: zone)
        #expect(steps == [
            DayCurve.Step(time: "00:00", average: 52, lowest: 50, highest: 53),
            DayCurve.Step(time: "00:15", average: 60, lowest: 60, highest: 60),
            DayCurve.Step(time: "12:00", average: 90, lowest: 90, highest: 90),
        ])
    }

    @Test("The hour that is skipped in spring and repeated in autumn")
    func clockChanges() throws {
        let spring = try heartRate("2026-03-28T23:00:00.0", [
            ("2026-03-29T00:30:00Z", 50), ("2026-03-29T01:30:00Z", 51), ("2026-03-29T10:00:00Z", 80), ("2026-03-29T21:45:00Z", 60),
        ], on: "2026-03-29")
        #expect(spring.map(\.time) == ["01:30", "03:30", "12:00", "23:45"])
        let autumn = try heartRate("2026-10-24T22:00:00.0", [
            ("2026-10-25T00:30:00Z", 50), ("2026-10-25T01:00:00Z", 51), ("2026-10-25T01:30:00Z", 52), ("2026-10-25T22:45:00Z", 60),
        ], on: "2026-10-25")
        #expect(autumn.map(\.time) == ["02:30", "02:00", "02:30", "23:45"])
    }

    @Test("Gaps, other days and unreadable answers give nothing")
    func gaps() throws {
        let day = CalendarDate("2026-12-16")!
        let empty = try database("heartRate", on: "2026-12-16", body: #"{"heartRateValues":[[1797375600000,null]]}"#)
        #expect(try empty.writer.read { try DayCurve.heartRate($0, on: day, everyMinutes: 15) }.isEmpty)
        #expect(try empty.writer.read { try DayCurve.heartRate($0, on: day.adding(days: 1), everyMinutes: 15) }.isEmpty)
        let broken = try database("hrvReadings", on: "2026-12-16", body: "nope")
        #expect(try broken.writer.read { try DayCurve.hrv($0, on: day) }.isEmpty)
    }

    @Test("HRV readings keep their local time")
    func hrv() throws {
        let body = #"{"hrvReadings":[{"hrvValue":61,"readingTimeLocal":"2026-12-16T01:05:32.0"},{"readingTimeLocal":"2026-12-16T01:10:32.0"}]}"#
        let readings = try database("hrvReadings", on: "2026-12-16", body: body).writer.read { try DayCurve.hrv($0, on: CalendarDate("2026-12-16")!) }
        #expect(readings == [DayCurve.Reading(time: "2026-12-16T01:05", value: 61)])
    }
}
