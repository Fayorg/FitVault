import Foundation
import GarminPersonalAPI
import GRDB

public enum ExportFormat: String, CaseIterable, Sendable, Codable {
    case csv
    case json
    case raw
    case sqlite
    case fit
    case summary

    public var title: String {
        switch self {
        case .csv: return "CSV (zip, one file per table)"
        case .json: return "JSON (normalized tables)"
        case .raw: return "Raw Garmin JSON (zip)"
        case .sqlite: return "SQLite snapshot"
        case .fit: return "FIT files (zip)"
        case .summary: return "AI summary (Markdown)"
        }
    }

    public var fileExtension: String {
        switch self {
        case .csv, .raw, .fit: return "zip"
        case .json: return "json"
        case .sqlite: return "sqlite"
        case .summary: return "md"
        }
    }

    public var supportsDateRange: Bool {
        self != .sqlite
    }
}

public enum ExportError: Error, LocalizedError {
    case archiveFailed(String)
    case invalidRange
    case destinationExists(String)

    public var errorDescription: String? {
        switch self {
        case .archiveFailed(let message):
            return "Could not create the zip archive: \(message)"
        case .invalidRange:
            return "The start date is after the end date."
        case .destinationExists(let path):
            return "\(path) already exists."
        }
    }
}

public struct ExportResult: Sendable {
    public let format: ExportFormat
    public let url: URL
    public let items: Int
    public let bytes: Int64
}

public struct Exporter: Sendable {
    public let database: AppDatabase
    public let paths: Paths
    let files: ActivityFiles
    let timeZone: TimeZone
    let clock: @Sendable () -> Date

    public init(database: AppDatabase, paths: Paths, files: ActivityFiles? = nil, timeZone: TimeZone = .current, clock: @escaping @Sendable () -> Date = { Date() }) {
        self.database = database
        self.paths = paths
        self.files = files ?? ActivityFiles(folder: paths.activities)
        self.timeZone = timeZone
        self.clock = clock
    }

    var today: CalendarDate {
        CalendarDate(clock(), in: timeZone)
    }

    public static func fileName(for format: ExportFormat, from: CalendarDate?, to: CalendarDate?, today: CalendarDate = .today()) -> String {
        var name = "fitvault-\(format.rawValue)"
        if format.supportsDateRange, from != nil || to != nil {
            name += "-\(from?.description ?? "start")_\((to ?? today).description)"
        } else {
            name += "-\(today)"
        }
        return "\(name).\(format.fileExtension)"
    }

    public func defaultDestination(for format: ExportFormat, from: CalendarDate?, to: CalendarDate?) -> URL {
        paths.exports.appendingPathComponent(Self.fileName(for: format, from: from, to: to, today: today))
    }

    public func export(_ format: ExportFormat, from: CalendarDate? = nil, to: CalendarDate? = nil, destination: URL? = nil, overwrite: Bool = true) async throws -> ExportResult {
        if let from, let to, from > to {
            throw ExportError.invalidRange
        }
        let url = destination ?? defaultDestination(for: format, from: from, to: to)
        if !overwrite, FileManager.default.fileExists(atPath: url.path) {
            throw ExportError.destinationExists(url.path)
        }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let range = DateRange(from: from, to: to)
        let items: Int
        switch format {
        case .csv: items = try await exportCSV(range, to: url)
        case .json: items = try await exportJSON(range, to: url)
        case .raw: items = try await exportRaw(range, to: url)
        case .sqlite: items = try await exportSQLite(to: url)
        case .fit: items = try await exportFIT(range, to: url)
        case .summary: items = try await exportSummary(to: to ?? today, url: url)
        }
        let bytes = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
        return ExportResult(format: format, url: url, items: items, bytes: bytes)
    }

    struct DateRange: Sendable {
        let from: String
        let to: String

        init(from: CalendarDate?, to: CalendarDate?) {
            self.from = from?.description ?? "0000-01-01"
            self.to = to?.description ?? "9999-12-31"
        }

        var arguments: StatementArguments {
            ["from": from, "to": to]
        }
    }

    static let activitiesInRange = "SELECT id FROM activity WHERE date BETWEEN :from AND :to"

    static let tables: [(name: String, sql: String)] = [
        ("daily_summary", "SELECT * FROM daily_summary WHERE date BETWEEN :from AND :to ORDER BY date"),
        ("sleep", "SELECT * FROM sleep WHERE date BETWEEN :from AND :to ORDER BY date"),
        ("sleep_stage", "SELECT * FROM sleep_stage WHERE date BETWEEN :from AND :to ORDER BY date, start_gmt"),
        ("hrv", "SELECT * FROM hrv WHERE date BETWEEN :from AND :to ORDER BY date"),
        ("heart_rate_daily", "SELECT * FROM heart_rate_daily WHERE date BETWEEN :from AND :to ORDER BY date"),
        ("steps_interval", "SELECT * FROM steps_interval WHERE date BETWEEN :from AND :to ORDER BY date, start_gmt"),
        ("weight", "SELECT * FROM weight WHERE date BETWEEN :from AND :to ORDER BY ts_gmt"),
        ("vo2max", "SELECT * FROM vo2max WHERE date BETWEEN :from AND :to ORDER BY date, sport"),
        ("activity", "SELECT * FROM activity WHERE date BETWEEN :from AND :to ORDER BY start_local"),
        ("exercise_set", "SELECT * FROM exercise_set WHERE activity_id IN (\(activitiesInRange)) ORDER BY activity_id, idx"),
        ("workout_step", "SELECT * FROM workout_step WHERE activity_id IN (\(activitiesInRange)) ORDER BY activity_id, workout_idx, step_idx"),
        ("nutrition_daily", "SELECT * FROM nutrition_daily WHERE date BETWEEN :from AND :to ORDER BY date"),
        ("food_log", "SELECT * FROM food_log WHERE date BETWEEN :from AND :to ORDER BY date, idx"),
        ("weight_goal", "SELECT * FROM weight_goal ORDER BY start_date"),
        ("profile", "SELECT * FROM profile ORDER BY key"),
        ("goal", "SELECT * FROM goal ORDER BY id"),
        ("training_plan", "SELECT * FROM training_plan WHERE date BETWEEN :from AND :to ORDER BY date, id"),
        ("meal_plan", "SELECT * FROM meal_plan WHERE date BETWEEN :from AND :to ORDER BY date, id"),
        ("grocery_list", "SELECT * FROM grocery_list WHERE week_start BETWEEN date(:from, '-6 days') AND :to ORDER BY week_start, id"),
        ("note", "SELECT * FROM note WHERE date BETWEEN :from AND :to ORDER BY date, id"),
        ("meal_log", "SELECT * FROM meal_log WHERE date BETWEEN :from AND :to ORDER BY date, time, id"),
        ("strength_log", "SELECT * FROM strength_log WHERE date BETWEEN :from AND :to ORDER BY date, exercise, set_number"),
        ("weekly", "SELECT * FROM v_week WHERE week_start BETWEEN date(:from, '-6 days', 'weekday 1') AND :to ORDER BY week_start"),
        ("weight_by_day", "SELECT * FROM v_weight_daily WHERE date BETWEEN :from AND :to ORDER BY date"),
        ("nutrition_by_day", "SELECT * FROM v_nutrition_daily WHERE date BETWEEN :from AND :to ORDER BY date"),
    ]

    static func text(_ value: DatabaseValue) -> String {
        switch value.storage {
        case .null:
            return ""
        case .int64(let number):
            return String(number)
        case .double(let number):
            if number.rounded() == number, abs(number) < 1e15 {
                return String(Int64(number))
            }
            return String(number)
        case .string(let text):
            return text
        case .blob(let data):
            return data.base64EncodedString()
        }
    }

    static func jsonValue(_ value: DatabaseValue) -> Any {
        switch value.storage {
        case .null: return NSNull()
        case .int64(let number): return number
        case .double(let number): return number
        case .string(let text): return text
        case .blob(let data): return data.base64EncodedString()
        }
    }

    func exportCSV(_ range: DateRange, to url: URL) async throws -> Int {
        let directory = try Archive.temporaryDirectory(named: url.deletingPathExtension().lastPathComponent)
        defer { Archive.cleanUp(directory) }
        let count = try await database.writer.read { db -> Int in
            for table in Self.tables {
                let statement = try db.makeStatement(sql: table.sql)
                var output = CSV.line(statement.columnNames)
                let rows = try Row.fetchCursor(statement, arguments: range.arguments)
                while let row = try rows.next() {
                    output += CSV.line(row.databaseValues.map(Self.text))
                }
                try Data(output.utf8).write(to: directory.appendingPathComponent("\(table.name).csv"))
            }
            return Self.tables.count
        }
        try Data(readme(range).utf8).write(to: directory.appendingPathComponent("README.txt"))
        try Archive.zip(directory: directory, to: url)
        return count
    }

    func readme(_ range: DateRange) -> String {
        """
        FitVault export, created \(Timestamp.iso(clock())).
        Date range: \(range.from == "0000-01-01" ? "all" : range.from) to \(range.to == "9999-12-31" ? "all" : range.to).
        Units: kilograms, kilocalories, meters and seconds unless a column name says otherwise (_h hours, _min minutes, _ms milliseconds, _pct percent).
        Dates are local calendar days (YYYY-MM-DD). Timestamps ending in Z are UTC.
        weekly.csv, weight_by_day.csv and nutrition_by_day.csv are derived rollups.

        """
    }

    func exportJSON(_ range: DateRange, to url: URL) async throws -> Int {
        let exportedAt = Timestamp.iso(clock())
        let data = try await database.writer.read { db -> Data in
            var tables: [String: Any] = [:]
            for table in Self.tables {
                let statement = try db.makeStatement(sql: table.sql)
                let columns = statement.columnNames
                var rows: [[String: Any]] = []
                let cursor = try Row.fetchCursor(statement, arguments: range.arguments)
                while let row = try cursor.next() {
                    var object: [String: Any] = [:]
                    for (index, value) in row.databaseValues.enumerated() {
                        object[columns[index]] = Self.jsonValue(value)
                    }
                    rows.append(object)
                }
                tables[table.name] = rows
            }
            let document: [String: Any] = [
                "format": "fitvault-export",
                "version": 1,
                "exported_at": exportedAt,
                "from": range.from == "0000-01-01" ? NSNull() : range.from,
                "to": range.to == "9999-12-31" ? NSNull() : range.to,
                "units": "kg, kcal, m, s unless the column name says otherwise",
                "tables": tables,
            ]
            return try JSONSerialization.data(withJSONObject: document, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        }
        try data.write(to: url, options: .atomic)
        return Self.tables.count
    }

    static func safeName(_ text: String) -> String {
        String(text.map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == "." ? $0 : "_" })
    }

    func exportRaw(_ range: DateRange, to url: URL) async throws -> Int {
        let directory = try Archive.temporaryDirectory(named: url.deletingPathExtension().lastPathComponent)
        defer { Archive.cleanUp(directory) }
        let count = try await database.writer.read { db -> Int in
            let rows = try Row.fetchCursor(db, sql: """
                SELECT dataset, key, date, fetched_at, http_status, sha256, body FROM raw_payload
                WHERE (date BETWEEN :from AND :to)
                   OR (date IS NULL AND dataset NOT IN ('activity_details', 'activity_workouts', 'activity_file_missing'))
                   OR (dataset IN ('activity_details', 'activity_workouts') AND CAST(key AS INTEGER) IN (\(Self.activitiesInRange)))
                ORDER BY dataset, key
                """, arguments: range.arguments)
            var index = CSV.line(["dataset", "key", "date", "fetched_at", "http_status", "sha256", "file"])
            var count = 0
            var created = Set<String>()
            while let row = try rows.next() {
                let dataset: String = row["dataset"]
                let key: String = row["key"]
                let body: Data = row["body"] ?? Data()
                let folder = Self.safeName(dataset)
                if created.insert(folder).inserted {
                    try FileManager.default.createDirectory(at: directory.appendingPathComponent(folder), withIntermediateDirectories: true)
                }
                let file = "\(folder)/\(Self.safeName(key)).json"
                try body.write(to: directory.appendingPathComponent(file))
                let date: String = row["date"] ?? ""
                let fetchedAt: String = row["fetched_at"] ?? ""
                let status: Int = row["http_status"] ?? 0
                let hash: String = row["sha256"] ?? ""
                index += CSV.line([dataset, key, date, fetchedAt, String(status), hash, file])
                count += 1
            }
            try Data(index.utf8).write(to: directory.appendingPathComponent("index.csv"))
            return count
        }
        try Archive.zip(directory: directory, to: url)
        return count
    }

    func exportSQLite(to url: URL) async throws -> Int {
        try? FileManager.default.removeItem(at: url)
        try await database.writer.writeCopy(to: url, key: nil)
        return 1
    }

    func exportFIT(_ range: DateRange, to url: URL) async throws -> Int {
        let directory = try Archive.temporaryDirectory(named: url.deletingPathExtension().lastPathComponent)
        defer { Archive.cleanUp(directory) }
        let stored = try await database.writer.read { db in
            try Row.fetchAll(db, sql: """
                SELECT f.activity_id, a.date, a.type_key FROM activity_file f JOIN activity a ON a.id = f.activity_id
                WHERE a.date BETWEEN :from AND :to ORDER BY a.start_local
                """, arguments: range.arguments).map { row -> (Int, String, String) in
                (row["activity_id"], row["date"] ?? "unknown", row["type_key"] ?? "activity")
            }
        }
        var count = 0
        for (id, date, type) in stored {
            guard FileManager.default.fileExists(atPath: self.files.url(id).path) else {
                continue
            }
            let name = "\(date)_\(Self.safeName(type))_\(id).zip"
            try self.files.read(id).write(to: directory.appendingPathComponent(name))
            count += 1
        }
        try Archive.zip(directory: directory, to: url)
        return count
    }
}
