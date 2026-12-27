import FitVaultCore
import Foundation

struct BackupActivity: Equatable {
    var placeID: String?
    var text: String
    var fraction: Double?
}

extension AppModel {
    var lastBackupAt: Date? {
        settings.backupPlaces.compactMap { backupState[$0.id].lastSuccessAt }.max()
    }

    var restoreUndo: RestoreUndo? {
        backupState.undo.flatMap { $0.isAvailable() ? $0 : nil }
    }

    func refreshBackups() {
        backupState = BackupState.load(vault.paths)
        backupNotices = settings.historyStart == nil ? [] : BackupPlanner.notices(settings, state: backupState, now: Date())
    }

    func backUpIfDue() async {
        guard !isLocked, !needsOnboarding, !syncing, !backingUp, !restoringBackup, lockStep == nil else {
            return
        }
        reloadSettings()
        refreshBackups()
        let due = BackupPlanner.due(settings, state: backupState, now: Date()).map(\.id)
        if !due.isEmpty {
            await runBackup(due, automatic: true)
        }
        announceBackupNotices(quietly: false)
    }

    func backUp(_ places: [String]? = nil) async {
        guard !backingUp, !restoringBackup, lockStep == nil else {
            return
        }
        reloadSettings()
        backupActivity = BackupActivity(text: "Preparing…")
        await runBackup(places, automatic: false)
        announceBackupNotices(quietly: true)
    }

    private func runBackup(_ places: [String]?, automatic: Bool) async {
        guard let database else {
            backupActivity = nil
            return
        }
        backingUp = true
        backupMessage = nil
        let runner = BackupRunner(vault: vault, database: database)
        do {
            _ = try await runner.run(places, automatic: automatic) { event in
                Task { @MainActor in
                    self.handle(event)
                }
            }
        } catch BackupError.busy where automatic {
        } catch {
            backupMessage = error.localizedDescription
        }
        backingUp = false
        backupActivity = nil
        reloadSettings()
        refreshBackups()
    }

    private func handle(_ event: BackupEvent) {
        guard backingUp else {
            return
        }
        switch event {
        case .connecting(let id):
            if backupActivity != nil {
                backupActivity = BackupActivity(placeID: id, text: "Connecting…")
            }
        case .preparing:
            backupActivity = BackupActivity(placeID: backupActivity?.placeID, text: "Preparing…")
        case .copying(let id, let sent, let total):
            backupActivity = BackupActivity(placeID: id, text: "Copying…", fraction: total > 0 ? Double(sent) / Double(total) : nil)
        case .copyingFiles(let id, let done, let total):
            backupActivity = BackupActivity(placeID: id, text: "Copying activity files, \(done) of \(total)", fraction: Double(done) / Double(max(total, 1)))
        case .checking(let id):
            backupActivity = BackupActivity(placeID: id, text: "Checking…")
        case .finished, .failed:
            refreshBackups()
        }
    }

    private func announceBackupNotices(quietly: Bool) {
        refreshBackups()
        let notices = backupNotices
        if !quietly {
            for notice in BackupPlanner.unannounced(notices, state: backupState) {
                notify(notice.title, body: notice.message)
            }
        }
        var announced = backupState
        BackupPlanner.announced(notices, in: &announced)
        guard announced != backupState else {
            return
        }
        backupState = (try? BackupState.update(vault.paths) { BackupPlanner.announced(notices, in: &$0) }) ?? announced
    }

    func placeSaved(_ place: BackupPlace, previous: BackupPlace?) async {
        reloadSettings()
        refreshBackups()
        if place.encrypted, settings.backupEncryption != nil, previous.map({ !$0.encrypted }) ?? true, let database {
            let runner = BackupRunner(vault: vault, database: database)
            if (try? await runner.hasReadableBackups(in: place)) == true {
                readableBackupsPlace = place
                return
            }
        }
        if previous == nil, place.schedule != .manual, !needsOnboarding {
            await backUp([place.id])
        }
    }

    func encryptReadableBackups(in place: BackupPlace) async {
        guard let database, !backingUp, !restoringBackup else {
            return
        }
        backingUp = true
        backupMessage = nil
        backupActivity = BackupActivity(placeID: place.id, text: "Encrypting older backups…")
        do {
            _ = try await BackupRunner(vault: vault, database: database).encryptReadableBackups(in: place.id) { done, total in
                Task { @MainActor in
                    if self.backingUp {
                        self.backupActivity = BackupActivity(placeID: place.id, text: "Encrypting older backups…", fraction: Double(done) / Double(max(total, 1)))
                    }
                }
            }
        } catch {
            backupMessage = "The older backups in \(place.name) couldn't be encrypted: \(error.localizedDescription)"
        }
        backingUp = false
        backupActivity = nil
        refreshBackups()
    }

    func removePlace(_ place: BackupPlace) {
        do {
            try BackupPlaces(vault: vault).remove(place.id)
        } catch {
            backupMessage = error.localizedDescription
        }
        reloadSettings()
        refreshBackups()
    }

    func acceptSmallerVault() {
        try? BackupPlaces(vault: vault).acceptSmallerVault()
        refreshBackups()
    }

    func restored() async {
        reloadSettings()
        if database == nil {
            database = try? vault.openDatabase()
            if database != nil {
                lastError = nil
            }
        }
        lastSyncAt = nil
        await refreshKeySource()
        await refresh()
        restoringBackup = false
        await tick()
    }

    func undoRestore() async {
        guard !restoringBackup, !backingUp else {
            return
        }
        restoringBackup = true
        backupMessage = nil
        backupActivity = BackupActivity(text: "Undoing the restore…")
        do {
            _ = try await RestoreManager(vault: vault).undo(database: database)
        } catch {
            backupMessage = "The restore couldn't be undone: \(error.localizedDescription)"
        }
        backupActivity = nil
        await restored()
    }
}

enum BackupText {
    static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    static func short(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let time = date.formatted(date: .omitted, time: .shortened)
        if calendar.isDate(date, inSameDayAs: now) {
            return "Today \(time)"
        }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        if days == 1 {
            return "Yesterday \(time)"
        }
        if (2..<7).contains(days) {
            return "\(date.formatted(.dateTime.weekday(.abbreviated))) \(time)"
        }
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        return sameYear ? date.formatted(.dateTime.day().month(.abbreviated)) : date.formatted(.dateTime.day().month(.abbreviated).year())
    }

    static func day(_ date: Date) -> String {
        date.formatted(.dateTime.day().month(.abbreviated))
    }

    static func list(_ names: [String]) -> String {
        names.formatted(.list(type: .and))
    }
}
