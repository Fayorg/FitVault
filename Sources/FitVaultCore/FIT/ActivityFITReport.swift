import Foundation
import GarminFIT
import GarminPersonalAPI

public struct ActivityFITOptions: Sendable {
    public enum Section: String, Codable, CaseIterable, Sendable {
        case summary, laps, sets, splits, lengths, zones, events, devices, workout, dive, records
    }

    public static let defaultPoints = 150
    public static let maxPoints = 2000

    public var sections: Set<Section>
    public var maxPoints: Int
    public var from: Double?
    public var to: Double?
    public var fields: [String]
    public var includeLocation: Bool
    public var byteBudget: Int

    public init(
        sections: Set<Section> = Set(Section.allCases),
        maxPoints: Int = ActivityFITOptions.defaultPoints,
        from: Double? = nil,
        to: Double? = nil,
        fields: [String] = [],
        includeLocation: Bool = false,
        byteBudget: Int = 60_000
    ) {
        self.sections = sections
        self.maxPoints = min(max(maxPoints, 0), Self.maxPoints)
        self.from = from
        self.to = to
        self.fields = fields
        self.includeLocation = includeLocation
        self.byteBudget = byteBudget
    }
}

public enum ActivityFITReport {
    public static func build(_ loaded: LoadedActivityFIT, options: ActivityFITOptions, profile: FITProfile = .garmin) -> JSONValue {
        var options = options
        var builder = ReportBuilder(loaded: loaded, options: options, profile: profile)
        var report = builder.build()
        var reduced = false
        while options.sections.contains(.records), options.maxPoints > 20, let size = try? report.data().count, size > options.byteBudget {
            options.maxPoints = max(20, options.maxPoints * 3 / 5)
            builder = ReportBuilder(loaded: loaded, options: options, profile: profile)
            report = builder.build()
            reduced = true
        }
        if reduced, case .object(var object) = report {
            var notes = object["notes"]?.arrayValue ?? []
            notes.append(.string("The time series was cut to \(options.maxPoints) points to keep the answer small. Narrow it with from_s/to_s or fields for more detail."))
            object["notes"] = .array(notes)
            report = .object(object)
        }
        return report
    }

    public static func messages(_ loaded: LoadedActivityFIT, includeLocation: Bool, profile: FITProfile = .garmin) -> JSONValue {
        let builder = ReportBuilder(loaded: loaded, options: ActivityFITOptions(includeLocation: includeLocation), profile: profile)
        return .array(loaded.file.messages.map { message in
            var fields: [String: JSONValue] = [:]
            for field in message.fields where includeLocation || !ReportBuilder.isLocation(field) {
                fields[field.name] = builder.json(field.value, units: field.units) ?? .null
            }
            return .object([
                "message": .string(message.name ?? "undocumented_\(message.number)"),
                "number": .number(Double(message.number)),
                "fields": .object(fields),
            ])
        })
    }
}

struct ReportBuilder {
    enum Pace {
        case perKilometer
        case perHundredMeters
    }

    static let suffixes: [String: String] = [
        "s": "_s", "m": "_m", "m/s": "_mps", "kg": "_kg", "kcal": "_kcal", "watts": "_w", "%": "_pct",
        "C": "_c", "degrees": "_deg", "ms": "_ms", "mm": "_mm", "cm": "_cm", "J": "_j", "kJ": "_kj",
    ]
    static let hidden: Set<String> = ["serial_number", "message_index"]
    static let cumulative: Set<String> = ["distance_m", "accumulated_power_w", "total_cycles", "calories_kcal", "total_hemoglobin_conc"]
    static let preferredSeries = [
        "heart_rate", "speed_mps", "distance_m", "altitude_m", "cadence", "fractional_cadence", "power_w", "temperature_c",
        "depth_m", "respiration_rate", "position_lat_deg", "position_long_deg",
    ]
    static let footSports: Set<String> = ["running", "walking", "hiking", "mountaineering", "snowshoeing"]

    let loaded: LoadedActivityFIT
    let options: ActivityFITOptions
    let profile: FITProfile
    let file: FITFile
    let offset: TimeInterval
    let start: Date?
    let formatter: DateFormatter
    let pace: Pace?
    let hiddenLocation: Bool
    var notes: [String] = []

    init(loaded: LoadedActivityFIT, options: ActivityFITOptions, profile: FITProfile) {
        self.loaded = loaded
        self.options = options
        self.profile = profile
        self.file = loaded.file
        let session = loaded.file.messages("session").first
        let firstRecord = loaded.file.messages("record").first { $0.timestamp != nil }
        let start = session?["start_time"]?.dateValue ?? firstRecord?.timestamp
        self.start = start
        self.offset = Self.localOffset(loaded, start: start)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        self.formatter = formatter
        self.hiddenLocation = !options.includeLocation && loaded.file.messages.contains { message in
            message.fields.contains(where: Self.isLocation)
        }
        switch session?["sport"]?.stringValue {
        case "swimming": pace = .perHundredMeters
        case let sport? where Self.footSports.contains(sport): pace = .perKilometer
        default: pace = nil
        }
    }

    static func localOffset(_ loaded: LoadedActivityFIT, start: Date?) -> TimeInterval {
        let activity = loaded.file.messages("activity").first
        if let utc = activity?.timestamp, let local = activity?["local_timestamp"]?.dateValue {
            return (local.timeIntervalSince(utc) / 900).rounded() * 900
        }
        if let start, let text = loaded.activity.startLocal {
            let parser = DateFormatter()
            parser.locale = Locale(identifier: "en_US_POSIX")
            parser.timeZone = TimeZone(identifier: "UTC")
            parser.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
            if let local = parser.date(from: String(text.prefix(19)).replacingOccurrences(of: " ", with: "T")) {
                return (local.timeIntervalSince(start) / 900).rounded() * 900
            }
        }
        return TimeInterval(TimeZone.current.secondsFromGMT(for: start ?? Date()))
    }

    mutating func build() -> JSONValue {
        var output: [String: JSONValue] = [:]
        let sections = options.sections
        output["activity"] = activitySection()
        if sections.contains(.summary) {
            output["file"] = fileSection()
            output["sessions"] = table(file.messages("session"), derive: paceColumns)
        }
        if sections.contains(.laps) {
            output["laps"] = table(file.messages("lap"), derive: paceColumns)
        }
        if sections.contains(.sets) {
            output["sets"] = setsSection()
        }
        if sections.contains(.splits) {
            output["splits"] = table(file.messages("split"), derive: paceColumns)
            output["split_summaries"] = table(file.messages("split_summary"))
        }
        if sections.contains(.lengths) {
            output["lengths"] = table(file.messages("length"), derive: paceColumns)
        }
        if sections.contains(.zones) {
            output["zones"] = table(file.messages("time_in_zone"))
        }
        if sections.contains(.events) {
            output["events"] = table(file.messages("event"))
        }
        if sections.contains(.devices) {
            output["devices"] = table(latestDevices())
        }
        if sections.contains(.workout) {
            output["workout"] = group([
                ("workout", file.messages("workout").first.flatMap(object)),
                ("steps", table(file.messages("workout_step"))),
                ("exercise_titles", table(file.messages("exercise_title"))),
            ])
        }
        if sections.contains(.dive) {
            output["dive"] = group([
                ("settings", file.messages("dive_settings").first.flatMap(object)),
                ("gases", table(file.messages("dive_gas"))),
                ("summaries", table(file.messages("dive_summary"))),
            ])
        }
        if sections.contains(.records) {
            let (records, stats) = recordsSection()
            output["records"] = records
            output["record_stats"] = stats
        }
        let undocumented = file.undocumentedMessageCounts
        if !undocumented.isEmpty {
            output["undocumented_messages"] = .object(Dictionary(uniqueKeysWithValues: undocumented.map { (String($0.key), JSONValue.number(Double($0.value))) }))
        }
        if hiddenLocation {
            notes.append("GPS positions are left out: sharing GPS locations with AI apps is off in FitVault Settings.")
        }
        if !options.includeLocation, loaded.activity.name != nil {
            notes.append("The activity's name is left out together with GPS positions, because it often contains the place.")
        }
        for issue in file.issues {
            notes.append("File problem: \(issue)")
        }
        let present = output.compactMapValues { $0 == .null ? nil : $0 }
        output = present
        if !notes.isEmpty {
            output["notes"] = .array(notes.map { .string($0) })
        }
        return .object(output)
    }

    func activitySection() -> JSONValue {
        var object: [String: JSONValue] = ["id": .number(Double(loaded.activity.id))]
        if options.includeLocation {
            object["name"] = loaded.activity.name.map { .string($0) }
        }
        object["type"] = loaded.activity.typeKey.map { .string($0) }
        object["date"] = loaded.activity.date.map { .string($0) }
        object["start_local"] = start.map { .string(local($0)) } ?? loaded.activity.startLocal.map { .string($0) }
        object["utc_offset_s"] = .number(offset)
        object["times"] = .string("All times are local. t_s is seconds since the start.")
        return .object(object)
    }

    func fileSection() -> JSONValue {
        var object: [String: JSONValue] = [:]
        if let header = file.header {
            object["protocol_version"] = .string(header.protocolVersionString)
            object["profile_version"] = .string(header.profileVersionString)
        }
        object["checksum_valid"] = .bool(file.checksumValid)
        object["complete"] = .bool(file.isComplete)
        if let fileID = file.messages("file_id").first {
            for (key, value) in fields(fileID) where key != "number" {
                object[key] = value
            }
        }
        if let version = file.messages("file_creator").first?["software_version"]?.doubleValue {
            object["software_version"] = .number(version / 100)
        }
        object["messages"] = .number(Double(file.messages.count))
        return .object(object)
    }

    func group(_ items: [(String, JSONValue?)]) -> JSONValue? {
        let present = items.compactMap { key, value in value.map { (key, $0) } }
        return present.isEmpty ? nil : .object(Dictionary(uniqueKeysWithValues: present))
    }

    func latestDevices() -> [FITMessage] {
        var order: [String] = []
        var latest: [String: FITMessage] = [:]
        for message in file.messages("device_info") {
            let key = message["device_index"].map { "\($0)" } ?? "\(order.count)"
            if latest[key] == nil {
                order.append(key)
            }
            latest[key] = message
        }
        return order.compactMap { latest[$0] }
    }

    func paceColumns(_ message: FITMessage) -> [(String, JSONValue)] {
        guard let pace, let speed = (message["enhanced_avg_speed"] ?? message["avg_speed"])?.doubleValue, speed > 0.05 else {
            return []
        }
        switch pace {
        case .perKilometer: return [("pace_s_per_km", .number((1000 / speed).rounded()))]
        case .perHundredMeters: return [("pace_s_per_100m", .number((100 / speed).rounded()))]
        }
    }

    func local(_ date: Date) -> String {
        formatter.string(from: date.addingTimeInterval(offset))
    }

    func key(_ name: String, units: String?) -> String {
        guard let units, let suffix = Self.suffixes[units], !name.hasSuffix(suffix) else {
            return name
        }
        return name + suffix
    }

    static func isLocation(_ field: FITField) -> Bool {
        field.units == "degrees" && (field.name.contains("lat") || field.name.contains("long"))
    }

    func fields(_ message: FITMessage) -> [(String, JSONValue)] {
        let names = Set(message.fields.map(\.name))
        var output: [(String, JSONValue)] = []
        for field in message.fields {
            if field.name.hasPrefix("field_") || Self.hidden.contains(field.name) {
                continue
            }
            if Self.isLocation(field), !options.includeLocation {
                continue
            }
            var name = field.name
            if name.hasPrefix("enhanced_") {
                name.removeFirst("enhanced_".count)
            } else if names.contains("enhanced_" + name) {
                continue
            }
            guard let value = json(field.value, units: field.units) else {
                continue
            }
            switch field.value {
            case .int, .double, .array:
                output.append((key(name, units: field.units), value))
            default:
                output.append((name, value))
            }
        }
        return output
    }

    func json(_ value: FITValue, units: String?) -> JSONValue? {
        switch value {
        case .int(let number):
            return .number(Double(number))
        case .double(let number):
            guard number.isFinite else {
                return nil
            }
            let factor = units == "degrees" ? 1_000_000.0 : 1000.0
            return .number((number * factor).rounded() / factor)
        case .string(let text):
            return .string(text)
        case .bool(let flag):
            return .bool(flag)
        case .date(let date):
            return .string(local(date))
        case .localDate(let date):
            return .string(formatter.string(from: date))
        case .bytes:
            return nil
        case .array(let items):
            let mapped = items.map { $0.flatMap { json($0, units: units) } ?? .null }
            return mapped.allSatisfy({ $0 == .null }) ? nil : .array(mapped)
        }
    }

    func object(_ message: FITMessage) -> JSONValue? {
        let pairs = fields(message)
        guard !pairs.isEmpty else {
            return nil
        }
        return .object(Dictionary(pairs, uniquingKeysWith: { first, _ in first }))
    }

    func table(_ messages: [FITMessage], derive: ((FITMessage) -> [(String, JSONValue)])? = nil) -> JSONValue? {
        guard !messages.isEmpty else {
            return nil
        }
        var columns: [String] = []
        var known: Set<String> = []
        var rows: [[String: JSONValue]] = []
        for message in messages {
            var row: [String: JSONValue] = [:]
            for (key, value) in fields(message) + (derive?(message) ?? []) where row[key] == nil {
                row[key] = value
                if known.insert(key).inserted {
                    columns.append(key)
                }
            }
            rows.append(row)
        }
        guard !columns.isEmpty else {
            return nil
        }
        return .object([
            "columns": .array(columns.map { .string($0) }),
            "rows": .array(rows.map { row in .array(columns.map { row[$0] ?? .null }) }),
        ])
    }

    struct Point {
        let t: Double
        let date: Date
        var values: [String: Double]
    }

    func points() -> [Point] {
        guard let start else {
            return []
        }
        var output: [Point] = []
        for message in file.messages("record") {
            guard let date = message.timestamp else {
                continue
            }
            var values: [String: Double] = [:]
            for (key, value) in fields(message) {
                if case .number(let number) = value {
                    values[key] = number
                }
            }
            output.append(Point(t: date.timeIntervalSince(start), date: date, values: values))
        }
        return output
    }

    func wanted(_ key: String) -> Bool {
        guard !options.fields.isEmpty else {
            return true
        }
        return options.fields.contains { key == $0 || key.hasPrefix($0 + "_") }
    }

    mutating func recordsSection() -> (JSONValue?, JSONValue?) {
        let all = points()
        guard !all.isEmpty else {
            return (nil, nil)
        }
        let window = all.filter { point in
            (options.from.map { point.t >= $0 } ?? true) && (options.to.map { point.t <= $0 } ?? true)
        }
        var keys = Set(window.flatMap { $0.values.keys }).filter(wanted)
        keys.remove("timestamp")
        let ordered = Self.preferredSeries.filter(keys.contains) + keys.subtracting(Self.preferredSeries).sorted()
        var stats: [String: JSONValue] = [:]
        for key in ordered where !key.hasPrefix("position_") {
            let values = window.compactMap { $0.values[key] }
            guard !values.isEmpty else {
                continue
            }
            let mean = values.reduce(0, +) / Double(values.count)
            stats[key] = .object([
                "min": .number(Self.round(values.min()!)),
                "mean": .number(Self.round(mean)),
                "max": .number(Self.round(values.max()!)),
            ])
        }
        guard options.maxPoints > 0, !window.isEmpty else {
            return (nil, stats.isEmpty ? nil : .object(stats))
        }
        var rows = window
        var bucket: Double?
        if window.count > options.maxPoints {
            let first = window.first!.t
            let span = max(window.last!.t - first, 1)
            let width = span / Double(options.maxPoints)
            bucket = width
            var groups: [[Point]] = Array(repeating: [], count: options.maxPoints)
            for point in window {
                let index = min(options.maxPoints - 1, Int((point.t - first) / width))
                groups[index].append(point)
            }
            rows = groups.compactMap { group in
                guard let head = group.first else {
                    return nil
                }
                var values: [String: Double] = [:]
                for key in ordered {
                    let series = group.compactMap { $0.values[key] }
                    guard !series.isEmpty else {
                        continue
                    }
                    if key.hasPrefix("position_") {
                        values[key] = series.first
                    } else if Self.cumulative.contains(key) {
                        values[key] = series.last
                    } else {
                        values[key] = series.reduce(0, +) / Double(series.count)
                    }
                }
                return Point(t: head.t, date: head.date, values: values)
            }
            notes.append("The time series was averaged into \(rows.count) points of about \(Int(width.rounded())) s; record_stats has full-resolution min, mean and max.")
        }
        let columns = ["t_s"] + ordered.filter { key in rows.contains { $0.values[key] != nil } }
        var records: [String: JSONValue] = [
            "source_points": .number(Double(window.count)),
            "points": .number(Double(rows.count)),
            "columns": .array(columns.map { .string($0) }),
            "rows": .array(rows.map { point in
                .array([.number(Self.round(point.t, places: 1))] + columns.dropFirst().map { key in
                    point.values[key].map { .number(Self.round($0, places: key.hasPrefix("position_") ? 6 : 3)) } ?? .null
                })
            }),
        ]
        if let bucket {
            records["bucket_s"] = .number(Self.round(bucket, places: 1))
        }
        if options.from != nil || options.to != nil {
            records["from_s"] = .number(Self.round(window.first?.t ?? 0, places: 1))
            records["to_s"] = .number(Self.round(window.last?.t ?? 0, places: 1))
        }
        return (.object(records), stats.isEmpty ? nil : .object(stats))
    }

    static func round(_ value: Double, places: Int = 2) -> Double {
        let factor = pow(10, Double(places))
        return (value * factor).rounded() / factor
    }

    mutating func setsSection() -> JSONValue? {
        let sets = file.messages("set")
        guard !sets.isEmpty else {
            return nil
        }
        var titles: [String: String] = [:]
        for title in file.messages("exercise_title") {
            guard let name = title["wkt_step_name"]?.stringValue else {
                continue
            }
            let category = title["exercise_category"].map { "\($0)" } ?? ""
            let exercise = title["exercise_name"].map { "\($0)" } ?? ""
            titles["\(category)|\(exercise)"] = name
        }
        let heartRates: [(Date, Double)] = file.messages("record").compactMap { message in
            guard let date = message.timestamp, let rate = message["heart_rate"]?.doubleValue else {
                return nil
            }
            return (date, rate)
        }
        let columns = ["set", "start", "exercise", "category", "reps", "weight_kg", "duration_s", "rest_after_s", "avg_hr", "max_hr"]
        var rows: [[String: JSONValue]] = []
        var totalReps = 0.0
        var volume = 0.0
        var rest = 0.0
        for message in sets {
            let duration = message["duration"]?.doubleValue
            if message["set_type"]?.stringValue == "rest" {
                rest += duration ?? 0
                if !rows.isEmpty, rows[rows.count - 1]["rest_after_s"] == nil, let duration {
                    rows[rows.count - 1]["rest_after_s"] = .number(duration.rounded())
                }
                continue
            }
            var row: [String: JSONValue] = ["set": .number(Double(rows.count + 1))]
            let start = message["start_time"]?.dateValue ?? message.timestamp
            if let start {
                row["start"] = .string(local(start))
            }
            let category = Self.first(message["category"])
            let subtype = Self.first(message["category_subtype"])
            let categoryName = category?.stringValue
            if let categoryName {
                row["category"] = .string(categoryName)
            }
            let exerciseName = categoryName.flatMap { name in
                subtype?.intValue.flatMap { profile.name(of: $0, in: "\(name)_exercise_name") }
            }
            let titleKey = "\(category.map { "\($0)" } ?? "")|\(subtype.map { "\($0)" } ?? "")"
            if let exercise = titles[titleKey] ?? exerciseName ?? categoryName {
                row["exercise"] = .string(exercise)
            }
            let reps = message["repetitions"]?.doubleValue
            let weight = message["weight"]?.doubleValue
            row["reps"] = reps.map { .number($0) }
            row["weight_kg"] = weight.map { .number(Self.round($0)) }
            row["duration_s"] = duration.map { .number(Self.round($0, places: 1)) }
            if let reps {
                totalReps += reps
                volume += reps * (weight ?? 0)
            }
            if let start, let duration {
                let end = start.addingTimeInterval(duration)
                let inside = heartRates.filter { $0.0 >= start && $0.0 <= end }.map(\.1)
                if !inside.isEmpty {
                    row["avg_hr"] = .number((inside.reduce(0, +) / Double(inside.count)).rounded())
                    row["max_hr"] = .number(inside.max()!)
                }
            }
            rows.append(row)
        }
        guard !rows.isEmpty else {
            return nil
        }
        let used = columns.filter { column in rows.contains { $0[column] != nil } }
        notes.append("Sets are what the watch recorded. Edits made later in Garmin Connect don't show here.")
        return .object([
            "columns": .array(used.map { .string($0) }),
            "rows": .array(rows.map { row in .array(used.map { row[$0] ?? .null }) }),
            "totals": .object([
                "sets": .number(Double(rows.count)),
                "reps": .number(totalReps),
                "volume_kg": .number(Self.round(volume, places: 1)),
                "rest_s": .number(rest.rounded()),
            ]),
        ])
    }

    static func first(_ value: FITValue?) -> FITValue? {
        if case .array(let items) = value {
            return items.compactMap { $0 }.first
        }
        return value
    }
}
