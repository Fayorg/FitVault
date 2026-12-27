import FitVaultCore
import Foundation
import GarminPersonalAPI
import MCP

extension VaultTools {
    static let usualSections: Set<ActivityFITOptions.Section> = [.summary, .laps, .sets]

    func readActivity(_ arguments: Arguments) async throws -> Value {
        guard let id = try arguments.int("id") else {
            throw ToolError("'id' is required.")
        }
        let settings = settings()
        let options = try fileOptions(arguments, settings)
        var result = try await storedActivity(id, showsLocation: settings.shareLocationWithAI)
        guard let activities else {
            result["recorded"] = "Activity files are not available in this FitVault setup."
            return .object(result)
        }
        let loader = ActivityFITLoader(reader: reader, activities: activities, settings: { settings })
        result["recorded"] = try await withTimeout(10) {
            do {
                return Value(json: ActivityFITReport.build(try await loader.load(id: id), options: options))
            } catch let error as ActivityFITError {
                return .string(error.description)
            }
        }
        return .object(result)
    }

    private func storedActivity(_ id: Int, showsLocation: Bool) async throws -> [String: Value] {
        try await reader.read { db in
            guard var activity = try Output.record(db, "SELECT * FROM activity WHERE id = ?", [id]).objectValue else {
                throw ToolError("No activity with id \(id).")
            }
            if !showsLocation {
                activity["name"] = nil
            }
            return [
                "activity": .object(activity),
                "exercise_sets": try Output.table(db, "SELECT idx, category, sub_category, sets, reps, max_weight_kg, volume_kg, duration_s FROM exercise_set WHERE activity_id = ? ORDER BY idx", [id]),
                "workout_steps": try Output.table(db, "SELECT workout_name, step_idx, name, intensity, exercise_category, exercise_name, exercise_weight_value, weight_display_unit, duration_type, duration_value, target_type, target_value, notes FROM workout_step WHERE activity_id = ? ORDER BY workout_idx, step_idx", [id]),
                "logged_sets": try Output.table(db, "SELECT id, exercise, set_number, reps, weight_kg, rpe, notes FROM strength_log WHERE activity_id = ? ORDER BY exercise, set_number", [id]),
            ]
        }
    }

    func fileOptions(_ arguments: Arguments, _ settings: Settings) throws -> ActivityFITOptions {
        var sections = Set<ActivityFITOptions.Section>()
        for name in try arguments.strings("sections") {
            guard let section = ActivityFITOptions.Section(rawValue: name.lowercased()) else {
                let names = ActivityFITOptions.Section.allCases.map(\.rawValue).joined(separator: ", ")
                throw ToolError("Unknown section '\(name)'. Use: \(names).")
            }
            sections.insert(section)
        }
        let points = try arguments.int("max_points")
        if let points, points < 0 {
            throw ToolError("'max_points' must be 0 or more.")
        }
        let from = try arguments.double("from_s")
        let to = try arguments.double("to_s")
        if let from, let to, from > to {
            throw ToolError("'from_s' must be before 'to_s'.")
        }
        let fields = try arguments.strings("fields")
        if sections.isEmpty {
            sections = Self.usualSections
            if points != nil || from != nil || to != nil || !fields.isEmpty {
                sections.insert(.records)
            }
        }
        return ActivityFITOptions(
            sections: sections,
            maxPoints: points ?? ActivityFITOptions.defaultPoints,
            from: from,
            to: to,
            fields: fields,
            includeLocation: settings.shareLocationWithAI
        )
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
