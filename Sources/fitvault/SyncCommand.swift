import ArgumentParser
import FitVaultCore
import Foundation
import GarminPersonalAPI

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
        let vault = options.vault
        var settings = try vault.loadSettings()
        if settings.historyStart == nil {
            guard Console.isInteractive else {
                throw ValidationError("History is not set yet. Run 'fitvault setup --history 1y|3y|all|YYYY-MM-DD' first.")
            }
            let selection = try HistorySelection.ask()
            settings = try await vault.applyHistory(selection.choice, customStart: selection.customStart)
        }

        var selected: Set<Dataset>?
        if !datasets.isEmpty {
            var set = Set<Dataset>()
            for name in datasets {
                guard let dataset = Dataset(rawValue: name) else {
                    let known = Dataset.allCases.map(\.rawValue).joined(separator: ", ")
                    throw ValidationError("Unknown dataset '\(name)'. Known datasets: \(known)")
                }
                set.insert(dataset)
            }
            selected = set
        }

        let database = try vault.openDatabase()
        let sources = await vault.makeSources(settings: settings, keyResolver: options.keyResolver)
        let engine = vault.makeEngine(database: database, sources: sources, settings: settings)
        let syncOptions = SyncOptions(
            backfill: !noBackfill,
            datasets: selected,
            downloadActivityFiles: !noFiles,
            forceReference: refreshReference
        )
        let quiet = quiet
        let report = try await engine.run(syncOptions) { event in
            if !quiet {
                SyncPrinter.print(event)
            }
        }
        SyncPrinter.summary(report)
        if report.aborted != nil {
            throw ExitCode(2)
        }
        if !report.failures.isEmpty || report.skipped.keys.contains(where: { selected?.contains($0) == true }) {
            throw ExitCode(1)
        }
    }
}

enum SyncPrinter {
    static func time() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter.string(from: Date())
    }

    static func print(_ event: SyncEvent) {
        switch event {
        case .started(let mode, let datasets):
            Console.error("\(time()) \(mode == .backfill ? "Backfill" : "Sync") of \(datasets.count) datasets")
        case .datasetStarted(let dataset):
            Console.error("\(time()) \(dataset.title)…")
        case .progress(let dataset, let detail):
            Console.error("\(time())   \(dataset.rawValue): \(detail)")
        case .datasetFinished(let dataset, let records, let requests):
            let result = dataset.isRawOnly ? "kept as raw JSON" : "\(records) records"
            Console.error("\(time())   \(dataset.rawValue) done: \(result), \(requests) requests")
        case .datasetFailed(let dataset, let message):
            Console.error("\(time())   \(dataset.rawValue) FAILED: \(message)")
        case .datasetSkipped(let dataset, let reason):
            Console.error("\(time())   \(dataset.rawValue) skipped: \(reason)")
        case .warning(let dataset, let message):
            Console.error("\(time())   \(dataset.rawValue) warning: \(message)")
        case .finished:
            break
        }
    }

    static func summary(_ report: SyncReport) {
        let seconds = Int(report.finishedAt.timeIntervalSince(report.startedAt))
        Swift.print("\(report.mode == .backfill ? "Backfill" : "Sync") finished in \(seconds / 60)m \(seconds % 60)s: \(report.requests) requests, \(report.records) records.")
        for (dataset, message) in report.failures.sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
            Swift.print("  \(dataset.rawValue): \(message)")
        }
        if let restore = report.restore, let line = ConnectText.restoreSummary(restore) {
            Swift.print(line)
        }
        for (source, message) in report.sourceErrors.sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
            Swift.print("\(source.title) stopped: \(message)")
        }
        let skipped = report.skipped.filter { report.aborted == nil || $0.key.source != .personalAPI }
        for reason in Set(skipped.values).sorted() {
            let names = skipped.filter { $0.value == reason }.keys.map(\.rawValue).sorted().joined(separator: ", ")
            Swift.print("Skipped \(names): \(reason)")
        }
        if let aborted = report.aborted {
            Swift.print("Stopped early: \(aborted)")
        }
    }
}
