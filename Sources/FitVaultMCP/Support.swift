import FitVaultCore
import Foundation
import GarminPersonalAPI
import GRDB
import MCP

struct ToolError: Error {
    let message: String

    init(_ message: String) {
        self.message = message
    }
}

public struct ToolAnswer: Codable, Sendable, Equatable {
    public let text: String
    public let isError: Bool

    public static func failure(_ text: String) -> ToolAnswer {
        ToolAnswer(text: text, isError: true)
    }

    static func catching(_ body: () async throws -> String) async -> ToolAnswer {
        do {
            return ToolAnswer(text: try await body(), isError: false)
        } catch let error as ToolError {
            return failure(error.message)
        } catch let error as DatabaseError {
            return failure("SQLite error: \(error.message ?? error.description)")
        } catch let error as MCPError {
            return failure(error.errorDescription ?? "\(error)")
        } catch {
            return failure("Error: \(error.localizedDescription)")
        }
    }

    var result: CallTool.Result {
        CallTool.Result(content: [.text(text: text, annotations: nil, _meta: nil)], isError: isError)
    }
}

struct Arguments {
    let values: [String: Value]

    init(_ values: [String: Value]?) {
        self.values = values ?? [:]
    }

    func string(_ key: String) -> String? {
        switch values[key] {
        case .string(let text):
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        case .int(let number):
            return String(number)
        case .double(let number):
            return String(number)
        default:
            return nil
        }
    }

    func requiredString(_ key: String) throws -> String {
        guard let value = string(key) else {
            throw ToolError("'\(key)' is required.")
        }
        return value
    }

    func double(_ key: String) throws -> Double? {
        switch values[key] {
        case nil, .null:
            return nil
        case .int(let number):
            return Double(number)
        case .double(let number):
            return number
        case .string(let text):
            let trimmed = text.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                return nil
            }
            guard let number = Double(trimmed.replacingOccurrences(of: ",", with: ".")) else {
                throw ToolError("'\(key)' must be a number.")
            }
            return number
        default:
            throw ToolError("'\(key)' must be a number.")
        }
    }

    func int(_ key: String) throws -> Int? {
        guard let number = try double(key) else {
            return nil
        }
        guard number.rounded() == number, abs(number) < 1e15 else {
            throw ToolError("'\(key)' must be a whole number.")
        }
        return Int(number)
    }

    func bool(_ key: String) -> Bool? {
        switch values[key] {
        case .bool(let flag):
            return flag
        case .string(let text):
            return ["true", "yes", "1"].contains(text.lowercased()) ? true : (["false", "no", "0"].contains(text.lowercased()) ? false : nil)
        case .int(let number):
            return number != 0
        default:
            return nil
        }
    }

    func list(_ key: String) throws -> [Arguments] {
        guard let value = values[key], !value.isNull else {
            return []
        }
        guard case .array(let items) = value else {
            throw ToolError("'\(key)' must be a list.")
        }
        return try items.map { item in
            guard case .object(let object) = item else {
                throw ToolError("Every item in '\(key)' must be an object.")
            }
            return Arguments(object)
        }
    }

    func strings(_ key: String) throws -> [String] {
        switch values[key] {
        case nil, .null:
            return []
        case .string(let text):
            return text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        case .array(let items):
            return try items.map { item in
                guard case .string(let text) = item else {
                    throw ToolError("Every item in '\(key)' must be a string.")
                }
                return text.trimmingCharacters(in: .whitespaces)
            }.filter { !$0.isEmpty }
        default:
            throw ToolError("'\(key)' must be a list of strings.")
        }
    }

    func date(_ key: String, today: CalendarDate) throws -> CalendarDate? {
        guard let text = string(key)?.lowercased() else {
            return nil
        }
        switch text {
        case "today":
            return today
        case "yesterday":
            return today.adding(days: -1)
        case "tomorrow":
            return today.adding(days: 1)
        default:
            guard let date = CalendarDate(String(text.prefix(10))) else {
                throw ToolError("'\(key)' must be a date like 2026-01-31.")
            }
            return date
        }
    }
}

enum Schema {
    static func object(_ properties: [String: Value], required: [String] = []) -> Value {
        var schema: [String: Value] = ["type": "object", "properties": .object(properties)]
        if !required.isEmpty {
            schema["required"] = .array(required.map { .string($0) })
        }
        return .object(schema)
    }

    static func string(_ description: String) -> Value {
        ["type": "string", "description": .string(description)]
    }

    static func date(_ description: String) -> Value {
        ["type": "string", "description": .string(description + " (YYYY-MM-DD, or today/yesterday/tomorrow)")]
    }

    static func integer(_ description: String) -> Value {
        ["type": "integer", "description": .string(description)]
    }

    static func number(_ description: String) -> Value {
        ["type": "number", "description": .string(description)]
    }

    static func boolean(_ description: String) -> Value {
        ["type": "boolean", "description": .string(description)]
    }

    static func choice(_ values: [String], _ description: String) -> Value {
        ["type": "string", "enum": .array(values.map { .string($0) }), "description": .string(description)]
    }

    static func list(of items: Value, _ description: String) -> Value {
        ["type": "array", "items": items, "description": .string(description)]
    }
}

enum Output {
    static let longest = 50_000

    static func value(_ databaseValue: DatabaseValue) -> Value {
        switch databaseValue.storage {
        case .null:
            return .null
        case .int64(let number):
            return .int(Int(number))
        case .double(let number):
            return .double((number * 1000).rounded() / 1000)
        case .string(let text):
            return .string(text.utf8.count <= longest ? text : "<\(text.utf8.count) bytes>")
        case .blob(let data):
            if data.count <= longest, let text = String(data: data, encoding: .utf8) {
                return .string(text)
            }
            return .string("<\(data.count) bytes>")
        }
    }

    static func table(_ db: Database, _ sql: String, _ arguments: StatementArguments = [], limit: Int? = nil) throws -> Value {
        let statement = try db.makeStatement(sql: sql)
        let columns = statement.columnNames
        var rows: [Value] = []
        var truncated = false
        let cursor = try Row.fetchCursor(statement, arguments: arguments)
        while let row = try cursor.next() {
            if let limit, rows.count >= limit {
                truncated = true
                break
            }
            rows.append(.array(row.databaseValues.map(value)))
        }
        var result: [String: Value] = [
            "columns": .array(columns.map { .string($0) }),
            "rows": .array(rows),
        ]
        if truncated {
            result["truncated"] = true
        }
        return .object(result)
    }

    static func record(_ db: Database, _ sql: String, _ arguments: StatementArguments = []) throws -> Value {
        guard let row = try Row.fetchOne(db, sql: sql, arguments: arguments) else {
            return .null
        }
        var object: [String: Value] = [:]
        for (column, databaseValue) in row {
            object[column] = value(databaseValue)
        }
        return .object(object)
    }

    static func json(_ value: Value) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(value), let text = String(data: data, encoding: .utf8) else {
            return "null"
        }
        return text
    }
}

extension Value {
    init(_ text: String?) {
        self = text.map { .string($0) } ?? .null
    }

    init(_ number: Int?) {
        self = number.map { .int($0) } ?? .null
    }
}
