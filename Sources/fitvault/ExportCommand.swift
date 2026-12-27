import ArgumentParser
import FitVaultCore
import FitVaultMCP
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
        var destination: URL?
        if let out {
            var url = URL(fileURLWithPath: (out as NSString).expandingTildeInPath)
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue {
                url = url.appendingPathComponent(Exporter.fileName(for: format, from: start, to: end))
            }
            destination = url
        }
        let export = AppCommand.Export(format: format, from: start, to: end, destination: destination)
        guard let saved = try await options.run(.export(export)) else {
            return
        }
        let file = try Self.move(saved.url, to: destination ?? saved.url)
        let size = CommandText.size(saved.bytes)
        print("\(format.title): \(file.path) (\(size), \(saved.items) \(saved.items == 1 ? "item" : "items"))")
    }

    static func move(_ file: URL, to target: URL) throws -> URL {
        guard file.standardizedFileURL != target.standardizedFileURL else {
            return target
        }
        let manager = FileManager.default
        try manager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        if manager.fileExists(atPath: target.path) {
            try manager.removeItem(at: target)
        }
        try manager.moveItem(at: file, to: target)
        try? manager.removeItem(at: file.deletingLastPathComponent())
        return target
    }

    static func date(_ text: String) throws -> CalendarDate {
        guard let date = CalendarDate(text) else {
            throw ValidationError("'\(text)' is not a date like 2026-01-31.")
        }
        return date
    }
}
