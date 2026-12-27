import FitVaultCore
import Foundation
import GarminPersonalAPI
import GRDB
import MCP

struct QueryCopy: Sendable {
    let sql: String
    let range: DayRange
    let readings: [QueryTables.Reading]
    let database: DatabaseQueue

    init(sql: String, range: DayRange) throws {
        var configuration = Configuration()
        configuration.prepareDatabase { try $0.execute(sql: "PRAGMA temp_store = MEMORY") }
        database = try DatabaseQueue(configuration: configuration)
        try database.write { db in
            for table in QueryTables.all {
                try db.execute(sql: "CREATE TABLE \(table.name) (\(table.columns.joined(separator: ", ")))")
            }
        }
        readings = try database.read { db in
            do {
                let statement = try db.makeStatement(sql: sql)
                guard statement.isReadonly else {
                    throw ToolError("Only SELECT queries are allowed.")
                }
                guard let readings = QueryTables.readings(of: statement) else {
                    throw ToolError("FitVault can't tell which data this query reads. Write it in a simpler way.")
                }
                return readings.filter { QueryTables.byName[$0.table] != nil }
            } catch let error as DatabaseError {
                throw ToolError("\(error.message ?? "This query doesn't work"). describe_schema lists the tables and columns.")
            }
        }
        self.sql = sql
        self.range = readings.contains { $0.table == "v_week" } ? DayRange(first: range.first.monday, last: range.last) : range
    }

    func needs(showsLocation: Bool) -> [DataNeed] {
        QueryTables.kinds(of: readings).map { kind in
            DataNeed(kind, kind.isDated ? .days(range) : .undated, showsLocation: showsLocation && (kind == .activityDetails || readsNames))
        }
    }

    private var readsNames: Bool {
        readings.contains { reading in
            guard let names = LocationPrivacy.columns[reading.table] else {
                return false
            }
            return reading.columns.map { !$0.isDisjoint(with: names) } ?? true
        }
    }

    func run(on reader: any DatabaseReader, today: CalendarDate, showsLocation: Bool, limit: Int) async throws -> Value {
        try await reader.read { vault in
            try database.write { db in
                for reading in readings {
                    try fill(db, reading, from: vault, today: today, showsLocation: showsLocation)
                }
            }
        }
        return try await database.read { try Output.table($0, sql, limit: limit) }
    }

    private func fill(_ db: Database, _ reading: QueryTables.Reading, from vault: Database, today: CalendarDate, showsLocation: Bool) throws {
        guard let table = QueryTables.byName[reading.table] else {
            return
        }
        let read = table.columnNames.filter { reading.columns?.contains($0) ?? true }
        let columns = read.isEmpty ? table.columnNames : read
        let places = showsLocation ? [] : LocationPrivacy.columns[table.name] ?? []
        let insert = try db.makeStatement(sql: "INSERT INTO \(table.name) (\(columns.joined(separator: ", "))) VALUES (\(columns.map { _ in "?" }.joined(separator: ", ")))")
        let rows = try Row.fetchCursor(
            vault,
            sql: "SELECT \(columns.map { places.contains($0) ? "NULL" : $0 }.joined(separator: ", ")) FROM \(table.source)" + (table.filter.map { " WHERE \($0)" } ?? ""),
            arguments: ["from": range.from, "to": range.to, "today": today.description]
        )
        let body = showsLocation ? nil : columns.firstIndex(of: "body")
        while let row = try rows.next() {
            var values = Array(row.databaseValues)
            if let body, let text = String.fromDatabaseValue(values[body]) {
                values[body] = LocationPrivacy.withoutPlaces(text).databaseValue
            }
            try insert.execute(arguments: StatementArguments(values))
        }
    }
}
