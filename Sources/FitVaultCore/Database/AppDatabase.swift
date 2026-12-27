import CryptoKit
import Foundation
import GarminPersonalAPI
import GRDB

public final class AppDatabase: Sendable {
    public let writer: any DatabaseWriter

    public init(_ writer: any DatabaseWriter) throws {
        self.writer = writer
        try Migrations.migrator.migrate(writer)
    }

    public static func open(at url: URL) throws -> AppDatabase {
        try open(at: url, key: nil)
    }

    static func open(at url: URL, key: VaultKey?) throws -> AppDatabase {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var configuration = Configuration(key: key)
        configuration.busyMode = .timeout(5)
        configuration.foreignKeysEnabled = true
        let pool = try DatabasePool(path: url.path, configuration: configuration)
        try UpgradeCopy.saveIfNeeded(pool, at: url)
        return try AppDatabase(pool)
    }

    public static func openReadOnly(at url: URL, prepare: (@Sendable (Database) throws -> Void)? = nil) throws -> any DatabaseReader {
        try openReadOnly(at: url, key: nil, prepare: prepare)
    }

    static func openReadOnly(at url: URL, key: VaultKey?, prepare: (@Sendable (Database) throws -> Void)? = nil) throws -> any DatabaseReader {
        var configuration = Configuration(key: key)
        configuration.readonly = true
        configuration.busyMode = .timeout(5)
        configuration.prepareDatabase { db in
            try prepare?(db)
            try db.execute(sql: "PRAGMA query_only = ON")
        }
        return try DatabasePool(path: url.path, configuration: configuration)
    }

    public static func inMemory() throws -> AppDatabase {
        try AppDatabase(DatabaseQueue())
    }

    public var reader: any DatabaseReader {
        writer
    }
}

extension Configuration {
    init(key: VaultKey?, readonly: Bool = false) {
        self.init()
        self.readonly = readonly
        if let passphrase = key?.databasePassphrase {
            prepareDatabase { try $0.usePassphrase(passphrase) }
        }
    }
}

public enum Timestamp {
    public static func iso(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }

    public static func parse(_ text: String?) -> Date? {
        guard let text else {
            return nil
        }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: text)
    }

    public static func gmt(epochMilliseconds: Int?) -> String? {
        guard let epochMilliseconds else {
            return nil
        }
        return iso(Date(epochMilliseconds: Double(epochMilliseconds)))
    }

    public static func local(epochMilliseconds: Int?) -> String? {
        guard let epochMilliseconds else {
            return nil
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return formatter.string(from: Date(epochMilliseconds: Double(epochMilliseconds)))
    }

    public static func garminLocal(_ text: String?) -> String? {
        guard let text, text.count >= 19 else {
            return text
        }
        return String(text.prefix(19)).replacingOccurrences(of: " ", with: "T")
    }
}

typealias Column = (String, (any DatabaseValueConvertible)?)

extension Database {
    func upsert(_ table: String, _ values: [Column], conflict: [String]) throws {
        let columns = values.map(\.0)
        let placeholders = Array(repeating: "?", count: columns.count).joined(separator: ", ")
        let updates = columns.filter { !conflict.contains($0) }.map { "\($0) = excluded.\($0)" }
        let action = updates.isEmpty ? "NOTHING" : "UPDATE SET " + updates.joined(separator: ", ")
        let sql = "INSERT INTO \(table) (\(columns.joined(separator: ", "))) VALUES (\(placeholders)) ON CONFLICT(\(conflict.joined(separator: ", "))) DO \(action)"
        try execute(sql: sql, arguments: StatementArguments(values.map(\.1)))
    }

    @discardableResult
    func storeRaw(dataset: String, key: String, date: String?, status: Int, body: Data, fetchedAt: Date) throws -> Bool {
        let hash = SHA256.hash(data: body).map { String(format: "%02x", $0) }.joined()
        let fetched = Timestamp.iso(fetchedAt)
        let existing = try String.fetchOne(self, sql: "SELECT sha256 FROM raw_payload WHERE dataset = ? AND key = ?", arguments: [dataset, key])
        if existing == hash {
            try execute(sql: "UPDATE raw_payload SET fetched_at = ?, http_status = ? WHERE dataset = ? AND key = ?", arguments: [fetched, status, dataset, key])
            return false
        }
        try execute(
            sql: """
            INSERT INTO raw_payload (dataset, key, date, fetched_at, changed_at, http_status, sha256, body)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(dataset, key) DO UPDATE SET
                date = excluded.date, fetched_at = excluded.fetched_at, changed_at = excluded.changed_at,
                http_status = excluded.http_status, sha256 = excluded.sha256, body = excluded.body
            """,
            arguments: [dataset, key, date, fetched, fetched, status, hash, body]
        )
        return true
    }
}

func sha256Hex(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}
