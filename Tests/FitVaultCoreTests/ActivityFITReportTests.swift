import Foundation
import GarminFIT
import GarminPersonalAPI
import Testing
@testable import FitVaultCore

enum FITFixture {
    typealias Field = FITWriter.Field

    static let t0: Int64 = 1_165_042_800

    static let manufacturer = FITProfile.EnumTable("manufacturer", [1: "garmin"])
    static let sport = FITProfile.EnumTable("sport", [1: "running", 5: "swimming", 10: "training"])
    static let event = FITProfile.EnumTable("event", [0: "timer"])
    static let eventType = FITProfile.EnumTable("event_type", [0: "start", 4: "stop_all"])
    static let setType = FITProfile.EnumTable("set_type", [0: "rest", 1: "active"])
    static let category = FITProfile.EnumTable("exercise_category", [0: "bench_press", 28: "squat"])
    static let benchPress = FITProfile.EnumTable("bench_press_exercise_name", [1: "barbell_bench_press"])
    static let squat = FITProfile.EnumTable("squat_exercise_name", [0: "air_squat"])

    static let profile = FITProfile(version: "test", messages: [
        FITProfile.Message(0, "file_id", [
            FITProfile.Field(0, "type", .base(.enumeration)),
            FITProfile.Field(1, "manufacturer", .enumeration(manufacturer)),
            FITProfile.Field(3, "serial_number", .base(.uint32z)),
            FITProfile.Field(4, "time_created", .dateTime),
        ]),
        FITProfile.Message(21, "event", [
            FITProfile.Field(253, "timestamp", .dateTime, units: "s"),
            FITProfile.Field(0, "event", .enumeration(event)),
            FITProfile.Field(1, "event_type", .enumeration(eventType)),
        ]),
        FITProfile.Message(23, "device_info", [
            FITProfile.Field(253, "timestamp", .dateTime, units: "s"),
            FITProfile.Field(0, "device_index", .base(.uint8)),
            FITProfile.Field(5, "software_version", .base(.uint16), scale: 100),
        ]),
        FITProfile.Message(20, "record", [
            FITProfile.Field(253, "timestamp", .dateTime, units: "s"),
            FITProfile.Field(0, "position_lat", .base(.sint32), units: "semicircles"),
            FITProfile.Field(1, "position_long", .base(.sint32), units: "semicircles"),
            FITProfile.Field(3, "heart_rate", .base(.uint8), units: "bpm"),
            FITProfile.Field(5, "distance", .base(.uint32), scale: 100, units: "m"),
            FITProfile.Field(73, "enhanced_speed", .base(.uint32), scale: 1000, units: "m/s"),
        ]),
        FITProfile.Message(19, "lap", [
            FITProfile.Field(253, "timestamp", .dateTime, units: "s"),
            FITProfile.Field(2, "start_time", .dateTime),
            FITProfile.Field(9, "total_distance", .base(.uint32), scale: 100, units: "m"),
            FITProfile.Field(13, "avg_speed", .base(.uint16), scale: 1000, units: "m/s"),
            FITProfile.Field(110, "enhanced_avg_speed", .base(.uint32), scale: 1000, units: "m/s"),
            FITProfile.Field(15, "avg_heart_rate", .base(.uint8), units: "bpm"),
        ]),
        FITProfile.Message(18, "session", [
            FITProfile.Field(253, "timestamp", .dateTime, units: "s"),
            FITProfile.Field(2, "start_time", .dateTime),
            FITProfile.Field(5, "sport", .enumeration(sport)),
            FITProfile.Field(7, "total_timer_time", .base(.uint32), scale: 1000, units: "s"),
            FITProfile.Field(9, "total_distance", .base(.uint32), scale: 100, units: "m"),
            FITProfile.Field(14, "avg_speed", .base(.uint16), scale: 1000, units: "m/s"),
            FITProfile.Field(124, "enhanced_avg_speed", .base(.uint32), scale: 1000, units: "m/s"),
            FITProfile.Field(16, "avg_heart_rate", .base(.uint8), units: "bpm"),
        ]),
        FITProfile.Message(34, "activity", [
            FITProfile.Field(253, "timestamp", .dateTime, units: "s"),
            FITProfile.Field(5, "local_timestamp", .localDateTime),
        ]),
        FITProfile.Message(225, "set", [
            FITProfile.Field(254, "timestamp", .dateTime),
            FITProfile.Field(0, "duration", .base(.uint32), scale: 1000, units: "s"),
            FITProfile.Field(3, "repetitions", .base(.uint16)),
            FITProfile.Field(4, "weight", .base(.uint16), scale: 16, units: "kg"),
            FITProfile.Field(5, "set_type", .enumeration(setType)),
            FITProfile.Field(6, "start_time", .dateTime),
            FITProfile.Field(7, "category", .enumeration(category), array: true),
            FITProfile.Field(8, "category_subtype", .base(.uint16), array: true),
        ]),
        FITProfile.Message(264, "exercise_title", [
            FITProfile.Field(0, "exercise_category", .enumeration(category)),
            FITProfile.Field(1, "exercise_name", .base(.uint16)),
            FITProfile.Field(2, "wkt_step_name", .base(.string)),
        ]),
    ], enums: [manufacturer, sport, event, eventType, setType, category, benchPress, squat])

    static func semicircles(_ degrees: Double) -> Int64 {
        Int64((degrees * 2_147_483_648 / 180).rounded())
    }

    static func loaded(_ writer: FITWriter, startLocal: String? = nil) throws -> LoadedActivityFIT {
        LoadedActivityFIT(
            activity: ActivityInfo(id: 42, name: "Test", typeKey: "running", date: "2026-12-01", startLocal: startLocal),
            file: try FITFile(data: writer.data(), profile: profile),
            fileName: "42.zip"
        )
    }

    static func run(localTime: Bool = true) throws -> LoadedActivityFIT {
        var writer = FITWriter()
        writer.define(local: 0, global: 0, fields: [Field(0, .enumeration), Field(1, .uint16), Field(3, .uint32z), Field(4, .uint32)])
        writer.write(local: 0, [.int(4), .int(1), .int(123_456), .int(t0)])
        writer.define(local: 1, global: 21, fields: [Field(253, .uint32), Field(0, .enumeration), Field(1, .enumeration)])
        writer.write(local: 1, [.int(t0), .int(0), .int(0)])
        writer.define(local: 2, global: 23, fields: [Field(253, .uint32), Field(0, .uint8), Field(5, .uint16)])
        writer.write(local: 2, [.int(t0), .int(0), .int(1250)])
        writer.write(local: 2, [.int(t0), .int(1), .int(310)])
        writer.define(local: 3, global: 20, fields: [Field(253, .uint32), Field(0, .sint32), Field(1, .sint32), Field(3, .uint8), Field(5, .uint32), Field(73, .uint32)])
        for second in Int64(0)..<600 {
            writer.write(local: 3, [
                .int(t0 + second),
                .int(semicircles(12.5 + Double(second) * 0.00001)),
                .int(semicircles(65.25)),
                .int(100 + second % 60),
                .int(second * 300),
                .int(3000),
            ])
        }
        writer.define(local: 4, global: 19, fields: [Field(253, .uint32), Field(2, .uint32), Field(9, .uint32), Field(13, .uint16), Field(110, .uint32), Field(15, .uint8)])
        writer.write(local: 4, [.int(t0 + 300), .int(t0), .int(90_000), .int(3000), .int(3000), .int(135)])
        writer.write(local: 4, [.int(t0 + 600), .int(t0 + 300), .int(89_700), .int(3000), .int(3000), .int(165)])
        writer.define(local: 5, global: 18, fields: [Field(253, .uint32), Field(2, .uint32), Field(5, .enumeration), Field(7, .uint32), Field(9, .uint32), Field(14, .uint16), Field(124, .uint32), Field(16, .uint8)])
        writer.write(local: 5, [.int(t0 + 600), .int(t0), .int(1), .int(600_000), .int(179_700), .int(3000), .int(3000), .int(150)])
        writer.write(local: 2, [.int(t0 + 600), .int(0), .int(1260)])
        writer.define(local: 6, global: 65300, fields: [Field(0, .uint8)])
        writer.write(local: 6, [.int(7)])
        if localTime {
            writer.define(local: 7, global: 34, fields: [Field(253, .uint32), Field(5, .uint32)])
            writer.write(local: 7, [.int(t0 + 600), .int(t0 + 600 + 3600)])
        }
        return try loaded(writer, startLocal: localTime ? nil : "2026-12-01 09:00:00")
    }

    static func strength(title: Bool = false) throws -> LoadedActivityFIT {
        var writer = FITWriter()
        writer.define(local: 0, global: 20, fields: [Field(253, .uint32), Field(3, .uint8)])
        for second in Int64(0)...300 {
            let rate: Int64 = second < 40 ? 100 : (130...180).contains(second) ? (second == 170 ? 150 : 140) : 90
            writer.write(local: 0, [.int(t0 + second), .int(rate)])
        }
        writer.define(local: 1, global: 225, fields: [Field(254, .uint32), Field(0, .uint32), Field(3, .uint16), Field(4, .uint16), Field(5, .uint8), Field(6, .uint32), Field(7, .uint16, count: 2), Field(8, .uint16, count: 2)])
        writer.write(local: 1, [.int(t0 + 40), .int(40_000), .int(10), .int(960), .int(1), .int(t0), .ints([0, nil]), .ints([1, nil])])
        writer.write(local: 1, [.int(t0 + 130), .int(90_000), .invalid, .invalid, .int(0), .int(t0 + 40), .ints([nil, nil]), .ints([nil, nil])])
        writer.write(local: 1, [.int(t0 + 180), .int(50_000), .int(8), .int(1600), .int(1), .int(t0 + 130), .ints([28, nil]), .ints([999, nil])])
        writer.write(local: 1, [.int(t0 + 300), .int(120_000), .invalid, .invalid, .int(0), .int(t0 + 180), .ints([nil, nil]), .ints([nil, nil])])
        if title {
            writer.define(local: 2, global: 264, fields: [Field(0, .uint16), Field(1, .uint16), Field(2, .string, count: 6)])
            writer.write(local: 2, [.int(0), .int(1), .string("Bench")])
        }
        writer.define(local: 3, global: 18, fields: [Field(253, .uint32), Field(2, .uint32), Field(5, .enumeration)])
        writer.write(local: 3, [.int(t0 + 300), .int(t0), .int(10)])
        writer.define(local: 4, global: 34, fields: [Field(253, .uint32), Field(5, .uint32)])
        writer.write(local: 4, [.int(t0 + 300), .int(t0 + 300 + 3600)])
        return try loaded(writer)
    }
}

extension JSONValue {
    func column(_ name: String) -> [JSONValue]? {
        guard let columns = self["columns"]?.arrayValue, let index = columns.firstIndex(of: .string(name)), let rows = self["rows"]?.arrayValue else {
            return nil
        }
        return rows.map { $0[index] ?? .null }
    }

    var columnNames: [String] {
        self["columns"]?.arrayValue?.compactMap(\.stringValue) ?? []
    }

    var noteText: String {
        self["notes"]?.arrayValue?.compactMap(\.stringValue).joined(separator: "\n") ?? ""
    }
}

@Suite("Activity FIT report")
struct ActivityFITReportTests {
    static func report(_ loaded: LoadedActivityFIT, _ options: ActivityFITOptions = ActivityFITOptions()) -> JSONValue {
        ActivityFITReport.build(loaded, options: options, profile: FITFixture.profile)
    }

    @Test("Summary sections use local times, unit suffixes and pace")
    func summary() throws {
        let report = Self.report(try FITFixture.run())
        #expect(report["activity"]?["start_local"] == .string("2026-12-01T08:00:00"))
        #expect(report["activity"]?["utc_offset_s"] == .number(3600))
        let file = try #require(report["file"])
        #expect(file["manufacturer"] == .string("garmin"))
        #expect(file["time_created"] == .string("2026-12-01T08:00:00"))
        #expect(file["serial_number"] == nil)
        #expect(file["checksum_valid"] == .bool(true))
        let sessions = try #require(report["sessions"])
        #expect(sessions.columnNames == ["timestamp", "start_time", "sport", "total_timer_time_s", "total_distance_m", "avg_speed_mps", "avg_heart_rate", "pace_s_per_km"])
        #expect(sessions.column("timestamp") == [.string("2026-12-01T08:10:00")])
        #expect(sessions.column("avg_speed_mps") == [.number(3)])
        #expect(sessions.column("pace_s_per_km") == [.number(333)])
        #expect(report["laps"]?.column("avg_heart_rate") == [.number(135), .number(165)])
        #expect(report["laps"]?.column("total_distance_m") == [.number(900), .number(897)])
        #expect(report["events"]?.column("event_type") == [.string("start")])
        #expect(report["devices"]?.column("software_version") == [.number(12.6), .number(3.1)])
        #expect(report["undocumented_messages"] == .object(["65300": .number(1)]))
    }

    @Test("Local time falls back to the stored start time")
    func offsetFromDatabase() throws {
        let report = Self.report(try FITFixture.run(localTime: false))
        #expect(report["activity"]?["utc_offset_s"] == .number(7200))
        #expect(report["activity"]?["start_local"] == .string("2026-12-01T09:00:00"))
    }

    @Test("The time series is averaged into buckets with full-resolution stats")
    func records() throws {
        let report = Self.report(try FITFixture.run(), ActivityFITOptions(maxPoints: 60))
        let records = try #require(report["records"])
        #expect(records["source_points"] == .number(600))
        #expect(records["points"] == .number(60))
        #expect(records["bucket_s"] == .number(10))
        #expect(records.columnNames == ["t_s", "heart_rate", "speed_mps", "distance_m"])
        #expect(records.column("t_s")?.first == .number(0))
        #expect(records.column("heart_rate")?.first == .number(104.5))
        #expect(records.column("distance_m")?.first == .number(27))
        #expect(records.column("distance_m")?.last == .number(1797))
        #expect(report["record_stats"]?["heart_rate"] == .object(["min": .number(100), "mean": .number(129.5), "max": .number(159)]))
        #expect(report.noteText.contains("averaged into 60 points"))
    }

    @Test("A window and a field list narrow the time series")
    func window() throws {
        let report = Self.report(try FITFixture.run(), ActivityFITOptions(from: 100, to: 199, fields: ["heart_rate"]))
        let records = try #require(report["records"])
        #expect(records["source_points"] == .number(100))
        #expect(records["points"] == .number(100))
        #expect(records["from_s"] == .number(100))
        #expect(records["to_s"] == .number(199))
        #expect(records["bucket_s"] == nil)
        #expect(records.columnNames == ["t_s", "heart_rate"])
        #expect(report["record_stats"]?.objectValue?.keys.sorted() == ["heart_rate"])
    }

    @Test("Only the requested sections are returned")
    func sections() throws {
        let report = Self.report(try FITFixture.run(), ActivityFITOptions(sections: [.laps]))
        #expect(report["laps"] != nil)
        #expect(report["activity"] != nil)
        #expect(report["sessions"] == nil)
        #expect(report["records"] == nil)
        #expect(report["events"] == nil)
        let statsOnly = Self.report(try FITFixture.run(), ActivityFITOptions(sections: [.records], maxPoints: 0))
        #expect(statsOnly["records"] == nil)
        #expect(statsOnly["record_stats"]?["heart_rate"] != nil)
    }

    @Test("GPS positions are left out unless sharing is on")
    func location() throws {
        let hidden = Self.report(try FITFixture.run())
        let hiddenText = String(decoding: try hidden.data(), as: UTF8.self)
        #expect(!hiddenText.contains("position_"))
        #expect(!hiddenText.contains("12.5"))
        #expect(hidden.noteText.contains("sharing GPS locations with AI apps is off"))
        let shared = Self.report(try FITFixture.run(), ActivityFITOptions(sections: [.records], maxPoints: 600, includeLocation: true))
        let records = try #require(shared["records"])
        #expect(records.columnNames.contains("position_lat_deg"))
        #expect(records.column("position_lat_deg")?.first == .number(12.5))
        #expect(records.column("position_long_deg")?.first == .number(65.25))
        #expect(!shared.noteText.contains("GPS"))
        let messages = ActivityFITReport.messages(try FITFixture.run(), includeLocation: false, profile: FITFixture.profile)
        #expect(!String(decoding: try messages.data(), as: UTF8.self).contains("position_lat"))
        let withLocation = ActivityFITReport.messages(try FITFixture.run(), includeLocation: true, profile: FITFixture.profile)
        #expect(String(decoding: try withLocation.data(), as: UTF8.self).contains("position_lat"))
    }

    @Test("A large answer is cut to fewer points")
    func budget() throws {
        let options = ActivityFITOptions(maxPoints: 600, byteBudget: 6_000)
        let report = Self.report(try FITFixture.run(), options)
        let points = try #require(report["records"]?["points"]?.intValue)
        #expect(points < 600)
        #expect(points >= 20)
        #expect(try report.data().count <= 6_000 || points == 20)
        #expect(report.noteText.contains("cut to \(points) points"))
    }

    @Test("Strength sets get exercise names, rest and heart rate")
    func strength() throws {
        let report = Self.report(try FITFixture.strength())
        let sets = try #require(report["sets"])
        #expect(sets.columnNames == ["set", "start", "exercise", "category", "reps", "weight_kg", "duration_s", "rest_after_s", "avg_hr", "max_hr"])
        #expect(sets.column("exercise") == [.string("barbell_bench_press"), .string("squat")])
        #expect(sets.column("start") == [.string("2026-12-01T08:00:00"), .string("2026-12-01T08:02:10")])
        #expect(sets.column("reps") == [.number(10), .number(8)])
        #expect(sets.column("weight_kg") == [.number(60), .number(100)])
        #expect(sets.column("rest_after_s") == [.number(90), .number(120)])
        #expect(sets.column("avg_hr") == [.number(100), .number(140)])
        #expect(sets.column("max_hr") == [.number(100), .number(150)])
        #expect(sets["totals"] == .object(["sets": .number(2), "reps": .number(18), "volume_kg": .number(1400), "rest_s": .number(210)]))
        #expect(report["sessions"]?.column("pace_s_per_km") == nil)
        #expect(report.noteText.contains("Sets are what the watch recorded"))
    }

    @Test("A workout step title names the exercise")
    func exerciseTitle() throws {
        let report = Self.report(try FITFixture.strength(title: true))
        #expect(report["sets"]?.column("exercise") == [.string("Bench"), .string("squat")])
    }
}
