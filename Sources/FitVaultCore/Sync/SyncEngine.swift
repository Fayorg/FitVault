import Foundation
import GarminConnectWeb
import GarminPersonalAPI
import GRDB

public struct SyncOptions: Sendable {
    public var backfill: Bool
    public var datasets: Set<Dataset>?
    public var downloadActivityFiles: Bool
    public var forceReference: Bool
    public var overlapDays: Int
    public var emptySpanDays: Int
    public var referenceRefreshInterval: TimeInterval
    public var activityPageSize: Int

    public init(
        backfill: Bool = true,
        datasets: Set<Dataset>? = nil,
        downloadActivityFiles: Bool = true,
        forceReference: Bool = false,
        overlapDays: Int = 3,
        emptySpanDays: Int = 365,
        referenceRefreshInterval: TimeInterval = 20 * 3600,
        activityPageSize: Int = 500
    ) {
        self.backfill = backfill
        self.datasets = datasets
        self.downloadActivityFiles = downloadActivityFiles
        self.forceReference = forceReference
        self.overlapDays = overlapDays
        self.emptySpanDays = emptySpanDays
        self.referenceRefreshInterval = referenceRefreshInterval
        self.activityPageSize = activityPageSize
    }
}

final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) {
        self.value = value
    }

    func withValue<Result>(_ body: (inout Value) throws -> Result) rethrows -> Result {
        lock.lock()
        defer { lock.unlock() }
        return try body(&value)
    }

    var current: Value {
        withValue { $0 }
    }
}

struct CountingSource: GarminDataSource {
    let base: any GarminDataSource
    let counter = Locked(0)

    func fetch<Response: Sendable>(_ endpoint: Endpoint<Response>) async throws -> RawResponse {
        counter.withValue { $0 += 1 }
        return try await base.fetch(endpoint)
    }
}

struct ChunkOutcome {
    var records = 0
    var dates: [CalendarDate] = []

    mutating func merge(_ other: ChunkOutcome) {
        records += other.records
        dates += other.dates
    }
}

public final class SyncEngine: Sendable {
    public let database: AppDatabase
    public let paths: Paths
    public let settings: Settings
    let sources: [DataSourceKind: any GarminDataSource]
    let unavailable: [DataSourceKind: String]
    let timeZone: TimeZone
    let clock: @Sendable () -> Date
    let restoreSettle: TimeInterval
    let files: ActivityFiles

    public init(
        database: AppDatabase,
        sources: [DataSourceKind: any GarminDataSource],
        unavailable: [DataSourceKind: String] = [:],
        paths: Paths,
        settings: Settings,
        timeZone: TimeZone = .current,
        clock: @escaping @Sendable () -> Date = { Date() },
        restoreSettle: TimeInterval = 10,
        files: ActivityFiles? = nil
    ) {
        self.files = files ?? ActivityFiles(folder: paths.activities)
        self.restoreSettle = restoreSettle
        self.database = database
        self.sources = sources
        self.unavailable = unavailable
        self.paths = paths
        self.settings = settings
        self.timeZone = timeZone
        self.clock = clock
    }

    public convenience init(
        database: AppDatabase,
        source: any GarminDataSource,
        paths: Paths,
        settings: Settings,
        timeZone: TimeZone = .current,
        clock: @escaping @Sendable () -> Date = { Date() },
        files: ActivityFiles? = nil
    ) {
        self.init(database: database, sources: [.personalAPI: source], paths: paths, settings: settings, timeZone: timeZone, clock: clock, files: files)
    }

    public func run(_ options: SyncOptions = SyncOptions(), onEvent: @escaping @Sendable (SyncEvent) -> Void = { _ in }) async throws -> SyncReport {
        guard let historyStart = settings.historyStart else {
            throw SyncError.historyStartNotSet
        }
        let datasets = Dataset.allCases.filter { dataset in
            if let selected = options.datasets {
                return selected.contains(dataset)
            }
            return settings.isEnabled(dataset)
        }
        let lock = try SyncLock(url: paths.syncLock)
        defer { withExtendedLifetime(lock) {} }
        let states = try await database.writer.read { try SyncState.all($0) }
        let pending = datasets.contains { sources[$0.source] != nil && $0.kind != .reference && states[$0.rawValue]?.backfillDone != true }
        let mode: SyncMode = options.backfill && pending ? .backfill : .incremental
        let counters = sources.mapValues { CountingSource(base: $0) }
        var report = SyncReport(mode: mode, startedAt: clock(), finishedAt: clock(), requests: 0, records: 0, failures: [:], aborted: nil)
        var stopped: [DataSourceKind: String] = [:]
        onEvent(.started(mode: mode, datasets: datasets))

        for dataset in datasets {
            if Task.isCancelled {
                report.aborted = "Cancelled"
                break
            }
            guard let counting = counters[dataset.source], stopped[dataset.source] == nil else {
                let reason = stopped[dataset.source] ?? unavailable[dataset.source] ?? "\(dataset.source.title) is not set up."
                report.skipped[dataset] = reason
                onEvent(.datasetSkipped(dataset, reason: reason))
                continue
            }
            onEvent(.datasetStarted(dataset))
            let before = counting.counter.current
            var state = try await database.writer.read { try SyncState.load($0, dataset: dataset) }
            do {
                let records = try await sync(dataset, source: counting, start: historyStart, options: options, state: &state, onEvent: onEvent)
                state.lastSuccessAt = Timestamp.iso(clock())
                state.lastError = nil
                try await save(state)
                report.records += records
                onEvent(.datasetFinished(dataset, records: records, requests: counting.counter.current - before))
            } catch is CancellationError {
                report.aborted = "Cancelled"
                break
            } catch {
                let message = describe(error)
                state.lastError = message
                state.lastErrorAt = Timestamp.iso(clock())
                try? await save(state)
                report.failures[dataset] = message
                onEvent(.datasetFailed(dataset, message: message))
                if Self.isFatal(error) {
                    stopped[dataset.source] = message
                    if dataset.source == .personalAPI {
                        report.aborted = message
                    } else {
                        report.sourceErrors[dataset.source] = message
                    }
                }
            }
        }

        let restorable = Set(datasets).intersection(ArchiveRestore.datasets)
        if let shown = Self.restoreEventDataset(restorable), settings.connectWebRestoreArchived, report.aborted != "Cancelled", !Task.isCancelled,
           stopped[.connectWeb] == nil, let counting = counters[.connectWeb], let restorer = sources[.connectWeb] as? any ArchiveRestoring {
            do {
                report.restore = try await restoreArchived(source: counting, restorer: restorer, start: historyStart, datasets: restorable, onEvent: onEvent)
            } catch is CancellationError {
                report.aborted = "Cancelled"
            } catch {
                let message = describe(error)
                if Self.isFatal(error) {
                    report.sourceErrors[.connectWeb] = message
                } else {
                    report.restore = RestoreSummary(problem: message)
                }
                onEvent(.warning(shown, message: "Restoring archived days: \(message)"))
            }
        }

        report.requests = counters.values.reduce(0) { $0 + $1.counter.current }
        report.finishedAt = clock()
        let finished = report
        try? await database.writer.write { db in
            try db.execute(
                sql: "INSERT INTO sync_run (started_at, finished_at, mode, requests, records, errors, outcome) VALUES (?, ?, ?, ?, ?, ?, ?)",
                arguments: [
                    Timestamp.iso(finished.startedAt), Timestamp.iso(finished.finishedAt), finished.mode.rawValue,
                    finished.requests, finished.records, finished.failures.count,
                    finished.aborted ?? (finished.failures.isEmpty ? "ok" : "partial"),
                ]
            )
        }
        onEvent(.finished(report))
        return report
    }

    public func resetBackfill() async throws {
        try await database.writer.write { db in
            try db.execute(sql: "UPDATE sync_state SET backfill_done = 0")
        }
    }

    static func isFatal(_ error: any Error) -> Bool {
        if error is ConnectWebError {
            return true
        }
        guard let error = error as? GarminAPIError else {
            return false
        }
        switch error {
        case .missingAPIKey, .invalidAPIKey, .unauthorized, .rateLimited, .transport, .invalidTokenResponse:
            return true
        case .http, .decoding:
            return false
        }
    }

    func describe(_ error: any Error) -> String {
        if let error = error as? LocalizedError, let description = error.errorDescription {
            return description
        }
        return String(describing: error)
    }

    var today: CalendarDate {
        CalendarDate(clock(), in: timeZone)
    }

    func save(_ state: SyncState) async throws {
        let now = clock()
        try await database.writer.write { db in
            try state.save(db, now: now)
        }
    }

    func sync(
        _ dataset: Dataset,
        source: any GarminDataSource,
        start: CalendarDate,
        options: SyncOptions,
        state: inout SyncState,
        onEvent: @escaping @Sendable (SyncEvent) -> Void
    ) async throws -> Int {
        switch dataset.kind {
        case .reference:
            return try await syncReference(dataset, source: source, options: options, state: &state)
        case .range(let maxDays):
            guard let handler = Handlers.range(dataset) else { return 0 }
            return try await syncRange(dataset, handler: handler, maxDays: maxDays, source: source, start: start, options: options, state: &state, onEvent: onEvent)
        case .perDay:
            guard let handler = Handlers.perDay(dataset) else { return 0 }
            return try await syncPerDay(dataset, handler: handler, source: source, start: start, options: options, state: &state, onEvent: onEvent)
        case .activities:
            return try await syncActivities(source: source, start: start, options: options, state: &state, onEvent: onEvent)
        }
    }

    func syncReference(_ dataset: Dataset, source: any GarminDataSource, options: SyncOptions, state: inout SyncState) async throws -> Int {
        guard let handler = Handlers.reference(dataset) else {
            return 0
        }
        if !options.forceReference, let last = state.lastSuccessAt.flatMap({ ISO8601DateFormatter().date(from: $0) }),
           clock().timeIntervalSince(last) < options.referenceRefreshInterval {
            return 0
        }
        let day = today
        let raw = try await handler.fetch(source, day)
        guard !raw.isEmpty else {
            return 0
        }
        let json = try? JSONValue(data: raw.data)
        let key = handler.key(day)
        let records = try await database.writer.write { db -> Int in
            try db.storeRaw(dataset: dataset.rawValue, key: key, date: day.description, status: raw.status, body: raw.data, fetchedAt: raw.fetchedAt)
            guard let json else { return 0 }
            return try handler.normalize(db, json, raw.fetchedAt)
        }
        state.newestSynced = day
        return records
    }

    func syncRange(
        _ dataset: Dataset,
        handler: RangeHandler,
        maxDays: Int,
        source: any GarminDataSource,
        start: CalendarDate,
        options: SyncOptions,
        state: inout SyncState,
        onEvent: @escaping @Sendable (SyncEvent) -> Void
    ) async throws -> Int {
        let today = today
        var records = 0
        let incrementalFrom = max(start, (state.newestSynced ?? today).adding(days: -options.overlapDays))
        if incrementalFrom <= today {
            for chunk in (incrementalFrom...today).chunked(maxDays: state.chunkDays ?? maxDays) {
                try Task.checkCancellation()
                let outcome = try await fetchRange(dataset, handler: handler, range: chunk, source: source, state: &state)
                records += outcome.records
                state.noteData(outcome.dates)
            }
            state.newestSynced = today
            state.oldestSynced = min(state.oldestSynced ?? incrementalFrom, incrementalFrom)
            try await save(state)
        }

        guard options.backfill, !state.backfillDone else {
            return records
        }
        var lower = start
        if dataset.isDeviceData {
            let summaries = try await database.writer.read { try SyncState.load($0, dataset: .dailySummaries) }
            if summaries.backfillDone, let floor = summaries.dataFloor {
                lower = max(start, floor)
            }
        }
        var emptyDays = 0
        var end = (state.oldestSynced ?? today).adding(days: -1)
        while end >= lower, emptyDays < max(options.emptySpanDays, 2 * (state.chunkDays ?? maxDays)) {
            try Task.checkCancellation()
            let size = state.chunkDays ?? maxDays
            let chunkStart = max(lower, end.adding(days: -(size - 1)))
            onEvent(.progress(dataset, detail: "\(chunkStart) … \(end)"))
            let outcome = try await fetchRange(dataset, handler: handler, range: chunkStart...end, source: source, state: &state)
            records += outcome.records
            emptyDays = outcome.dates.isEmpty ? emptyDays + (chunkStart...end).dayCount : 0
            state.noteData(outcome.dates)
            state.oldestSynced = chunkStart
            try await save(state)
            end = chunkStart.adding(days: -1)
        }
        state.backfillDone = true
        try await save(state)
        return records
    }

    func fetchRange(
        _ dataset: Dataset,
        handler: RangeHandler,
        range: ClosedRange<CalendarDate>,
        source: any GarminDataSource,
        state: inout SyncState
    ) async throws -> ChunkOutcome {
        let raw: RawResponse
        do {
            raw = try await handler.fetch(source, range.lowerBound, range.upperBound)
        } catch GarminAPIError.http(400, _) where range.dayCount > 1 {
            let half = max(1, range.dayCount / 2)
            state.chunkDays = half
            var outcome = ChunkOutcome()
            for part in range.chunked(maxDays: half) {
                outcome.merge(try await fetchRange(dataset, handler: handler, range: part, source: source, state: &state))
            }
            return outcome
        }
        return try await storeRange(dataset, handler: handler, range: range, raw: raw)
    }

    func storeRange(_ dataset: Dataset, handler: RangeHandler, range: ClosedRange<CalendarDate>, raw: RawResponse) async throws -> ChunkOutcome {
        let json: JSONValue? = raw.isEmpty ? nil : try? JSONValue(data: raw.data)
        var items: [RawItem] = []
        var whole = false
        if let json {
            if let split = handler.split(json) {
                items = split
            } else {
                items = [RawItem(key: rangeKey(range.lowerBound, range.upperBound), date: nil, json: json)]
                whole = true
            }
        }
        let storedItems = items
        let storeWhole = whole
        let records = try await database.writer.write { db -> Int in
            for item in storedItems {
                let body = storeWhole ? raw.data : try item.json.data()
                try db.storeRaw(dataset: dataset.rawValue, key: item.key, date: item.date?.description, status: raw.status, body: body, fetchedAt: raw.fetchedAt)
            }
            if json == nil, !raw.data.isEmpty {
                try db.storeRaw(dataset: dataset.rawValue, key: rangeKey(range.lowerBound, range.upperBound), date: nil, status: raw.status, body: raw.data, fetchedAt: raw.fetchedAt)
            }
            return try handler.normalize(db, storedItems, range.lowerBound, range.upperBound)
        }
        var outcome = ChunkOutcome(records: records)
        for item in items where handler.isMeaningful(item.json) {
            outcome.dates.append(item.date ?? range.upperBound)
        }
        return outcome
    }

    func syncPerDay(
        _ dataset: Dataset,
        handler: PerDayHandler,
        source: any GarminDataSource,
        start: CalendarDate,
        options: SyncOptions,
        state: inout SyncState,
        onEvent: @escaping @Sendable (SyncEvent) -> Void
    ) async throws -> Int {
        let today = today
        var records = 0
        let incrementalFrom = max(start, (state.newestSynced ?? today).adding(days: -options.overlapDays))
        if incrementalFrom <= today {
            for day in incrementalFrom...today {
                try Task.checkCancellation()
                let outcome = try await fetchDay(dataset, handler: handler, day: day, source: source)
                records += outcome.records
                state.noteData(outcome.dates)
            }
            state.newestSynced = today
            state.oldestSynced = min(state.oldestSynced ?? incrementalFrom, incrementalFrom)
            try await save(state)
        }

        guard options.backfill, !state.backfillDone else {
            return records
        }
        let summaries = try await database.writer.read { try SyncState.load($0, dataset: .dailySummaries) }
        var lower = start
        var emptyLimit: Int? = options.emptySpanDays
        var canFinish = true
        if let floor = summaries.dataFloor {
            lower = max(start, floor)
            if summaries.backfillDone {
                emptyLimit = nil
            }
        }
        if dataset.isPerDayDeviceData {
            canFinish = summaries.backfillDone
            if summaries.dataFloor == nil {
                state.backfillDone = canFinish
                try await save(state)
                return records
            }
        }

        var emptyDays = 0
        var day = (state.oldestSynced ?? today).adding(days: -1)
        var processed = 0
        while day >= lower {
            if let emptyLimit, emptyDays >= emptyLimit {
                canFinish = true
                break
            }
            try Task.checkCancellation()
            if let wanted = handler.wanted {
                let current = day
                if try await !database.writer.read({ try wanted($0, current) }) {
                    state.oldestSynced = day
                    day = day.adding(days: -1)
                    continue
                }
            }
            let outcome = try await fetchDay(dataset, handler: handler, day: day, source: source)
            records += outcome.records
            emptyDays = outcome.dates.isEmpty ? emptyDays + 1 : 0
            state.noteData(outcome.dates)
            state.oldestSynced = day
            processed += 1
            if processed % 10 == 0 {
                try await save(state)
                onEvent(.progress(dataset, detail: "\(day)"))
            }
            day = day.adding(days: -1)
        }
        state.backfillDone = canFinish
        try await save(state)
        return records
    }

    func fetchDay(_ dataset: Dataset, handler: PerDayHandler, day: CalendarDate, source: any GarminDataSource) async throws -> ChunkOutcome {
        let raw = try await handler.fetch(source, day)
        guard !raw.isEmpty else {
            return ChunkOutcome()
        }
        let json = try? JSONValue(data: raw.data)
        let meaningful = json.map(handler.isMeaningful) ?? false
        let records = try await database.writer.write { db -> Int in
            if handler.keepsEarlierData, !meaningful,
               let stored = try Data.fetchOne(db, sql: "SELECT body FROM raw_payload WHERE dataset = ? AND key = ?", arguments: [dataset.rawValue, day.description]),
               let earlier = try? JSONValue(data: stored), handler.isMeaningful(earlier) {
                return 0
            }
            try db.storeRaw(dataset: dataset.rawValue, key: day.description, date: day.description, status: raw.status, body: raw.data, fetchedAt: raw.fetchedAt)
            guard let json else { return 0 }
            return try handler.normalize(db, day, json)
        }
        var outcome = ChunkOutcome(records: records)
        if meaningful {
            outcome.dates = [day]
        }
        return outcome
    }

    func syncActivities(
        source: any GarminDataSource,
        start: CalendarDate,
        options: SyncOptions,
        state: inout SyncState,
        onEvent: @escaping @Sendable (SyncEvent) -> Void
    ) async throws -> Int {
        let today = today
        var records = 0
        let incrementalFrom = max(start, (state.newestSynced ?? today).adding(days: -options.overlapDays))
        if incrementalFrom <= today {
            let outcome = try await syncActivityWindow(incrementalFrom...today, source: source, options: options, onEvent: onEvent)
            records += outcome.records
            state.noteData(outcome.dates)
            state.newestSynced = today
            state.oldestSynced = min(state.oldestSynced ?? incrementalFrom, incrementalFrom)
            try await save(state)
        }
        guard options.backfill, !state.backfillDone else {
            return records
        }
        let end = (state.oldestSynced ?? today).adding(days: -1)
        if end >= start {
            let outcome = try await syncActivityWindow(start...end, source: source, options: options, onEvent: onEvent)
            records += outcome.records
            state.noteData(outcome.dates)
            state.oldestSynced = start
        }
        state.backfillDone = true
        try await save(state)
        return records
    }

    func syncActivityWindow(
        _ window: ClosedRange<CalendarDate>,
        source: any GarminDataSource,
        options: SyncOptions,
        onEvent: @escaping @Sendable (SyncEvent) -> Void
    ) async throws -> ChunkOutcome {
        var outcome = ChunkOutcome()
        var offset = 0
        let pageSize = max(1, options.activityPageSize)
        while true {
            try Task.checkCancellation()
            let query = ActivitySearchQuery(start: offset, limit: pageSize, startDate: window.lowerBound, endDate: window.upperBound, sortOrder: "asc")
            let raw = try await source.fetch(.searchActivities(query))
            let items = raw.isEmpty ? [] : (try JSONValue(data: raw.data).arrayValue ?? [])
            for (position, item) in items.enumerated() {
                guard let id = item["activityId"]?.intValue else {
                    continue
                }
                let date = item.string("startTimeLocal").flatMap { CalendarDate(String($0.prefix(10))) }
                let body = try item.data()
                let summary = decodeModel(SummarizedActivityDTO.self, from: item)
                let (changed, hasDetail, hasFile, count) = try await database.writer.write { db -> (Bool, Bool, Bool, Int) in
                    let changed = try db.storeRaw(dataset: Dataset.activities.rawValue, key: String(id), date: date?.description, status: raw.status, body: body, fetchedAt: raw.fetchedAt)
                    let count = try summary.map { try Normalize.activity(db, $0) } ?? 0
                    let hasDetail = try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM raw_payload WHERE dataset = 'activity_details' AND key = ?)", arguments: [String(id)]) ?? false
                    let hasFile = try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM activity_file WHERE activity_id = ?) OR EXISTS(SELECT 1 FROM raw_payload WHERE dataset = 'activity_file_missing' AND key = ?)", arguments: [id, String(id)]) ?? false
                    return (changed, hasDetail, hasFile, count)
                }
                outcome.records += count
                if let date {
                    outcome.dates.append(date)
                }
                if changed || !hasDetail {
                    outcome.records += try await fetchActivityDetails(id: id, source: source, onEvent: onEvent)
                }
                if options.downloadActivityFiles, settings.downloadActivityFiles, changed || !hasFile {
                    try await downloadActivityFile(id: id, source: source, onEvent: onEvent)
                }
                if (offset + position + 1) % 10 == 0 {
                    onEvent(.progress(.activities, detail: "\(offset + position + 1) activities"))
                }
            }
            if items.count < pageSize {
                break
            }
            offset += items.count
        }
        return outcome
    }

    func fetchActivityDetails(id: Int, source: any GarminDataSource, onEvent: @escaping @Sendable (SyncEvent) -> Void) async throws -> Int {
        var records = 0
        do {
            let detail = try await source.fetch(.activity(id: id))
            let workouts = try await source.fetch(.activityWorkouts(id: id))
            records = try await database.writer.write { db -> Int in
                if !detail.isEmpty {
                    try db.storeRaw(dataset: "activity_details", key: String(id), date: nil, status: detail.status, body: detail.data, fetchedAt: detail.fetchedAt)
                }
                guard !workouts.isEmpty else { return 0 }
                try db.storeRaw(dataset: "activity_workouts", key: String(id), date: nil, status: workouts.status, body: workouts.data, fetchedAt: workouts.fetchedAt)
                guard let json = try? JSONValue(data: workouts.data) else { return 0 }
                return try Normalize.workouts(db, activityId: id, json)
            }
        } catch let error as GarminAPIError where !Self.isFatal(error) {
            onEvent(.warning(.activities, message: "Activity \(id) details: \(describe(error))"))
        }
        return records
    }

    func downloadActivityFile(id: Int, source: any GarminDataSource, onEvent: @escaping @Sendable (SyncEvent) -> Void) async throws {
        do {
            let raw = try await source.fetch(.activityFile(id: id))
            guard !raw.data.isEmpty else {
                try await markFileMissing(id: id, status: raw.status, body: nil)
                return
            }
            try files.write(raw.data, id: id)
            let now = clock()
            try await database.writer.write { db in
                try db.upsert("activity_file", [
                    ("activity_id", id),
                    ("path", files.url(id).lastPathComponent),
                    ("bytes", raw.data.count),
                    ("sha256", sha256Hex(raw.data)),
                    ("downloaded_at", Timestamp.iso(now)),
                ], conflict: ["activity_id"])
            }
        } catch GarminAPIError.http(let status, let body) where status == 404 {
            try await markFileMissing(id: id, status: status, body: body)
        } catch let error as GarminAPIError where !Self.isFatal(error) {
            onEvent(.warning(.activities, message: "Activity \(id) file: \(describe(error))"))
        }
    }

    func markFileMissing(id: Int, status: Int, body: String?) async throws {
        let message = Data((body ?? "").utf8)
        let now = clock()
        try await database.writer.write { db in
            _ = try db.storeRaw(dataset: "activity_file_missing", key: String(id), date: nil, status: status, body: message, fetchedAt: now)
        }
    }
}
