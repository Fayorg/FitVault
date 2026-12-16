import Foundation
import GarminConnectWeb
import GarminPersonalAPI
import GRDB

public protocol ArchiveRestoring: Sendable {
    func requestRestore(on date: CalendarDate) async throws -> ConnectWebRestoreStatus
}

extension ConnectWebClient: ArchiveRestoring {}

public struct RestoreSummary: Sendable, Equatable {
    public var requested = 0
    public var restored = 0
    public var unavailable = 0
    public var limitReached = false
    public var problem: String?

    public init(requested: Int = 0, restored: Int = 0, unavailable: Int = 0, limitReached: Bool = false, problem: String? = nil) {
        self.requested = requested
        self.restored = restored
        self.unavailable = unavailable
        self.limitReached = limitReached
        self.problem = problem
    }

    public var isEmpty: Bool {
        requested == 0 && restored == 0 && unavailable == 0 && !limitReached && problem == nil
    }
}

public struct RestoreProgress: Sendable, Equatable {
    public var restored: Int
    public var waiting: Int
    public var remaining: Int
    public var unavailable: Int
    public var pausedUntil: Date?
    public var recentRequests: [Date] = []

    func requests(within now: Date) -> [Date] {
        recentRequests.filter { $0.addingTimeInterval(ArchiveRestore.window) > now }.sorted()
    }

    public func requestsUsed(now: Date) -> Int {
        requests(within: now).count
    }

    public func nextRequestAt(perDay: Int, now: Date) -> Date? {
        let recent = requests(within: now)
        guard perDay > 0, recent.count >= perDay else {
            return nil
        }
        return recent[recent.count - perDay].addingTimeInterval(ArchiveRestore.window)
    }

    public func estimatedFinish(perDay: Int, now: Date, notBefore: Date? = nil) -> Date? {
        guard remaining > 0, perDay > 0 else {
            return nil
        }
        let start = [now, pausedUntil, notBefore].compactMap { $0 }.max() ?? now
        let taken = requests(within: now).suffix(perDay).map { max($0.addingTimeInterval(ArchiveRestore.window), start) }
        let slots = (Array(repeating: start, count: perDay - taken.count) + taken).sorted()
        let last = remaining - 1
        return slots[last % perDay].addingTimeInterval(ArchiveRestore.window * Double(last / perDay))
    }
}

public enum ArchiveRestore {
    static let minimumAgeDays = 30
    static let recheckAfter: TimeInterval = 600
    static let giveUpAfter: TimeInterval = 2 * 86_400
    static let maxAttempts = 3
    static let deniedPause: TimeInterval = 86_400
    static let window: TimeInterval = 86_400

    static let datasets: Set<Dataset> = [.stepsIntraday, .sleepStages]

    static let stepsMissing = """
        SELECT d.date AS day FROM daily_summary d
        WHERE d.steps > 0
          AND EXISTS (SELECT 1 FROM raw_payload r WHERE r.dataset = 'stepsIntraday' AND r.key = d.date)
          AND NOT EXISTS (SELECT 1 FROM steps_interval s WHERE s.date = d.date)
        """

    static let nightMissing = """
        EXISTS (SELECT 1 FROM raw_payload r WHERE r.dataset = 'sleepStages' AND r.key = n.date)
          AND NOT EXISTS (SELECT 1 FROM sleep_stage t WHERE t.date = n.date)
        """

    static func candidates(
        _ db: Database,
        start: CalendarDate,
        today: CalendarDate,
        now: Date,
        limit: Int?,
        datasets: Set<Dataset> = ArchiveRestore.datasets
    ) throws -> [CalendarDate] {
        var parts: [String] = []
        if datasets.contains(.stepsIntraday) {
            parts.append(stepsMissing)
        }
        if datasets.contains(.sleepStages), try db.tableExists("sleep_stage") {
            parts.append("SELECT n.date AS day FROM sleep n WHERE \(nightMissing)")
            parts.append("SELECT date(n.date, '-1 day') AS day FROM sleep n WHERE substr(n.start_local, 1, 10) < n.date AND \(nightMissing)")
        }
        guard !parts.isEmpty else {
            return []
        }
        var sql = """
            SELECT needed.day FROM (\(parts.joined(separator: " UNION "))) AS needed
            WHERE needed.day BETWEEN ? AND ?
              AND NOT EXISTS (
                SELECT 1 FROM connect_web_restore c WHERE c.date = needed.day
                AND (c.status IN ('requested', 'restored', 'unavailable') OR (c.status = 'denied' AND c.requested_at > ?))
              )
            ORDER BY needed.day DESC
            """
        var arguments: StatementArguments = [start.description, today.adding(days: -minimumAgeDays).description, Timestamp.iso(now.addingTimeInterval(-deniedPause))]
        if let limit {
            sql += " LIMIT ?"
            arguments += [limit]
        }
        return try String.fetchAll(db, sql: sql, arguments: arguments).compactMap { CalendarDate($0) }
    }

    static func missing(_ db: Database, restoredDay day: CalendarDate, today: CalendarDate, datasets: Set<Dataset>) throws -> [(Dataset, CalendarDate)] {
        var fetches: [(Dataset, CalendarDate)] = []
        if datasets.contains(.stepsIntraday) {
            let lacking = try Bool.fetchOne(db, sql: """
                SELECT EXISTS(SELECT 1 FROM daily_summary d WHERE d.date = ? AND d.steps > 0)
                   AND NOT EXISTS(SELECT 1 FROM steps_interval s WHERE s.date = ?)
                """, arguments: [day.description, day.description]) ?? false
            if lacking {
                fetches.append((.stepsIntraday, day))
            }
        }
        if datasets.contains(.sleepStages), try db.tableExists("sleep_stage") {
            for night in [day, day.adding(days: 1)] where night <= today {
                let lacking = try Bool.fetchOne(db, sql: """
                    SELECT EXISTS(SELECT 1 FROM sleep n WHERE n.date = ?)
                       AND NOT EXISTS(SELECT 1 FROM sleep_stage t WHERE t.date = ?)
                    """, arguments: [night.description, night.description]) ?? false
                if lacking {
                    fetches.append((.sleepStages, night))
                }
            }
        }
        return fetches
    }

    static func requestsInLastDay(_ db: Database, now: Date) throws -> Int {
        try Int.fetchOne(
            db,
            sql: "SELECT COUNT(*) FROM connect_web_restore WHERE requested_at > ?",
            arguments: [Timestamp.iso(now.addingTimeInterval(-window))]
        ) ?? 0
    }

    static func pausedUntil(_ db: Database, now: Date) throws -> Date? {
        let last = try String.fetchOne(db, sql: "SELECT MAX(requested_at) FROM connect_web_restore WHERE status = 'denied'")
        guard let deniedAt = last.flatMap(Timestamp.parse) else {
            return nil
        }
        let until = deniedAt.addingTimeInterval(deniedPause)
        return until > now ? until : nil
    }

    public static func progress(_ db: Database, start: CalendarDate, today: CalendarDate, now: Date = Date()) throws -> RestoreProgress {
        guard try db.tableExists("connect_web_restore") else {
            return RestoreProgress(restored: 0, waiting: 0, remaining: 0, unavailable: 0, pausedUntil: nil)
        }
        let counts = try Dictionary(
            Row.fetchAll(db, sql: "SELECT status, COUNT(*) AS n FROM connect_web_restore GROUP BY status").map { row -> (String, Int) in
                (row["status"], row["n"])
            },
            uniquingKeysWith: +
        )
        return RestoreProgress(
            restored: counts["restored"] ?? 0,
            waiting: counts["requested"] ?? 0,
            remaining: try candidates(db, start: start, today: today, now: now.addingTimeInterval(deniedPause), limit: nil).count,
            unavailable: counts["unavailable"] ?? 0,
            pausedUntil: try pausedUntil(db, now: now),
            recentRequests: try String.fetchAll(
                db,
                sql: "SELECT requested_at FROM connect_web_restore WHERE requested_at > ? ORDER BY requested_at",
                arguments: [Timestamp.iso(now.addingTimeInterval(-window))]
            ).compactMap(Timestamp.parse)
        )
    }

    static func record(_ db: Database, _ day: CalendarDate, status: String, garminStatus: String?, requestedAt: Date?, checkedAt: Date?, countAttempt: Bool) throws {
        try db.execute(
            sql: """
                INSERT INTO connect_web_restore (date, status, attempts, requested_at, checked_at, garmin_status)
                VALUES (?, ?, ?, ?, ?, ?)
                ON CONFLICT(date) DO UPDATE SET
                    status = excluded.status,
                    attempts = connect_web_restore.attempts + excluded.attempts,
                    requested_at = COALESCE(excluded.requested_at, connect_web_restore.requested_at),
                    checked_at = COALESCE(excluded.checked_at, connect_web_restore.checked_at),
                    garmin_status = COALESCE(excluded.garmin_status, connect_web_restore.garmin_status)
                """,
            arguments: [day.description, status, countAttempt ? 1 : 0, requestedAt.map(Timestamp.iso), checkedAt.map(Timestamp.iso), garminStatus]
        )
    }
}

extension SyncEngine {
    func restoreArchived(
        source: CountingSource,
        restorer: any ArchiveRestoring,
        start: CalendarDate,
        datasets: Set<Dataset>,
        onEvent: @escaping @Sendable (SyncEvent) -> Void
    ) async throws -> RestoreSummary {
        var summary = RestoreSummary()
        let datasets = datasets.intersection(ArchiveRestore.datasets)
        guard let shown = Self.restoreEventDataset(datasets) else {
            return summary
        }
        let now = clock()
        let today = today
        try await recheckRestores(olderThan: now.addingTimeInterval(-ArchiveRestore.recheckAfter), now: now, datasets: datasets, source: source, summary: &summary, onEvent: onEvent)

        let budget = try await database.writer.read { db -> Int? in
            if try ArchiveRestore.pausedUntil(db, now: now) != nil {
                return nil
            }
            return settings.connectWebRestoresPerDay - (try ArchiveRestore.requestsInLastDay(db, now: now))
        }
        guard let budget else {
            summary.limitReached = true
            return summary
        }
        guard budget > 0 else {
            return summary
        }
        let candidates = try await database.writer.read { db in
            try ArchiveRestore.candidates(db, start: start, today: today, now: now, limit: budget, datasets: datasets)
        }
        if !candidates.isEmpty {
            onEvent(.progress(shown, detail: "Asking Garmin to restore \(candidates.count) archived days"))
        }
        for day in candidates {
            try Task.checkCancellation()
            source.counter.withValue { $0 += 1 }
            let reply = try await restorer.requestRestore(on: day)
            let at = clock()
            let status: String
            switch reply {
            case .submitted, .complete:
                status = "requested"
                summary.requested += 1
            case .noFiles:
                status = "unavailable"
                summary.unavailable += 1
            case .denied:
                status = "denied"
                summary.limitReached = true
            case .other(let value):
                status = "pending"
                summary.problem = "Garmin answered the restore request with \"\(value)\"."
            }
            try await database.writer.write { db in
                try ArchiveRestore.record(db, day, status: status, garminStatus: reply.garminValue, requestedAt: at, checkedAt: nil, countAttempt: true)
            }
            if status == "denied" || status == "pending" {
                break
            }
        }
        if summary.requested > 0 {
            if restoreSettle > 0 {
                try await Task.sleep(for: .seconds(restoreSettle))
            }
            try await recheckRestores(olderThan: clock(), now: clock(), datasets: datasets, source: source, summary: &summary, onEvent: onEvent)
        }
        return summary
    }

    static func restoreEventDataset(_ datasets: Set<Dataset>) -> Dataset? {
        [Dataset.stepsIntraday, .sleepStages].first(where: datasets.contains)
    }

    func recheckRestores(
        olderThan cutoff: Date,
        now: Date,
        datasets: Set<Dataset>,
        source: CountingSource,
        summary: inout RestoreSummary,
        onEvent: @escaping @Sendable (SyncEvent) -> Void
    ) async throws {
        let due = try await database.writer.read { db in
            try Row.fetchAll(
                db,
                sql: "SELECT date, requested_at, attempts FROM connect_web_restore WHERE status = 'requested' AND requested_at <= ? ORDER BY date DESC",
                arguments: [Timestamp.iso(cutoff)]
            ).compactMap { row -> (CalendarDate, Date, Int)? in
                guard let day = CalendarDate(row["date"] as String), let requested = Timestamp.parse(row["requested_at"]) else {
                    return nil
                }
                return (day, requested, row["attempts"] ?? 0)
            }
        }
        guard !due.isEmpty, let shown = Self.restoreEventDataset(datasets) else {
            return
        }
        onEvent(.progress(shown, detail: "Downloading \(due.count) restored days"))
        let today = today
        var found: [Dataset: [CalendarDate]] = [:]
        for (day, requestedAt, attempts) in due {
            try Task.checkCancellation()
            let fetches = try await database.writer.read { db in
                try ArchiveRestore.missing(db, restoredDay: day, today: today, datasets: datasets)
            }
            var cameBack = fetches.isEmpty
            for (dataset, date) in fetches {
                guard let handler = Handlers.perDay(dataset) else {
                    continue
                }
                let outcome = try await fetchDay(dataset, handler: handler, day: date, source: source)
                if !outcome.dates.isEmpty {
                    cameBack = true
                    found[dataset, default: []].append(contentsOf: outcome.dates)
                }
            }
            let status: String
            if cameBack {
                status = "restored"
                summary.restored += 1
            } else if now.timeIntervalSince(requestedAt) >= ArchiveRestore.giveUpAfter {
                status = attempts >= ArchiveRestore.maxAttempts ? "unavailable" : "pending"
            } else {
                status = "requested"
            }
            try await database.writer.write { db in
                try ArchiveRestore.record(db, day, status: status, garminStatus: nil, requestedAt: nil, checkedAt: now, countAttempt: false)
            }
        }
        for (dataset, dates) in found {
            var state = try await database.writer.read { try SyncState.load($0, dataset: dataset) }
            state.noteData(dates)
            try await save(state)
        }
    }
}
