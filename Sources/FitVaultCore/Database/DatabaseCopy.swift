import Foundation
import GRDB
import SQLCipher

extension Database {
    func copyEverything(to path: String, key: VaultKey?, while holding: TransactionKind = .deferred, then body: (Database, String) throws -> Void) throws {
        let name = "copy"
        try execute(sql: "ATTACH DATABASE ? AS \(name) KEY ?", arguments: [path, key?.databasePassphrase ?? ""])
        do {
            try inTransaction(holding) {
                _ = try Row.fetchAll(self, sql: "SELECT sqlcipher_export('\(name)')")
                try body(self, name)
                return .commit
            }
        } catch {
            try? execute(sql: "DETACH DATABASE \(name)")
            throw error
        }
        try execute(sql: "DETACH DATABASE \(name)")
    }

    func firstDifference(from copy: String) throws -> String? {
        let listing = "SELECT type, name, tbl_name, sql FROM %@.sqlite_master WHERE name NOT LIKE 'sqlite_stat%%' ORDER BY type, name"
        let master = try Row.fetchAll(self, sql: String(format: listing, "main"))
        guard try master == Row.fetchAll(self, sql: String(format: listing, copy)) else {
            return "the structure differs"
        }
        let tables = master.filter { $0["type"] == "table" }.map { $0["name"] as String }
        for table in tables {
            let quoted = table.quotedDatabaseIdentifier
            let old = try Row.fetchCursor(self, sql: "SELECT * FROM main.\(quoted)")
            let new = try Row.fetchCursor(self, sql: "SELECT * FROM \(copy).\(quoted)")
            while let row = try old.next() {
                guard let other = try new.next(), row == other else {
                    return "\(table) differs"
                }
            }
            guard try new.next() == nil else {
                return "\(table) has more rows"
            }
        }
        return nil
    }

    func plainImage() throws -> Data {
        var image: Data?
        let name = "copy"
        try execute(sql: "ATTACH DATABASE ':memory:' AS \(name) KEY ''")
        defer { try? execute(sql: "DETACH DATABASE \(name)") }
        try inTransaction(.deferred) {
            _ = try Row.fetchAll(self, sql: "SELECT sqlcipher_export('\(name)')")
            return .commit
        }
        var size: sqlite3_int64 = 0
        if let bytes = sqlite3_serialize(sqliteConnection, name, &size, 0) {
            image = Data(bytes: bytes, count: Int(size))
            sqlite3_free(bytes)
        }
        guard let image, !image.isEmpty else {
            throw DatabaseError(resultCode: .SQLITE_NOMEM)
        }
        return image
    }
}

extension DatabaseWriter {
    func writeCopy(to url: URL, key: VaultKey?) async throws {
        try await writeWithoutTransaction { db in
            try db.copyEverything(to: url.path, key: key) { _, _ in }
        }
    }
}

extension DatabaseQueue {
    static func inMemory(image: Data) throws -> DatabaseQueue {
        let queue = try DatabaseQueue()
        try queue.writeWithoutTransaction { db in
            var image = image
            if image.count > 20, image[image.startIndex + 18] == 2 {
                image[image.startIndex + 18] = 1
                image[image.startIndex + 19] = 1
            }
            let size = sqlite3_int64(image.count)
            guard let buffer = sqlite3_malloc64(sqlite3_uint64(max(image.count, 1))) else {
                throw DatabaseError(resultCode: .SQLITE_NOMEM)
            }
            image.copyBytes(to: UnsafeMutableRawBufferPointer(start: buffer, count: image.count))
            let flags = UInt32(SQLITE_DESERIALIZE_FREEONCLOSE | SQLITE_DESERIALIZE_RESIZEABLE)
            let status = sqlite3_deserialize(db.sqliteConnection, "main", buffer.assumingMemoryBound(to: UInt8.self), size, size, flags)
            guard status == SQLITE_OK else {
                throw DatabaseError(resultCode: ResultCode(rawValue: status))
            }
            db.clearSchemaCache()
        }
        return queue
    }
}
