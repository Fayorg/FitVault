import ArgumentParser
import FitVaultCore
import FitVaultMCP
import Foundation

struct SyncCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "sync",
        abstract: "Download new Garmin data and continue the history backfill."
    )

    @OptionGroup var options: VaultOptions

    @Flag(name: .customLong("no-backfill"), help: "Only fetch recent days; do not continue the history backfill.")
    var noBackfill = false

    @Option(name: .customLong("dataset"), help: "Only sync these datasets (repeatable).")
    var datasets: [String] = []

    @Flag(name: .customLong("no-files"), help: "Do not download activity FIT files.")
    var noFiles = false

    @Flag(name: .customLong("refresh-reference"), help: "Refresh profile, zones and other reference data now.")
    var refreshReference = false

    @Flag(name: .shortAndLong, help: "Only print the final summary.")
    var quiet = false

    func run() async throws {
        if !options.isLocked, try options.vault.loadSettings().historyStart == nil {
            guard Console.isInteractive else {
                throw ValidationError("History is not set yet. Run 'fitvault setup --history 1y|3y|all|YYYY-MM-DD' first.")
            }
            let selection = try HistorySelection.ask()
            try await options.vault.applyHistory(selection.choice, customStart: selection.customStart)
        }
        let chosen = try datasets.map { name in
            guard let dataset = Dataset(rawValue: name) else {
                let known = Dataset.allCases.map(\.rawValue).joined(separator: ", ")
                throw ValidationError("Unknown dataset '\(name)'. Known datasets: \(known)")
            }
            return dataset
        }
        let sync = AppCommand.Sync(
            backfill: !noBackfill,
            datasets: chosen.isEmpty ? nil : Set(chosen),
            downloadsFiles: !noFiles,
            refreshesReference: refreshReference
        )
        try await options.run(.sync(sync), quiet: quiet)
    }
}
