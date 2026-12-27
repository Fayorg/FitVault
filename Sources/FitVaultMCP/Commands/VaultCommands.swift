import FitVaultCore
import Foundation
import GarminPersonalAPI

public struct VaultCommands: Sendable {
    public typealias Printer = @Sendable (CommandOutput) -> Void

    static let handover = ".handover-"

    let vault: Vault
    let keyResolver: APIKeyResolver
    let handsOver: Bool
    let print: Printer

    public init(vault: Vault, keyResolver: APIKeyResolver? = nil, print: @escaping Printer) {
        self.init(vault: vault, keyResolver: keyResolver, handsOver: false, print: print)
    }

    init(vault: Vault, keyResolver: APIKeyResolver? = nil, handsOver: Bool, print: @escaping Printer) {
        self.vault = vault
        self.keyResolver = keyResolver ?? vault.keyResolver()
        self.handsOver = handsOver
        self.print = print
    }

    public func run(_ command: AppCommand) async throws -> Int32 {
        switch command {
        case .status: return try await status()
        case .sync(let options): return try await sync(options)
        case .backUp(let places): return try await backUp(places)
        case .backups(let place): return try await backups(place)
        case .backupPlaces: return try backupPlaces()
        case .export(let options): return try await export(options)
        case .fit(let options): return try await fit(options)
        }
    }

    private func line(_ text: String) {
        print(.line(text))
    }

    private func status() async throws -> Int32 {
        let settings = try vault.loadSettings()
        line("Vault: \(vault.paths.root.path)")
        if vault.lock.isOn {
            line("Lock: on")
        }
        guard let start = settings.historyStart else {
            line("History: not chosen yet (run 'fitvault setup')")
            return 0
        }
        guard FileManager.default.fileExists(atPath: vault.paths.database.path) else {
            line("Database: not created yet")
            return 0
        }
        let size = (try? FileManager.default.attributesOfItem(atPath: vault.paths.database.path)[.size] as? Int) ?? 0
        line("Database: \(vault.paths.database.path) (\(CommandText.size(Int64(size))))")
        let database = try vault.openDatabase()
        let status = try await database.writer.read { try VaultStatus.load($0) }
        line("History: \(StatusText.history(settings, start: start))")
        if let dataStart = status.dataStart {
            line("Data from: \(dataStart)" + (status.historyComplete(settings) ? "" : " (still downloading history)"))
        }
        if let run = status.lastRun {
            line("Last run: \(run.startedAt) \(run.mode), \(run.requests) requests, \(run.records) records, \(run.outcome ?? "running")")
        }
        if settings.connectWebEnabled {
            let state = await ConnectWebAccount(vault: vault).state(settings: settings)
            line("Garmin Connect web (unofficial): \(ConnectText.summary(state))")
        } else {
            line("Garmin Connect web (unofficial): off")
        }
        line("")
        StatusText.table(status, settings: settings).forEach(line)
        return 0
    }

    private func sync(_ options: AppCommand.Sync) async throws -> Int32 {
        let settings = try vault.loadSettings()
        guard settings.historyStart != nil else {
            throw CommandError("History is not set yet. Run 'fitvault setup --history 1y|3y|all|YYYY-MM-DD' first.")
        }
        let database = try vault.openDatabase()
        let sources = await vault.makeSources(settings: settings, keyResolver: keyResolver)
        let engine = vault.makeEngine(database: database, sources: sources, settings: settings)
        let syncOptions = SyncOptions(
            backfill: options.backfill,
            datasets: options.datasets,
            downloadActivityFiles: options.downloadsFiles,
            forceReference: options.refreshesReference
        )
        let print = print
        let report = try await engine.run(syncOptions) { event in
            if let text = SyncText.progress(event) {
                print(.progress(text))
            }
        }
        SyncText.summary(report).forEach(line)
        if report.aborted != nil {
            return 2
        }
        let missed = report.skipped.keys.contains { options.datasets?.contains($0) == true }
        return report.failures.isEmpty && !missed ? 0 : 1
    }

    private func backUp(_ names: [String]) async throws -> Int32 {
        let places = BackupPlaces(vault: vault)
        let chosen = try names.map { try places.find($0).id }
        let runner = BackupRunner(vault: vault, database: try vault.openDatabase())
        let report = try await runner.run(chosen.isEmpty ? nil : chosen)
        for outcome in report.outcomes {
            line("\(outcome.place.name): \(outcome.name) (\(CommandText.size(outcome.bytes))), activity files copied: \(outcome.uploadedFiles), old backups removed: \(outcome.removed)")
            if outcome.checked {
                line("  Checked: downloaded and opened again without problems.")
            }
            if outcome.heldBack {
                line("  This backup holds far less data than the one before. Older backups are kept until you run 'fitvault backup test --accept-smaller'.")
            }
        }
        let all = Dictionary(uniqueKeysWithValues: try vault.loadSettings().backupPlaces.map { ($0.id, $0.name) })
        for (id, problem) in report.problems.sorted(by: { $0.key < $1.key }) {
            print(.problem("\(all[id] ?? id): \(problem.message)"))
        }
        return report.problems.isEmpty ? 0 : 1
    }

    private func backups(_ name: String) async throws -> Int32 {
        let places = BackupPlaces(vault: vault)
        let place = try places.find(name)
        let backups = try await places.backups(in: place)
        if backups.isEmpty {
            line("No backups in \(place.name) yet.")
        }
        for backup in backups {
            let source = backup.mac.map { "  from \($0)" } ?? ""
            line("\(CommandText.date(backup.date))  \(CommandText.size(backup.bytes))  \(CommandText.encryption(backup.isEncrypted))  \(backup.name)\(source)")
        }
        return 0
    }

    private func backupPlaces() throws -> Int32 {
        let state = BackupState.load(vault.paths)
        for place in try vault.loadSettings().backupPlaces {
            let current = state[place.id]
            let last = current.lastSuccessAt.map { "last backup \(CommandText.date($0))" } ?? "no backup yet"
            let kind = place.kind == .thisMac ? "" : "\(place.kind.title), "
            line("\(place.name) (\(place.id)): \(kind)\(place.schedule.title.lowercased()), \(CommandText.encryption(place.encrypted)), \(last)")
            if let problem = current.problem {
                line("  \(problem.message)")
            }
        }
        return 0
    }

    private func export(_ options: AppCommand.Export) async throws -> Int32 {
        let exporter = vault.exporter(try vault.openDatabase())
        var destination = options.destination
        if handsOver, let wanted = destination {
            removeForgottenHandovers()
            destination = vault.paths.exports
                .appendingPathComponent(Self.handover + UUID().uuidString, isDirectory: true)
                .appendingPathComponent(wanted.lastPathComponent)
        }
        let result = try await exporter.export(options.format, from: options.from, to: options.to, destination: destination)
        print(.exported(result.url, bytes: result.bytes, items: result.items))
        return 0
    }

    private func removeForgottenHandovers() {
        let manager = FileManager.default
        let folders = (try? manager.contentsOfDirectory(at: vault.paths.exports, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for folder in folders where folder.lastPathComponent.hasPrefix(Self.handover) {
            let changed = try? folder.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            if let changed, changed.timeIntervalSinceNow < -3600 {
                try? manager.removeItem(at: folder)
            }
        }
    }

    private func fit(_ options: AppCommand.Fit) async throws -> Int32 {
        let vault = vault
        let loader = ActivityFITLoader(reader: try vault.openReadOnlyDatabase(), activities: vault.activityFiles) {
            (try? vault.loadSettings()) ?? Settings()
        }
        let loaded: LoadedActivityFIT
        do {
            loaded = try await loader.load(id: options.id)
        } catch let error as ActivityFITError {
            throw CommandError(error.description)
        }
        let output: JSONValue
        if options.showsMessages {
            output = ActivityFITReport.messages(loaded, includeLocation: options.includesLocation)
        } else {
            output = ActivityFITReport.build(loaded, options: ActivityFITOptions(
                sections: options.sections.isEmpty ? Set(ActivityFITOptions.Section.allCases) : options.sections,
                maxPoints: options.maxPoints,
                from: options.from,
                to: options.to,
                fields: options.fields,
                includeLocation: options.includesLocation,
                byteBudget: .max
            ))
        }
        line(String(decoding: try output.data(prettyPrinted: true), as: UTF8.self))
        return 0
    }
}
