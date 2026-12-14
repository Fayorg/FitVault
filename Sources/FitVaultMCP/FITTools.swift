import FitVaultCore
import Foundation
import GarminPersonalAPI
import MCP

extension VaultTools {
    func activityFIT(_ arguments: Arguments) async throws -> Value {
        guard let id = try arguments.int("id") else {
            throw ToolError("'id' is required.")
        }
        guard let activities else {
            throw ToolError("Activity files are not available in this FitVault setup.")
        }
        var sections = Set<ActivityFITOptions.Section>()
        for name in try arguments.strings("sections") {
            guard let section = ActivityFITOptions.Section(rawValue: name.lowercased()) else {
                let names = ActivityFITOptions.Section.allCases.map(\.rawValue).joined(separator: ", ")
                throw ToolError("Unknown section '\(name)'. Use: \(names).")
            }
            sections.insert(section)
        }
        let points = try arguments.int("max_points") ?? ActivityFITOptions.defaultPoints
        guard points >= 0 else {
            throw ToolError("'max_points' must be 0 or more.")
        }
        let from = try arguments.double("from_s")
        let to = try arguments.double("to_s")
        if let from, let to, from > to {
            throw ToolError("'from_s' must be before 'to_s'.")
        }
        let settings = settings()
        let options = ActivityFITOptions(
            sections: sections.isEmpty ? Set(ActivityFITOptions.Section.allCases) : sections,
            maxPoints: points,
            from: from,
            to: to,
            fields: try arguments.strings("fields"),
            includeLocation: settings.shareLocationWithAI
        )
        let loader = ActivityFITLoader(reader: reader, activities: activities, settings: { settings })
        return try await withTimeout(10) {
            do {
                let loaded = try await loader.load(id: id)
                return Value(json: ActivityFITReport.build(loaded, options: options))
            } catch let error as ActivityFITError {
                throw ToolError(error.description)
            }
        }
    }
}

extension Value {
    init(json: JSONValue) {
        switch json {
        case .null:
            self = .null
        case .bool(let flag):
            self = .bool(flag)
        case .number(let number):
            if number.rounded() == number, abs(number) < 9e15 {
                self = .int(Int(number))
            } else {
                self = .double(number)
            }
        case .string(let text):
            self = .string(text)
        case .array(let items):
            self = .array(items.map(Value.init(json:)))
        case .object(let object):
            self = .object(object.mapValues(Value.init(json:)))
        }
    }
}
