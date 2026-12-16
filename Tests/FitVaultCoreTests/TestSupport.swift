import Foundation
import GarminConnectWeb
import GarminPersonalAPI
import GRDB
@testable import FitVaultCore

struct MockRequest: Sendable, Hashable {
    let path: String
    let query: [String: String]

    var lastComponents: [String] {
        path.split(separator: "/").map(String.init)
    }

    var pathRange: ClosedRange<CalendarDate>? {
        let parts = lastComponents
        guard parts.count >= 2, let from = CalendarDate(parts[parts.count - 2]), let to = CalendarDate(parts[parts.count - 1]) else {
            return nil
        }
        return from...to
    }

    var queryRange: ClosedRange<CalendarDate>? {
        guard let from = query["startDate"].flatMap({ CalendarDate($0) }), let to = query["endDate"].flatMap({ CalendarDate($0) }) else {
            return nil
        }
        return from...to
    }
}

struct MockReply: Sendable {
    let status: Int
    let data: Data

    static func json(_ value: JSONValue) -> MockReply {
        MockReply(status: 200, data: (try? value.data()) ?? Data())
    }

    static let noContent = MockReply(status: 204, data: Data())
}

final class MockSource: GarminDataSource, ArchiveRestoring {
    let requests = Locked<[MockRequest]>([])
    let restores = Locked<[CalendarDate]>([])
    let handler: @Sendable (MockRequest) throws -> MockReply
    let restoreHandler: (@Sendable (CalendarDate) throws -> ConnectWebRestoreStatus)?

    init(
        handler: @escaping @Sendable (MockRequest) throws -> MockReply,
        restore: (@Sendable (CalendarDate) throws -> ConnectWebRestoreStatus)? = nil
    ) {
        self.handler = handler
        self.restoreHandler = restore
    }

    func requestRestore(on date: CalendarDate) async throws -> ConnectWebRestoreStatus {
        restores.withValue { $0.append(date) }
        guard let restoreHandler else {
            throw GarminAPIError.http(status: 404, body: nil)
        }
        return try restoreHandler(date)
    }

    func fetch<Response: Sendable>(_ endpoint: Endpoint<Response>) async throws -> RawResponse {
        let query = Dictionary(endpoint.query.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { $1 })
        let request = MockRequest(path: endpoint.path, query: query)
        requests.withValue { $0.append(request) }
        let reply = try handler(request)
        return RawResponse(
            url: URL(string: "https://example.invalid" + endpoint.pathAndQuery)!,
            status: reply.status,
            headers: [:],
            data: reply.data,
            fetchedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
    }

    var recorded: [MockRequest] {
        requests.current
    }

    func recorded(containing fragment: String) -> [MockRequest] {
        recorded.filter { $0.path.contains(fragment) }
    }
}

struct TestVault {
    let paths: Paths
    let database: AppDatabase
    let clock: Locked<Date>

    init(today: String = "2026-12-14") throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("fitvault-tests-\(UUID().uuidString)", isDirectory: true)
        paths = Paths(root: root)
        try paths.prepare()
        database = try AppDatabase.inMemory()
        clock = Locked(TestVault.noon(today))
    }

    static func noon(_ day: String) -> Date {
        let date = CalendarDate(day)!
        return date.startOfDay(in: TimeZone(identifier: "UTC")!).addingTimeInterval(12 * 3600)
    }

    func setToday(_ day: String) {
        clock.withValue { $0 = TestVault.noon(day) }
    }

    func engine(
        _ source: MockSource,
        webSource: MockSource? = nil,
        webEnabled: Bool? = nil,
        historyStart: String = "2006-01-01",
        settings: Settings = Settings()
    ) -> SyncEngine {
        var settings = settings
        settings.historyStart = CalendarDate(historyStart)
        settings.connectWebEnabled = webEnabled ?? (webSource != nil)
        var sources: [DataSourceKind: any GarminDataSource] = [.personalAPI: source]
        sources[.connectWeb] = webSource
        let clock = clock
        return SyncEngine(
            database: database,
            sources: sources,
            unavailable: [.connectWeb: "Sign in to Garmin Connect."],
            paths: paths,
            settings: settings,
            timeZone: TimeZone(identifier: "UTC")!,
            clock: { clock.current },
            restoreSettle: 0
        )
    }

    func state(_ dataset: Dataset) async throws -> SyncState {
        try await database.writer.read { try SyncState.load($0, dataset: dataset) }
    }

    func count(_ sql: String, _ arguments: StatementArguments = []) async throws -> Int {
        try await database.writer.read { try Int.fetchOne($0, sql: sql, arguments: arguments) ?? 0 }
    }
}

extension ClosedRange where Bound == CalendarDate {
    var days: [CalendarDate] {
        Array(lowerBound...upperBound)
    }
}

func dailySummaryItem(_ day: CalendarDate, meaningful: Bool) -> JSONValue {
    var item: [String: JSONValue] = [
        "calendarDate": .string(day.description),
        "includesWellnessData": .bool(meaningful),
    ]
    if meaningful {
        item["movement"] = ["steps": ["value": 8000, "goal": 7500, "distanceInMeters": 6200]]
        item["heartRate"] = ["restingValue": 52, "minValue": 48, "maxValue": 150]
        item["calories"] = ["burnedTotal": 2600, "burnedActive": 600, "burnedResting": 2000]
    }
    return .object(item)
}

func stepsChart(_ day: CalendarDate, offsetHours: Int = 1, steps: [Int]) -> JSONValue {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(identifier: "UTC")
    formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss'.0'"
    let start = day.startOfDay(in: TimeZone(identifier: "UTC")!).addingTimeInterval(TimeInterval(-offsetHours * 3600))
    let entries: [JSONValue] = steps.enumerated().map { index, count in
        let from = start.addingTimeInterval(TimeInterval(index * 900))
        return [
            "startGMT": .string(formatter.string(from: from)),
            "endGMT": .string(formatter.string(from: from.addingTimeInterval(900))),
            "steps": .number(Double(count)),
            "pushes": 0,
            "primaryActivityLevel": .string(count > 0 ? "active" : "sedentary"),
            "activityLevelConstant": .bool(count == 0),
        ]
    }
    return .array(entries)
}

func stepsChart(_ day: CalendarDate, offsetHours: Int = 1, total: Int, buckets: Int = 96) -> JSONValue {
    let base = total / buckets
    let steps = (0..<buckets).map { $0 == 0 ? base + total % buckets : base }
    return stepsChart(day, offsetHours: offsetHours, steps: steps)
}

func sleepData(_ night: CalendarDate, offsetHours: Int = 1, bedtimeMinutes: Int = 20, stages: [(level: Double, minutes: Int)]) -> JSONValue {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(identifier: "UTC")
    formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss'.0'"
    let start = night.startOfDay(in: TimeZone(identifier: "UTC")!).addingTimeInterval(TimeInterval(bedtimeMinutes * 60 - offsetHours * 3600))
    var levels: [JSONValue] = []
    var totals: [Int: Int] = [:]
    var cursor = start
    for stage in stages {
        let end = cursor.addingTimeInterval(TimeInterval(stage.minutes * 60))
        levels.append([
            "startGMT": .string(formatter.string(from: cursor)),
            "endGMT": .string(formatter.string(from: end)),
            "activityLevel": .number(stage.level),
        ])
        totals[Int(stage.level), default: 0] += stage.minutes * 60
        cursor = end
    }
    let offset = Double(offsetHours * 3_600_000)
    let startMs = start.timeIntervalSince1970 * 1000
    let endMs = cursor.timeIntervalSince1970 * 1000
    return [
        "dailySleepDTO": [
            "calendarDate": .string(night.description),
            "sleepTimeSeconds": .number(Double(cursor.timeIntervalSince(start)) - Double(totals[3] ?? 0)),
            "sleepStartTimestampGMT": .number(startMs),
            "sleepEndTimestampGMT": .number(endMs),
            "sleepStartTimestampLocal": .number(startMs + offset),
            "sleepEndTimestampLocal": .number(endMs + offset),
            "deepSleepSeconds": .number(Double(totals[0] ?? 0)),
            "lightSleepSeconds": .number(Double(totals[1] ?? 0)),
            "remSleepSeconds": .number(Double(totals[2] ?? 0)),
            "awakeSleepSeconds": .number(Double(totals[3] ?? 0)),
        ],
        "sleepLevels": levels.isEmpty ? .null : .array(levels),
        "sleepHeartRate": [["value": 52, "startGMT": .number(startMs)]],
        "restingHeartRate": 50,
    ]
}

func archivedSleep(_ night: CalendarDate) -> JSONValue {
    var json = sleepData(night, stages: [(1, 400)])
    if case .object(var object) = json {
        object["sleepLevels"] = .null
        object["sleepHeartRate"] = .null
        json = .object(object)
    }
    return json
}

let typicalNight: [(level: Double, minutes: Int)] = [(1, 11), (0, 48), (1, 15), (2, 17), (1, 10), (0, 23), (3, 1), (1, 38), (2, 10), (1, 29), (0, 37), (1, 74), (2, 26), (1, 32), (3, 14), (1, 10), (2, 18)]
