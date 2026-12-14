import Foundation
import GarminPersonalAPI
import GRDB

public struct SyncState: Sendable, Hashable {
    public var dataset: String
    public var newestSynced: CalendarDate?
    public var oldestSynced: CalendarDate?
    public var dataFloor: CalendarDate?
    public var backfillDone: Bool
    public var chunkDays: Int?
    public var lastSuccessAt: String?
    public var lastError: String?
    public var lastErrorAt: String?

    public init(dataset: String) {
        self.dataset = dataset
        backfillDone = false
    }

    static func load(_ db: Database, dataset: Dataset) throws -> SyncState {
        guard let row = try Row.fetchOne(db, sql: "SELECT * FROM sync_state WHERE dataset = ?", arguments: [dataset.rawValue]) else {
            return SyncState(dataset: dataset.rawValue)
        }
        return SyncState(row: row)
    }

    public static func all(_ db: Database) throws -> [String: SyncState] {
        var result: [String: SyncState] = [:]
        for row in try Row.fetchAll(db, sql: "SELECT * FROM sync_state") {
            let state = SyncState(row: row)
            result[state.dataset] = state
        }
        return result
    }

    init(row: Row) {
        dataset = row["dataset"]
        newestSynced = (row["newest_synced"] as String?).flatMap { CalendarDate($0) }
        oldestSynced = (row["oldest_synced"] as String?).flatMap { CalendarDate($0) }
        dataFloor = (row["data_floor"] as String?).flatMap { CalendarDate($0) }
        backfillDone = (row["backfill_done"] as Int?) == 1
        chunkDays = row["chunk_days"]
        lastSuccessAt = row["last_success_at"]
        lastError = row["last_error"]
        lastErrorAt = row["last_error_at"]
    }

    func save(_ db: Database, now: Date) throws {
        try db.upsert("sync_state", [
            ("dataset", dataset),
            ("newest_synced", newestSynced?.description),
            ("oldest_synced", oldestSynced?.description),
            ("data_floor", dataFloor?.description),
            ("backfill_done", backfillDone),
            ("chunk_days", chunkDays),
            ("last_success_at", lastSuccessAt),
            ("last_error", lastError),
            ("last_error_at", lastErrorAt),
            ("updated_at", Timestamp.iso(now)),
        ], conflict: ["dataset"])
    }

    mutating func noteData(_ dates: [CalendarDate]) {
        guard let earliest = dates.min() else {
            return
        }
        dataFloor = dataFloor.map { min($0, earliest) } ?? earliest
    }
}

public enum SyncMode: String, Sendable {
    case incremental
    case backfill
}

public enum SyncEvent: Sendable {
    case started(mode: SyncMode, datasets: [Dataset])
    case datasetStarted(Dataset)
    case progress(Dataset, detail: String)
    case datasetFinished(Dataset, records: Int, requests: Int)
    case datasetFailed(Dataset, message: String)
    case datasetSkipped(Dataset, reason: String)
    case warning(Dataset, message: String)
    case finished(SyncReport)
}

public struct SyncReport: Sendable {
    public var mode: SyncMode
    public var startedAt: Date
    public var finishedAt: Date
    public var requests: Int
    public var records: Int
    public var failures: [Dataset: String]
    public var aborted: String?
    public var skipped: [Dataset: String] = [:]
    public var sourceErrors: [DataSourceKind: String] = [:]
    public var restore: RestoreSummary?

    public var succeeded: Bool {
        failures.isEmpty && aborted == nil && sourceErrors.isEmpty
    }
}

public enum SyncError: Error, LocalizedError {
    case historyStartNotSet
    case alreadyRunning
    case lockFailed(String)

    public var errorDescription: String? {
        switch self {
        case .historyStartNotSet:
            return "Choose how much history to download first (fitvault setup)."
        case .alreadyRunning:
            return "Another FitVault sync is already running."
        case .lockFailed(let message):
            return "Could not take the sync lock: \(message)"
        }
    }
}

public final class SyncLock {
    private let descriptor: Int32

    public init(url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let descriptor = open(url.path, O_CREAT | O_RDWR, 0o600)
        guard descriptor >= 0 else {
            throw SyncError.lockFailed(String(cString: strerror(errno)))
        }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            close(descriptor)
            throw SyncError.alreadyRunning
        }
        self.descriptor = descriptor
    }

    deinit {
        flock(descriptor, LOCK_UN)
        close(descriptor)
    }
}
