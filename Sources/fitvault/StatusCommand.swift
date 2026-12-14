import ArgumentParser
import FitVaultCore
import Foundation
import GarminPersonalAPI

struct StatusCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "status",
        abstract: "Show what is in the vault and how syncing is going."
    )

    @OptionGroup var options: VaultOptions

    func run() async throws {
        let vault = options.vault
        let settings = try vault.loadSettings()
        print("Vault: \(vault.paths.root.path)")
        guard let start = settings.historyStart else {
            print("History: not chosen yet (run 'fitvault setup')")
            return
        }
        guard FileManager.default.fileExists(atPath: vault.paths.database.path) else {
            print("Database: not created yet")
            return
        }
        let size = (try? FileManager.default.attributesOfItem(atPath: vault.paths.database.path)[.size] as? Int) ?? 0
        print("Database: \(vault.paths.database.path) (\(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)))")
        let database = try vault.openDatabase()
        let status = try await database.writer.read { try VaultStatus.load($0) }
        print("History: \(historyLine(settings, start: start))")
        if let dataStart = status.dataStart {
            print("Data from: \(dataStart)" + (status.historyComplete(settings) ? "" : " (still downloading history)"))
        }
        if let run = status.lastRun {
            print("Last run: \(run.startedAt) \(run.mode), \(run.requests) requests, \(run.records) records, \(run.outcome ?? "running")")
        }
        if settings.connectWebEnabled {
            let state = await ConnectWebAccount(vault: vault).state(settings: settings)
            print("Garmin Connect web (unofficial): \(ConnectText.summary(state))")
        } else {
            print("Garmin Connect web (unofficial): off")
        }
        print("")
        print(pad("Dataset", 22) + pad("Data from", 12) + pad("Up to", 12) + pad("History", 10) + "Last error")
        for dataset in Dataset.allCases {
            let enabled = settings.isEnabled(dataset)
            guard let state = status.states[dataset.rawValue] else {
                let off = dataset.source == .connectWeb && !settings.connectWebEnabled ? "off (Connect web)" : "disabled"
                print(pad(dataset.rawValue, 22) + (enabled ? "never synced" : off))
                continue
            }
            let history = dataset.kind == .reference ? "-" : (state.backfillDone ? "done" : "pending")
            let line = pad(dataset.rawValue, 22)
                + pad(state.dataFloor?.description ?? "-", 12)
                + pad(state.newestSynced?.description ?? "-", 12)
                + pad(history, 10)
                + (state.lastError ?? "")
            print(line)
        }
        print("")
        for table in status.tables {
            print(pad(table.name, 22) + "\(table.rows)")
        }
        print(pad("raw_payload", 22) + "\(status.rawPayloads)")
        print(pad("activity files", 22) + "\(status.activityFiles)")
    }

    func historyLine(_ settings: Settings, start: CalendarDate) -> String {
        switch settings.historyChoice {
        case .everything?:
            return HistoryChoice.everything.title
        case .custom?, nil:
            return "since \(start)"
        case let choice?:
            return "\(choice.title) (since \(start))"
        }
    }

    func pad(_ text: String, _ width: Int) -> String {
        text.count >= width ? text + " " : text + String(repeating: " ", count: width - text.count)
    }
}

struct DatabaseCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "db",
        abstract: "Database helpers.",
        subcommands: [Path.self]
    )

    struct Path: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Print the database file path.")

        @OptionGroup var options: VaultOptions

        func run() async throws {
            print(options.vault.paths.database.path)
        }
    }
}
