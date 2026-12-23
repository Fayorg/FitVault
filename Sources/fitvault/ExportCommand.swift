import ArgumentParser
import FitVaultCore
import Foundation
import GarminPersonalAPI

struct ExportCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "export",
        abstract: "Export the vault as CSV, JSON, raw Garmin JSON, SQLite, FIT files or an AI summary."
    )

    @OptionGroup var options: VaultOptions

    @Option(name: .shortAndLong, help: "csv, json, raw, sqlite, fit or summary.")
    var format: String = "csv"

    @Option(help: "First day to include (YYYY-MM-DD).")
    var from: String?

    @Option(help: "Last day to include (YYYY-MM-DD, default today).")
    var to: String?

    @Option(name: .shortAndLong, help: "Output file or folder (default: the vault's exports folder).")
    var out: String?

    func run() async throws {
        guard let format = ExportFormat(rawValue: format.lowercased()) else {
            throw ValidationError("Unknown format '\(format)'. Use \(ExportFormat.allCases.map(\.rawValue).joined(separator: ", ")).")
        }
        let start = try from.map(Self.date)
        let end = try to.map(Self.date)
        let vault = options.vault
        let database = try vault.openDatabase()
        let exporter = Exporter(database: database, paths: vault.paths)
        var destination: URL?
        if let out {
            var url = URL(fileURLWithPath: (out as NSString).expandingTildeInPath)
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue {
                url = url.appendingPathComponent(exporter.defaultDestination(for: format, from: start, to: end).lastPathComponent)
            }
            destination = url
        }
        let result = try await exporter.export(format, from: start, to: end, destination: destination)
        let size = ByteCountFormatter.string(fromByteCount: result.bytes, countStyle: .file)
        print("\(format.title): \(result.url.path) (\(size), \(result.items) \(result.items == 1 ? "item" : "items"))")
    }

    static func date(_ text: String) throws -> CalendarDate {
        guard let date = CalendarDate(text) else {
            throw ValidationError("'\(text)' is not a date like 2026-01-31.")
        }
        return date
    }
}
