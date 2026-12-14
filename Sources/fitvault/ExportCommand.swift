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

struct BackupCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "backup",
        abstract: "Snapshot the vault and keep 14 daily and 8 weekly backups.",
        subcommands: [Run.self, List.self, Folder.self],
        defaultSubcommand: Run.self
    )

    struct Run: AsyncParsableCommand {
        static let configuration = CommandConfiguration(commandName: "run", abstract: "Make a backup now.")

        @OptionGroup var options: VaultOptions

        func run() async throws {
            let vault = options.vault
            let settings = try vault.loadSettings()
            let manager = BackupManager(database: try vault.openDatabase(), paths: vault.paths, settings: settings)
            let result = try await manager.backup()
            let size = ByteCountFormatter.string(fromByteCount: result.snapshot.bytes, countStyle: .file)
            print("Backup: \(result.snapshot.url.path) (\(size))")
            print("Activity files copied: \(result.copiedActivityFiles). Old backups removed: \(result.removed.count).")
        }
    }

    struct List: AsyncParsableCommand {
        static let configuration = CommandConfiguration(commandName: "list", abstract: "List backups.")

        @OptionGroup var options: VaultOptions

        func run() async throws {
            let vault = options.vault
            let settings = try vault.loadSettings()
            let manager = BackupManager(database: try vault.openDatabase(), paths: vault.paths, settings: settings)
            print("Folder: \(manager.folder.path)")
            let formatter = DateFormatter()
            formatter.dateStyle = .medium
            formatter.timeStyle = .short
            let snapshots = manager.snapshots()
            if snapshots.isEmpty {
                print("No backups yet.")
            }
            for snapshot in snapshots {
                print("\(formatter.string(from: snapshot.createdAt))  \(ByteCountFormatter.string(fromByteCount: snapshot.bytes, countStyle: .file))  \(snapshot.url.lastPathComponent)")
            }
        }
    }

    struct Folder: AsyncParsableCommand {
        static let configuration = CommandConfiguration(commandName: "folder", abstract: "Show or change the backup folder ('default' resets it).")

        @OptionGroup var options: VaultOptions

        @Argument(help: "New backup folder, e.g. an iCloud Drive or external disk folder.")
        var path: String?

        func run() async throws {
            let vault = options.vault
            var settings = try vault.loadSettings()
            if let path {
                settings.backupFolder = path == "default" ? nil : (path as NSString).expandingTildeInPath
                try vault.save(settings)
            }
            print(BackupManager.folder(for: settings, paths: vault.paths).path)
        }
    }
}
