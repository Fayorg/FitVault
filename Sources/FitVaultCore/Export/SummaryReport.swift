import Foundation
import GarminPersonalAPI
import GRDB

extension Exporter {
    func exportSummary(to end: CalendarDate, url: URL) async throws -> Int {
        let markdown = try await summaryMarkdown(endingOn: end)
        try Data(markdown.utf8).write(to: url, options: .atomic)
        return 1
    }

    public func summaryMarkdown(endingOn end: CalendarDate, weeks: Int = 12, days: Int = 14) async throws -> String {
        let generated = Timestamp.iso(clock())
        return try await database.writer.read { db in
            var out = "# FitVault summary\n\n"
            out += "Generated \(generated), covering the \(weeks) weeks up to \(end). Units: kg, kcal, hours, bpm, ms (HRV).\n\n"

            let profile = try Row.fetchAll(db, sql: "SELECT key, value FROM profile WHERE key NOT IN ('locale', 'time_zone', 'hydration_unit') ORDER BY key")
            let goals = try Row.fetchAll(db, sql: "SELECT kind, target, target_date, notes FROM goal WHERE active = 1 ORDER BY id")
            if !profile.isEmpty || !goals.isEmpty {
                out += "## Profile and goals\n\n"
                for row in profile {
                    let key: String = row["key"]
                    let value: String = row["value"] ?? ""
                    out += "- \(key.replacingOccurrences(of: "_", with: " ")): \(value)\n"
                }
                for row in goals {
                    let kind: String = row["kind"]
                    let target: String = row["target"] ?? ""
                    var line = "- Goal (\(kind.replacingOccurrences(of: "_", with: " "))): \(target)"
                    if let date: String = row["target_date"] {
                        line += " by \(date)"
                    }
                    if let notes: String = row["notes"] {
                        line += ". \(notes)"
                    }
                    out += line + "\n"
                }
                out += "\n"
            }

            let firstWeek = end.adding(days: -7 * (weeks - 1)).description
            let weekly = try Row.fetchAll(db, sql: VaultQueries.weeks, arguments: [firstWeek, end.description])
            out += "## Weekly\n\n"
            out += Self.markdownTable(
                ["Week of", "Weight", "Change", "kcal in", "Protein g", "kcal out", "Steps", "Resting HR", "Sleep h", "Sleep score", "HRV", "Sessions", "Strength"],
                weekly.map { row in
                    [
                        Self.cell(row["week_start"]),
                        Self.cell(row["avg_weight_kg"], 1),
                        Self.signed(row["weight_change_kg"]),
                        Self.cell(row["avg_kcal_in"], 0),
                        Self.cell(row["avg_protein_g"], 0),
                        Self.cell(row["avg_kcal_out"], 0),
                        Self.cell(row["avg_steps"], 0),
                        Self.cell(row["avg_resting_hr"], 0),
                        Self.cell(row["avg_sleep_h"], 1),
                        Self.cell(row["avg_sleep_score"], 0),
                        Self.cell(row["avg_hrv_ms"], 0),
                        Self.cell(row["sessions"]),
                        Self.cell(row["strength_sessions"]),
                    ]
                }
            )

            let daily = try Row.fetchAll(db, sql: VaultQueries.dailyMetrics, arguments: [end.adding(days: -(days - 1)).description, end.description])
            out += "\n## Last \(days) days\n\n"
            out += Self.markdownTable(
                ["Date", "Weight", "7d avg", "kcal in", "Protein g", "kcal out", "Steps", "Resting HR", "Sleep h", "Sleep score", "HRV", "Training"],
                daily.map { row in
                    var training = Self.cell(row["activities"])
                    if let minutes: Double = row["training_min"] {
                        training += " (\(Int(minutes.rounded())) min)"
                    }
                    return [
                        Self.cell(row["date"]),
                        Self.cell(row["weight_kg"], 1),
                        Self.cell(row["weight_avg7_kg"], 1),
                        Self.cell(row["kcal_in"], 0),
                        Self.cell(row["protein_g"], 0),
                        Self.cell(row["kcal_out"], 0),
                        Self.cell(row["steps"], 0),
                        Self.cell(row["resting_hr"], 0),
                        Self.cell(row["sleep_h"], 1),
                        Self.cell(row["sleep_score"], 0),
                        Self.cell(row["hrv_ms"], 0),
                        training,
                    ]
                }
            )

            let lifts = try Row.fetchAll(db, sql: """
                SELECT exercise, MAX(weight_kg) AS best_kg, ROUND(MAX(weight_kg * (1 + reps / 30.0)), 1) AS e1rm_kg, MAX(date) AS last_date
                FROM strength_log WHERE date BETWEEN ? AND ? GROUP BY exercise ORDER BY exercise
                """, arguments: [firstWeek, end.description])
            if !lifts.isEmpty {
                out += "\n## Lifts\n\n"
                out += Self.markdownTable(
                    ["Exercise", "Best kg", "Est. 1RM kg", "Last trained"],
                    lifts.map { [Self.cell($0["exercise"]), Self.cell($0["best_kg"], 1), Self.cell($0["e1rm_kg"], 1), Self.cell($0["last_date"])] }
                )
            }
            return out
        }
    }

    static func markdownTable(_ header: [String], _ rows: [[String]]) -> String {
        guard !rows.isEmpty else {
            return "No data.\n"
        }
        var out = "| " + header.joined(separator: " | ") + " |\n"
        out += "|" + header.map { _ in " --- " }.joined(separator: "|") + "|\n"
        for row in rows {
            out += "| " + row.map { $0.replacingOccurrences(of: "|", with: "/") }.joined(separator: " | ") + " |\n"
        }
        return out
    }

    static func cell(_ value: DatabaseValue, _ decimals: Int? = nil) -> String {
        switch value.storage {
        case .null, .blob:
            return ""
        case .string(let text):
            return text
        case .int64(let number):
            return String(number)
        case .double(let number):
            guard let decimals else {
                return number.rounded() == number ? String(Int64(number)) : String(format: "%.2f", number)
            }
            return String(format: "%.\(decimals)f", number)
        }
    }

    static func signed(_ value: DatabaseValue) -> String {
        guard case .double(let number) = value.storage else {
            return cell(value, 1)
        }
        return String(format: "%+.1f", number)
    }
}
