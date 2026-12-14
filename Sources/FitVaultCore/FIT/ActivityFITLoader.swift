import Foundation
import GarminFIT
import GRDB

public enum ActivityFITError: Error, Sendable, Equatable, CustomStringConvertible {
    case unknownActivity(Int)
    case noOriginalFile(Int)
    case downloadsOff(Int)
    case notDownloaded(Int)
    case missingOnDisk(Int)
    case unreadable(Int, String)

    public var description: String {
        switch self {
        case .unknownActivity(let id):
            return "No activity with id \(id)."
        case .noOriginalFile:
            return "Garmin has no original file for this activity (manual entries have none)."
        case .downloadsOff:
            return "Downloading original activity files is off in FitVault Settings > General."
        case .notDownloaded:
            return "The original file hasn't been downloaded yet. It arrives with the next sync, or use Sync now in the FitVault menu."
        case .missingOnDisk:
            return "The original file is missing from the FitVault activities folder. Restore it from a backup."
        case .unreadable(_, let reason):
            return "The original file could not be read: \(reason)"
        }
    }
}

public struct ActivityInfo: Sendable, Hashable {
    public let id: Int
    public let name: String?
    public let typeKey: String?
    public let date: String?
    public let startLocal: String?
}

public struct LoadedActivityFIT: Sendable {
    public let activity: ActivityInfo
    public let file: FITFile
    public let fileName: String
}

public struct ActivityFITLoader: Sendable {
    public let reader: any DatabaseReader
    public let activities: URL
    public let settings: @Sendable () -> Settings

    public init(reader: any DatabaseReader, activities: URL, settings: @escaping @Sendable () -> Settings) {
        self.reader = reader
        self.activities = activities
        self.settings = settings
    }

    public func storedActivityIDs() async throws -> [Int] {
        try await reader.read { db in
            try Int.fetchAll(db, sql: "SELECT activity_id FROM activity_file ORDER BY activity_id")
        }
    }

    public func load(id: Int) async throws -> LoadedActivityFIT {
        let (info, path, marked) = try await reader.read { db -> (ActivityInfo?, String?, Bool) in
            let info = try Row.fetchOne(db, sql: "SELECT id, name, type_key, date, start_local FROM activity WHERE id = ?", arguments: [id]).map { row in
                ActivityInfo(id: row["id"], name: row["name"], typeKey: row["type_key"], date: row["date"], startLocal: row["start_local"])
            }
            let path = try String.fetchOne(db, sql: "SELECT path FROM activity_file WHERE activity_id = ?", arguments: [id])
            let marked = try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM raw_payload WHERE dataset = 'activity_file_missing' AND key = ?)", arguments: [String(id)]) ?? false
            return (info, path, marked)
        }
        guard let info else {
            throw ActivityFITError.unknownActivity(id)
        }
        guard let path else {
            if marked {
                throw ActivityFITError.noOriginalFile(id)
            }
            if !settings().downloadActivityFiles {
                throw ActivityFITError.downloadsOff(id)
            }
            throw ActivityFITError.notDownloaded(id)
        }
        let name = URL(fileURLWithPath: path).lastPathComponent
        let url = activities.appendingPathComponent(name)
        guard let data = try? Data(contentsOf: url) else {
            throw ActivityFITError.missingOnDisk(id)
        }
        do {
            return LoadedActivityFIT(activity: info, file: try FITFile(zip: data), fileName: name)
        } catch {
            throw ActivityFITError.unreadable(id, String(describing: error))
        }
    }
}
