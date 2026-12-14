import FitVaultCore
import Foundation
import GRDB

public final class LocationSharing: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Bool

    public init(_ value: Bool = false) {
        self.value = value
    }

    public var isOn: Bool {
        get {
            lock.lock()
            defer { lock.unlock() }
            return value
        }
        set {
            lock.lock()
            value = newValue
            lock.unlock()
        }
    }
}

public enum LocationPrivacy {
    static let datasets = ["activities", "activity_details"]
    static let keys = ["startLatitude", "startLongitude", "endLatitude", "endLongitude"]
    static let paths = keys.flatMap { ["$.\($0)", "$.summaryDTO.\($0)"] }
    static let blocked = try! NSRegularExpression(pattern: #"(\bmain\b|"main"|`main`|\[main\])\s*\.|\bsqlite_dbpage\b"#, options: [.caseInsensitive])

    public static func install(_ db: Database, sharing: LocationSharing) throws {
        db.add(function: DatabaseFunction("fitvault_share_location", argumentCount: 0, pure: false) { _ in
            sharing.isOn
        })
        let datasetList = datasets.map { "'\($0)'" }.joined(separator: ", ")
        let pathList = paths.map { "'\($0)'" }.joined(separator: ", ")
        try db.execute(sql: """
            CREATE TEMP VIEW IF NOT EXISTS raw_payload AS
            SELECT dataset, key, date, fetched_at, changed_at, http_status, sha256,
                CASE
                    WHEN dataset NOT IN (\(datasetList)) OR fitvault_share_location() THEN body
                    WHEN json_valid(CAST(body AS TEXT)) THEN json_remove(CAST(body AS TEXT), \(pathList))
                    ELSE NULL
                END AS body
            FROM main.raw_payload
            """)
    }

    static func check(_ sql: String, sharing: Bool) throws {
        guard !sharing else {
            return
        }
        let range = NSRange(sql.startIndex..., in: sql)
        if blocked.firstMatch(in: sql, range: range) != nil {
            throw ToolError("Sharing GPS locations with AI apps is off in FitVault Settings, so queries can't read main.raw_payload or sqlite_dbpage directly. Use raw_payload without a schema name.")
        }
    }
}
