import ArgumentParser
import FitVaultCore
import FitVaultMCP
import Foundation

struct RestoreCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "restore",
        abstract: "Bring back a backup. The current data is saved first, so it can be undone."
    )

    @OptionGroup var options: VaultOptions

    @Argument(help: "Backup file. Without it, the newest backup of the place is used.")
    var file: String?

    @Option(help: "Place to restore from (name or id). Default: This Mac.")
    var from: String = BackupPlace.thisMacID

    @Option(help: "Use the newest backup made on or before this day (YYYY-MM-DD).")
    var at: String?

    @Flag(name: .customLong("keep-newer"), inversion: .prefixedNo, help: "Keep meals, notes, plans and sets you logged after the backup.")
    var keepNewer = true

    @Flag(name: .customLong("with-settings"), help: "Also restore FitVault's settings.")
    var withSettings = false

    @Flag(name: .customLong("recovery-words"), help: "Open the backup with the recovery words.")
    var useWords = false

    @Flag(name: .customLong("undo"), help: "Go back to the data from before the last restore.")
    var undo = false

    @Flag(name: .customLong("yes"), help: "Don't ask before restoring.")
    var yes = false

    func run() async throws {
        let vault = try options.readableVault(inApp: "Settings > Backups")
        let manager = RestoreManager(vault: vault)
        let database = try? vault.openDatabase()
        if undo {
            guard let info = manager.undoInfo() else {
                throw BackupError.nothingToUndo
            }
            guard yes || Console.confirm("Undo the restore of \(CommandText.date(info.restoredAt))?") else {
                throw ExitCode(1)
            }
            report(try await manager.undo(database: database, onEvent: progress))
            return
        }
        let origin = try await origin(vault)
        let backup = try await open(origin, manager: manager)
        defer { backup.discard() }
        let preview = try await manager.preview(backup, database: database)
        describe(preview)
        guard yes || Console.confirm("Restore this backup?") else {
            print("Nothing was changed.")
            throw ExitCode(1)
        }
        let restoreOptions = RestoreOptions(keepsNewerEntries: keepNewer, restoresSettings: withSettings)
        report(try await manager.restore(backup, from: origin, options: restoreOptions, database: database, onEvent: progress))
    }

    func origin(_ vault: Vault) async throws -> RestoreOrigin {
        if let file {
            return .file(URL(fileURLWithPath: (file as NSString).expandingTildeInPath))
        }
        let places = BackupPlaces(vault: vault)
        let place = try places.find(from)
        var backups = try await places.backups(in: place)
        if let at {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd"
            guard let day = formatter.date(from: at), let end = Calendar.current.date(byAdding: .day, value: 1, to: day) else {
                throw ValidationError("Use a date like 2026-12-01 for --at.")
            }
            backups = backups.filter { $0.date < end }
        }
        guard let newest = backups.first else {
            throw ValidationError("There's no such backup in \(place.name).")
        }
        return .place(place, newest)
    }

    func open(_ origin: RestoreOrigin, manager: RestoreManager) async throws -> OpenedBackup {
        do {
            return try await manager.open(origin)
        } catch BackupError.locked(let header) {
            guard useWords || header.hasPassword else {
                throw ValidationError("This backup opens only with your 12 recovery words. Add --recovery-words.")
            }
            guard let text = Console.secret(useWords ? "Recovery words: " : "Password: "), !text.isEmpty else {
                throw BackupError.wrongPassphrase
            }
            return try await manager.open(origin, unlock: useWords ? .words(RecoveryWords.split(text)) : .passphrase(text))
        }
    }

    func describe(_ preview: RestorePreview) {
        print("Backup of \(CommandText.date(preview.date)), \(CommandText.encryption(preview.isEncrypted)). It is complete and readable.")
        if let first = preview.firstDay, let last = preview.lastDay {
            print("  History: \(first) to \(last)")
        }
        print("  Activities: \(preview.activities.formatted()), \(preview.activityFiles.formatted()) with original files")
        if !preview.logs.isEmpty {
            print("  Your logs: \(preview.logs.map(\.text).joined(separator: ", "))")
        }
        if preview.newerCount > 0 {
            print("Logged after this backup: \(preview.newerEntries.map(\.text).joined(separator: ", ")). \(keepNewer ? "They are kept." : "They are lost.")")
        }
    }

    var progress: @Sendable (RestoreEvent) -> Void {
        { event in
            switch event {
            case .waitingForSync: print("Waiting for the sync to finish…")
            case .savingCurrentState: print("Saving your current data…")
            case .restoring: print("Restoring…")
            case .copyingFiles: break
            }
        }
    }

    func report(_ result: RestoreResult) {
        print("Done.")
        if result.keptEntries > 0 {
            print("Newer entries kept: \(result.keptEntries).")
        }
        if result.restoredFiles > 0 {
            print("Activity files restored: \(result.restoredFiles).")
        }
        if result.missingFiles > 0 {
            print("Activity files that download again with the next sync: \(result.missingFiles).")
        }
        if let folder = result.damagedVault {
            print("The old vault couldn't be opened. It was moved to \(folder.path).")
        }
        if result.canUndo {
            print("Run 'fitvault restore --undo' to go back.")
        }
    }
}
