import AppKit
import FitVaultCore
import FitVaultLive
import FitVaultMCP
import Foundation
import GarminPersonalAPI
import GRDB
import Network
import Observation
import ServiceManagement
import UserNotifications

struct TodayCard: Equatable {
    var weightAverage: Double?
    var weightChange: Double?
    var weightDate: String?
    var sleepDate: String?
    var sleepHours: Double?
    var sleepScore: Int?
    var sleepStages: [SleepSegment] = []
    var hrvStatus: String?
    var hrvAverage: Int?
    var restingHeartRate: Int?
    var restingHeartRateAverage: Int?
    var kcalIn: Double?
    var proteinGrams: Double?
}

@MainActor
@Observable
final class AppModel {
    let vault: Vault
    var settings: Settings
    var database: AppDatabase?
    var keySource: APIKeySource?
    var syncing = false
    var progress: String?
    private var syncMode: SyncMode?
    var lastSyncAt: Date?
    var lastOutcome: String?
    var lastError: String?
    var backupState = BackupState()
    var backupNotices: [BackupNotice] = []
    var backupActivity: BackupActivity?
    var backupMessage: String?
    var backingUp = false
    var restoringBackup = false
    var readableBackupsPlace: BackupPlace?
    var backupToRestore: URL?
    var today = TodayCard()
    var status: VaultStatus?
    var updateAvailable = false
    var started = false
    var connectWeb: ConnectWebState?
    var connectWebSigningIn = false
    var connectWebMessage: String?
    var connectWebError: String?
    var restoreProgress: RestoreProgress?
    var connectWebETA: TimeInterval?
    var connectWebDataset: Dataset?
    let watch = WatchConnection()
    let ai = AIRequests()
    let door: UnlockDesk
    var lockStep: LockSwitch.Step?

    private var downloadEstimate: DownloadEstimate?
    private var syncTask: Task<Void, Never>?
    private var signInTask: Task<Void, Never>?
    private var schedulerTask: Task<Void, Never>?
    private var pathMonitor: NWPathMonitor?
    private var wasOffline = false
    private var backupCheckTask: Task<Void, Never>?
    private var consecutiveFailures = 0
    private var observers: [NSObjectProtocol] = []

    init(vault: Vault = Vault()) {
        self.vault = vault
        do {
            try LockSwitch.finishPending(vault.paths)
        } catch {
            lastError = "FitVault couldn't finish changing the lock: \(error.localizedDescription)"
        }
        door = UnlockDesk(vault: vault)
        settings = (try? vault.loadSettings()) ?? Settings()
    }

    var isLocked: Bool {
        door.isLocked
    }

    var needsOnboarding: Bool {
        !isLocked && (settings.historyStart == nil || keySource == nil)
    }

    var nextSyncAt: Date? {
        guard let lastSyncAt else {
            return nil
        }
        return lastSyncAt.addingTimeInterval(TimeInterval(settings.syncIntervalHours) * 3600)
    }

    var menuBarSymbol: String? {
        if ai.isAsking {
            return "hand.raised.fill"
        }
        if isLocked {
            return "lock.fill"
        }
        if syncing {
            return "arrow.triangle.2.circlepath"
        }
        if lastError != nil || !backupNotices.isEmpty {
            return "exclamationmark.triangle"
        }
        return nil
    }

    var mcpExecutablePath: String? {
        Bundle.main.url(forAuxiliaryExecutable: "fitvault-mcp")?.path
    }

    var cliExecutablePath: String? {
        Bundle.main.url(forAuxiliaryExecutable: "fitvault-cli")?.path
    }

    func start() async {
        guard !started else {
            return
        }
        started = true
        startAnsweringAI()
        if isLocked {
            await door.unlock()
        } else {
            await openVault()
        }
        observeSystem()
        schedulerTask = Task {
            while !Task.isCancelled {
                await tick()
                try? await Task.sleep(for: .seconds(300))
            }
        }
    }

    func reloadSettings() {
        settings = (try? vault.loadSettings()) ?? settings
        configureWatch()
        ai.desk.permissions = settings.aiPermissions
    }

    func openVault() async {
        reloadSettings()
        if settings.aiAskingSince == nil {
            update { $0.aiAskingSince = Date() }
        }
        do {
            database = try vault.openDatabase()
        } catch {
            lastError = "Could not open the vault: \(error.localizedDescription)"
        }
        await refreshKeySource()
        if vault.lock.isOn {
            await LockSwitch(vault: vault, guards: door.guards).removeReadableSecrets()
        }
        await refresh()
    }

    private func startAnsweringAI() {
        door.opened = { [weak self] in
            await self?.openVault()
        }
        ai.confirm = { [weak self] question in
            await self?.confirmAllow(question) ?? false
        }
        ai.start(vault: vault, door: door) { [weak self] in
            guard let self, restoringBackup || lockStep != nil else {
                return nil
            }
            return restoringBackup ? "FitVault is restoring a backup. Try again in a few minutes." : "FitVault is changing its lock. Try again in a few minutes."
        } save: { [weak self] permissions in
            self?.update { $0.aiPermissions = permissions }
        } finished: { [weak self] in
            await self?.refresh()
        }
    }

    func update(_ change: (inout Settings) -> Void) {
        do {
            settings = try vault.updateSettings(change)
            configureWatch()
            ai.desk.permissions = settings.aiPermissions
        } catch {
            lastError = "Could not save settings: \(error.localizedDescription)"
        }
    }

    func configureWatch() {
        guard settings.watchConnection else {
            watch.configure(nil)
            return
        }
        watch.configure(WatchOptions(
            identifier: settings.watchIdentifier.flatMap(UUID.init(uuidString:)),
            name: settings.watchName,
            pairing: settings.watchPairing,
            schedule: watchSchedule
        ))
    }

    var watchSchedule: WatchSchedule {
        guard settings.watchStaysConnected else {
            return .checkIn(every: max(settings.watchCheckSeconds, WatchSchedule.shortestCheckIn))
        }
        return .stayConnected(pauseEvery: settings.watchPauseMinutes > 0 ? settings.watchPauseMinutes * 60 : nil)
    }

    func useWatch(_ sensor: WatchConnection.Sensor) {
        update {
            $0.watchIdentifier = sensor.id.uuidString
            $0.watchName = sensor.name
        }
    }

    func forgetWatch() {
        update {
            $0.watchIdentifier = nil
            $0.watchName = nil
            $0.watchPairing = false
        }
    }

    func refreshKeySource() async {
        keySource = await vault.keyResolver().resolvedSource()
    }

    func tick() async {
        guard !isLocked, !needsOnboarding, !syncing, !connectWebSigningIn, !restoringBackup, lockStep == nil else {
            return
        }
        let due = nextSyncAt.map { $0 <= Date() } ?? true
        if due {
            sync()
            return
        }
        await backUpIfDue()
        checkKeyExpiry()
        checkConnectWeb()
    }

    private func observeSystem() {
        let center = NSWorkspace.shared.notificationCenter
        observers.append(center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                self.watch.suspend()
            }
        })
        observers.append(center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in
                self.watch.resume()
                try? await Task.sleep(for: .seconds(60))
                await self.tick()
            }
        })
        observers.append(center.addObserver(forName: NSWorkspace.didMountNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in
                self.checkBackupsSoon()
            }
        })
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { path in
            let online = path.status == .satisfied
            Task { @MainActor in
                self.networkChanged(online: online)
            }
        }
        monitor.start(queue: DispatchQueue(label: "ch.eliebaier.fitvault.network"))
        pathMonitor = monitor
    }

    private func networkChanged(online: Bool) {
        if !online {
            wasOffline = true
        } else if wasOffline {
            wasOffline = false
            Task { await tick() }
        } else {
            checkBackupsSoon()
        }
    }

    private func checkBackupsSoon() {
        backupCheckTask?.cancel()
        backupCheckTask = Task {
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled else {
                return
            }
            await backUpIfDue()
        }
    }

    func sync(backfill: Bool = true) {
        guard !syncing, !connectWebSigningIn, !restoringBackup, lockStep == nil, let database else {
            return
        }
        guard settings.historyStart != nil else {
            lastError = "Choose how much history to download first."
            return
        }
        let vault = vault
        let settings = settings
        syncing = true
        progress = "Starting…"
        lastError = nil
        syncTask = Task {
            let sources = await vault.makeSources(settings: settings)
            let engine = vault.makeEngine(database: database, sources: sources, settings: settings)
            let options = SyncOptions(backfill: backfill, downloadActivityFiles: settings.downloadActivityFiles)
            do {
                let report = try await engine.run(options) { event in
                    Task { @MainActor in
                        self.handle(event)
                    }
                }
                await finish(report)
            } catch is CancellationError {
                await finish(message: "Cancelled", failed: false)
            } catch SyncError.alreadyRunning {
                await finish(message: "Another sync is running (probably the command-line tool). FitVault will try again in a few minutes.", failed: false)
            } catch {
                await finish(message: error.localizedDescription, failed: true)
            }
        }
    }

    func cancelSync() {
        syncTask?.cancel()
    }

    private func handle(_ event: SyncEvent) {
        switch event {
        case .started(let mode, _):
            syncMode = mode
            progress = mode == .backfill ? "Downloading your history…" : "Syncing…"
        case .datasetStarted(let dataset):
            progress = syncMode == .backfill ? "Downloading history: \(dataset.title)" : "Syncing \(dataset.title)…"
            connectWebETA = nil
            downloadEstimate = nil
            connectWebDataset = dataset.source == .connectWeb ? dataset : nil
            if syncMode == .backfill, dataset.source == .connectWeb, let start = settings.historyStart,
               let floor = status?.states[Dataset.dailySummaries.rawValue]?.dataFloor {
                downloadEstimate = DownloadEstimate(target: max(start, floor), secondsPerDay: settings.connectWebPace)
            }
        case .progress(let dataset, let detail):
            guard syncMode == .backfill else {
                break
            }
            if dataset == .activities {
                progress = "Downloading history: \(detail)"
            } else if let day = CalendarDate(String(detail.prefix(10))) {
                if dataset.source == .connectWeb {
                    connectWebETA = downloadEstimate?.secondsLeft(after: day, now: Date())
                }
                if let start = status?.dataStart, day < start {
                    progress = "Downloading history: \(dataset.title), checking older dates"
                } else {
                    progress = "Downloading history: \(dataset.title), \(day.startOfDay(in: .current).formatted(.dateTime.month(.wide).year()))"
                }
            }
        default:
            break
        }
    }

    var historySummary: String {
        guard let start = settings.historyStart else {
            return "Not chosen yet."
        }
        let complete = status?.historyComplete(settings) ?? false
        let dataStart = status?.dataStart
        var sentences: [String] = []
        if settings.historyChoice != .everything {
            sentences.append("Keeping data since \(longDate(start)).")
        }
        if !complete {
            sentences.append("Your history is still downloading.")
        } else if let dataStart, settings.historyChoice == .everything || dataStart > start {
            sentences.append("Your Garmin data starts on \(longDate(dataStart)).")
        } else if dataStart == nil {
            sentences.append("No Garmin data found yet.")
        }
        return sentences.joined(separator: " ")
    }

    private func longDate(_ date: CalendarDate) -> String {
        date.startOfDay(in: .current).formatted(date: .long, time: .omitted)
    }

    private func finish(_ report: SyncReport) async {
        syncing = false
        progress = nil
        syncTask = nil
        clearDownloadEstimate()
        lastSyncAt = report.finishedAt
        let failures = report.failures.filter { $0.key.source == .personalAPI }
        let webFailures = report.failures.filter { $0.key.source == .connectWeb }
        if let aborted = report.aborted {
            lastOutcome = "Stopped"
            await recordFailure(aborted)
        } else if !failures.isEmpty {
            let names = failures.keys.map(\.title).sorted().joined(separator: ", ")
            lastOutcome = "Finished with errors"
            await recordFailure("Some data could not be synced: \(names).")
        } else {
            lastOutcome = "Up to date"
            lastError = nil
            consecutiveFailures = 0
        }
        connectWebError = report.sourceErrors[.connectWeb] ?? webFailures.values.sorted().first
        await refresh()
        checkConnectWeb()
        await backUpIfDue()
    }

    private func clearDownloadEstimate() {
        connectWebETA = nil
        connectWebDataset = nil
        downloadEstimate = nil
    }

    private func finish(message: String, failed: Bool) async {
        syncing = false
        progress = nil
        syncTask = nil
        clearDownloadEstimate()
        lastOutcome = message
        if failed {
            lastSyncAt = Date()
            await recordFailure(message)
        }
    }

    private func recordFailure(_ message: String) async {
        lastError = message
        consecutiveFailures += 1
        let lowered = message.lowercased()
        if lowered.contains("api key") || lowered.contains("unauthorized") || lowered.contains("rejected") {
            notify("Garmin rejected the API key", body: "Open FitVault settings to check or replace your Personal API key.")
        } else if consecutiveFailures == 3 {
            notify("FitVault can't sync", body: message)
        }
    }

    func refresh() async {
        guard let database else {
            return
        }
        do {
            let snapshot = try await database.writer.read { db -> (VaultStatus, TodayCard, String?) in
                var card = TodayCard()
                if let row = try Row.fetchOne(db, sql: "SELECT date, avg7_kg, delta_week_kg FROM v_weight_daily ORDER BY date DESC LIMIT 1") {
                    card.weightDate = row["date"]
                    card.weightAverage = row["avg7_kg"]
                    card.weightChange = row["delta_week_kg"]
                }
                if let row = try Row.fetchOne(db, sql: "SELECT date, duration_s, score FROM sleep ORDER BY date DESC LIMIT 1") {
                    card.sleepDate = row["date"]
                    card.sleepHours = (row["duration_s"] as Double?).map { $0 / 3600 }
                    card.sleepScore = row["score"]
                    card.sleepStages = try SleepTimeline.segments(db, night: row["date"])
                }
                if let row = try Row.fetchOne(db, sql: "SELECT status, last_night_avg_ms FROM hrv ORDER BY date DESC LIMIT 1") {
                    card.hrvStatus = row["status"]
                    card.hrvAverage = row["last_night_avg_ms"]
                }
                if let row = try Row.fetchOne(db, sql: "SELECT date, resting_hr FROM daily_summary WHERE resting_hr IS NOT NULL ORDER BY date DESC LIMIT 1") {
                    card.restingHeartRate = row["resting_hr"]
                    let average = try Double.fetchOne(db, sql: "SELECT AVG(resting_hr) FROM daily_summary WHERE date BETWEEN date(?, '-6 days') AND ?", arguments: [row["date"] as String, row["date"] as String])
                    card.restingHeartRateAverage = average.map { Int($0.rounded()) }
                }
                if let row = try Row.fetchOne(db, sql: "SELECT kcal, protein_g FROM v_nutrition_daily WHERE date = date('now', 'localtime')") {
                    card.kcalIn = row["kcal"]
                    card.proteinGrams = row["protein_g"]
                }
                let finished = try String.fetchOne(db, sql: "SELECT finished_at FROM sync_run WHERE finished_at IS NOT NULL ORDER BY id DESC LIMIT 1")
                return (try VaultStatus.load(db), card, finished)
            }
            status = snapshot.0
            today = snapshot.1
            if lastSyncAt == nil, let finished = snapshot.2 {
                lastSyncAt = ISO8601DateFormatter().date(from: finished)
            }
        } catch {
            lastError = "Could not read the vault: \(error.localizedDescription)"
        }
        refreshBackups()
        if settings.connectWebEnabled {
            await refreshConnectWeb()
        }
    }

    func checkKeyExpiry() {
        guard let expiry = settings.apiKeyExpiry else {
            return
        }
        let today = CalendarDate.today()
        let remaining = (today...max(today, expiry)).dayCount - 1
        let key = "keyExpiryReminder-\(expiry)"
        if remaining <= 14, !UserDefaults.standard.bool(forKey: key) {
            UserDefaults.standard.set(true, forKey: key)
            notify("Garmin API key expires soon", body: remaining <= 0 ? "Your key has expired. Create a new one and paste it in FitVault settings." : "Your key expires in \(remaining) days (\(expiry)).")
        }
    }

    func refreshConnectWeb() async {
        if let database, let start = settings.historyStart {
            restoreProgress = try? await database.writer.read { try ArchiveRestore.progress($0, start: start, today: .today()) }
        }
        connectWeb = await ConnectWebAccount(vault: vault).state(settings: settings)
    }

    func connectWebPace(now: Date) -> ConnectWebPace? {
        guard settings.connectWebEnabled else {
            return nil
        }
        return ConnectWebPace(state: connectWeb, progress: restoreProgress, settings: settings, now: now)
    }

    func setRestoreArchived(_ enabled: Bool) {
        update { $0.connectWebRestoreArchived = enabled }
    }

    func signInConnectWeb() {
        guard !syncing, !connectWebSigningIn else {
            return
        }
        connectWebSigningIn = true
        connectWebMessage = nil
        connectWebError = nil
        let account = ConnectWebAccount(vault: vault)
        signInTask = Task {
            do {
                let result = try await account.signIn { url in
                    _ = await MainActor.run { NSWorkspace.shared.open(url) }
                }
                reloadSettings()
                connectWebMessage = result.accountChecked
                    ? "Signed in. 15-minute steps and sleep stages download with the next sync."
                    : "Signed in. FitVault couldn't check yet that this is the same Garmin account as your API key."
            } catch is CancellationError {
            } catch SyncError.alreadyRunning {
                connectWebError = "A sync is running. Sign in again when it finishes."
            } catch {
                connectWebError = error.localizedDescription
            }
            connectWebSigningIn = false
            signInTask = nil
            await refreshConnectWeb()
        }
    }

    func cancelConnectWebSignIn() {
        signInTask?.cancel()
    }

    func signOutConnectWeb() async {
        do {
            try await ConnectWebAccount(vault: vault).signOut()
            reloadSettings()
            connectWebMessage = nil
            connectWebError = nil
        } catch {
            connectWebError = error.localizedDescription
        }
        await refreshConnectWeb()
    }

    func setConnectWebEnabled(_ enabled: Bool) async {
        do {
            try await ConnectWebAccount(vault: vault).setEnabled(enabled)
            reloadSettings()
        } catch {
            connectWebError = error.localizedDescription
        }
        await refreshConnectWeb()
    }

    func checkConnectWeb() {
        guard settings.connectWebEnabled, let state = connectWeb else {
            return
        }
        if state.session == .signInRequired {
            let key = "connectWebSignInReminder-\(Int(state.signedInAt?.timeIntervalSince1970 ?? 0))"
            if !UserDefaults.standard.bool(forKey: key) {
                UserDefaults.standard.set(true, forKey: key)
                notify("Sign in to Garmin Connect again", body: "FitVault's Connect web sign-in has ended. Sign in again in Settings › Account. Your other Garmin data keeps syncing.")
            }
        } else if state.refreshExpiresSoon(), let expiry = state.refreshTokenExpiresAt {
            let key = "connectWebExpiryReminder-\(Int(expiry.timeIntervalSince1970 / 86_400))"
            if !UserDefaults.standard.bool(forKey: key) {
                UserDefaults.standard.set(true, forKey: key)
                notify("Garmin Connect sign-in ends soon", body: "It ends \(expiry.formatted(date: .abbreviated, time: .shortened)). The next sync extends it; otherwise sign in again in Settings › Account.")
            }
        }
    }

    func notify(_ title: String, body: String) {
        let center = UNUserNotificationCenter.current()
        Task {
            let granted = (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
            guard granted else {
                return
            }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            try? await center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
    }

    func saveKey(_ key: String) async throws -> Date {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let previous = try vault.apiKey()
        try vault.saveAPIKey(trimmed)
        do {
            let expiry = try await testKey()
            await refreshKeySource()
            return expiry
        } catch {
            try? vault.saveAPIKey(previous)
            await refreshKeySource()
            throw error
        }
    }

    func testKey() async throws -> Date {
        let client = vault.makeClient(settings: settings)
        let token = try await client.accessToken(forceRefresh: true)
        return token.expiresAt
    }

    func chooseHistory(_ choice: HistoryChoice, customStart: CalendarDate?) async {
        do {
            settings = try await vault.applyHistory(choice, customStart: customStart)
        } catch {
            lastError = "Could not save the history choice: \(error.localizedDescription)"
        }
    }

    var launchAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            do {
                if newValue {
                    try SMAppService.mainApp.register()
                } else {
                    try SMAppService.mainApp.unregister()
                }
            } catch {
                lastError = "Could not change the login item: \(error.localizedDescription)"
            }
        }
    }

    func openDataFolder() {
        NSWorkspace.shared.open(vault.paths.root)
    }
}
