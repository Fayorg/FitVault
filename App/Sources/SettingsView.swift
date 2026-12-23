import AppKit
import FitVaultCore
import GarminPersonalAPI
import ServiceManagement
import SwiftUI

enum SettingsPane: String, CaseIterable, Identifiable {
    case general
    case data
    case connectWeb = "connect-web"
    case watch
    case backups
    case aiApps = "ai-apps"
    case updates

    static let garmin: [SettingsPane] = [.data, .connectWeb, .watch]
    static let fitVault: [SettingsPane] = [.backups, .aiApps, .updates]

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return "General"
        case .data: return "Data"
        case .connectWeb: return "Connect web"
        case .watch: return "Watch"
        case .backups: return "Backups"
        case .aiApps: return "AI apps"
        case .updates: return "Updates"
        }
    }

    var symbol: String {
        switch self {
        case .general: return "gearshape.fill"
        case .data: return "internaldrive.fill"
        case .connectWeb: return "globe"
        case .watch: return "heart.fill"
        case .backups: return "clock.arrow.circlepath"
        case .aiApps: return "sparkles"
        case .updates: return "arrow.down"
        }
    }

    var color: Color {
        switch self {
        case .general: return .gray
        case .data: return .blue
        case .connectWeb: return .indigo
        case .watch: return .pink
        case .backups: return .green
        case .aiApps: return .purple
        case .updates: return .orange
        }
    }
}

struct SettingsView: View {
    static let paneKey = "settingsTab"

    @AppStorage(SettingsView.paneKey) private var pane: SettingsPane = .general

    var selection: Binding<SettingsPane?> {
        Binding(get: { pane }, set: { pane = $0 ?? pane })
    }

    var body: some View {
        NavigationSplitView {
            List(selection: selection) {
                row(.general)
                Section("Garmin") {
                    ForEach(SettingsPane.garmin, content: row)
                }
                Section("FitVault") {
                    ForEach(SettingsPane.fitVault, content: row)
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(200)
            .toolbar(removing: .sidebarToggle)
        } detail: {
            detail
                .formStyle(.grouped)
                .padding(.top, 1)
                .navigationTitle(pane.title)
        }
        .toolbarBackground(.hidden, for: .windowToolbar)
        .frame(width: 740, height: 580)
        .background(SettingsWindowStyle())
        .bringToFront()
    }

    func row(_ pane: SettingsPane) -> some View {
        Label {
            Text(pane.title)
        } icon: {
            IconTile(symbol: pane.symbol, color: pane.color)
        }
        .tag(pane)
    }

    @ViewBuilder
    var detail: some View {
        switch pane {
        case .general: GeneralSettings()
        case .data: DataSettings()
        case .connectWeb: ConnectWebSettings()
        case .watch: WatchSettings()
        case .backups: BackupSettings()
        case .aiApps: AIAppsSettings()
        case .updates: UpdateSettings()
        }
    }
}

struct GeneralSettings: View {
    @Environment(AppModel.self) private var model
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var key = ""
    @State private var replacingKey = false
    @State private var keyMessage: String?
    @State private var keyOK = false
    @State private var working = false
    @State private var hasExpiry = false
    @State private var expiry = Calendar.current.date(byAdding: .year, value: 1, to: Date()) ?? Date()

    var showsKeyField: Bool {
        replacingKey || model.keySource == nil
    }

    var body: some View {
        Form {
            AppLocationSection()
            Section {
                Toggle("Open FitVault at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, newValue in
                        model.launchAtLogin = newValue
                        launchAtLogin = SMAppService.mainApp.status == .enabled
                    }
                Picker("Sync every", selection: Binding(
                    get: { model.settings.syncIntervalHours },
                    set: { value in model.update { $0.syncIntervalHours = value } }
                )) {
                    ForEach([1, 3, 6, 12, 24], id: \.self) { hours in
                        Text(hours == 1 ? "hour" : "\(hours) hours").tag(hours)
                    }
                }
            }
            keySection
            CommandLineToolSection()
            UninstallSection()
        }
        .onAppear {
            if let date = model.settings.apiKeyExpiry {
                hasExpiry = true
                expiry = date.startOfDay(in: .current)
            }
        }
    }

    var keySection: some View {
        Section {
            SettingsRow(
                title: "Personal API key",
                detail: model.keySource.map { "Found in \($0.rawValue)" } ?? "Not set",
                detailStyle: model.keySource == nil ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary)
            ) {
                IconTile(symbol: "key.fill", color: .blue, size: 28)
            } control: {
                if working {
                    ProgressView()
                        .controlSize(.small)
                }
                if model.keySource != nil {
                    Button("Test") {
                        Task { await test() }
                    }
                    .disabled(working)
                    .help("Check that Garmin accepts the key")
                    Button(replacingKey ? "Cancel" : "Replace…") {
                        replacingKey.toggle()
                        key = ""
                    }
                    .disabled(working)
                }
            }
            if showsKeyField {
                HStack {
                    SecureField("New key", text: $key, prompt: Text("Paste your key"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                    Button("Save") {
                        Task { await save() }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(key.trimmingCharacters(in: .whitespaces).isEmpty || working)
                }
            }
            if let keyMessage {
                SettingsNote(keyMessage, style: keyOK ? Color.statusGood : Color.red)
            }
            Toggle("Remind me before the key expires", isOn: $hasExpiry)
                .onChange(of: hasExpiry) { _, enabled in
                    model.update { $0.apiKeyExpiry = enabled ? CalendarDate(expiry, in: .current) : nil }
                }
            if hasExpiry {
                DatePicker("Expires on", selection: $expiry, displayedComponents: .date)
                    .onChange(of: expiry) { _, date in
                        model.update { $0.apiKeyExpiry = CalendarDate(date, in: .current) }
                    }
            }
        } header: {
            Text("Garmin")
        } footer: {
            if hasExpiry {
                SettingsNote("Garmin doesn't report the expiry date, so enter the one shown when you created the key. FitVault reminds you 14 days before.")
            }
        }
    }

    func save() async {
        working = true
        defer { working = false }
        do {
            let validUntil = try await model.saveKey(key)
            key = ""
            replacingKey = false
            keyOK = true
            keyMessage = "Saved. Access token valid until \(validUntil.formatted(date: .abbreviated, time: .shortened))."
        } catch {
            keyOK = false
            keyMessage = error.localizedDescription
        }
    }

    func test() async {
        working = true
        defer { working = false }
        do {
            let validUntil = try await model.testKey()
            keyOK = true
            keyMessage = "Connected. Access token valid until \(validUntil.formatted(date: .abbreviated, time: .shortened))."
        } catch {
            keyOK = false
            keyMessage = error.localizedDescription
        }
    }
}

struct DataSettings: View {
    enum Group: String, CaseIterable, Identifiable {
        case activity = "Activity"
        case recovery = "Sleep and recovery"
        case body = "Body and nutrition"
        case profile = "Profile"

        var id: String { rawValue }

        var datasets: [Dataset] {
            guard self == .profile else {
                return listed
            }
            let elsewhere = Group.allCases.flatMap(\.listed)
            return listed + Dataset.allCases.filter { !elsewhere.contains($0) }
        }

        private var listed: [Dataset] {
            switch self {
            case .activity: return [.activities, .dailySummaries, .steps, .stepsIntraday, .wellnessActivities, .vo2max]
            case .recovery: return [.sleep, .sleepStages, .hrv, .hrvReadings, .heartRate, .stress, .bodyBattery, .spo2]
            case .body: return [.weight, .weightGoals, .hydration, .nutrition, .womensHealth]
            case .profile: return [.profile, .fitnessAge, .heartRateZones, .activityTypes]
            }
        }
    }

    @Environment(AppModel.self) private var model
    @State private var choice: HistoryChoice = .everything
    @State private var customStart = Date()

    var customDate: CalendarDate? {
        choice == .custom ? CalendarDate(customStart, in: .current) : nil
    }

    var historyChanged: Bool {
        choice != model.settings.historyChoice || (choice == .custom && customDate != model.settings.historyStart)
    }

    var body: some View {
        Form {
            Section {
                Picker("Download", selection: $choice) {
                    ForEach(HistoryChoice.allCases, id: \.self) { choice in
                        Text(choice.title).tag(choice)
                    }
                }
                if choice == .custom {
                    DatePicker("From", selection: $customStart, in: ...Date(), displayedComponents: .date)
                }
                HStack {
                    Text(model.historySummary)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    if historyChanged {
                        Button("Apply") {
                            Task {
                                await model.chooseHistory(choice, customStart: customDate)
                            }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
            } header: {
                Text("History")
            } footer: {
                SettingsNote("Choosing more history downloads the extra days on the next sync. Choosing less keeps the data you already have.")
            }
            ForEach(Group.allCases) { group in
                Section(group.rawValue) {
                    ForEach(group.datasets, id: \.self) { dataset in
                        toggle(dataset)
                        if dataset == .activities {
                            Toggle("Original activity files (FIT)", isOn: Binding(
                                get: { model.settings.downloadActivityFiles },
                                set: { value in model.update { $0.downloadActivityFiles = value } }
                            ))
                        }
                    }
                }
            }
            Section {
                LabeledContent("Data folder") {
                    Button("Show in Finder") {
                        model.openDataFolder()
                    }
                }
            }
        }
        .onAppear {
            choice = model.settings.historyChoice ?? .everything
            if let start = model.settings.historyStart {
                customStart = start.startOfDay(in: .current)
            }
        }
    }

    func toggle(_ dataset: Dataset) -> some View {
        Toggle(isOn: Binding(
            get: { model.settings.isEnabled(dataset) },
            set: { value in model.update { $0.datasetOverrides[dataset.rawValue] = value } }
        )) {
            Text(name(dataset))
            if dataset.source == .connectWeb {
                Text(model.settings.connectWebEnabled ? "From Connect web" : "Turn on Connect web to use this")
            }
        }
        .disabled(!model.settings.isSourceEnabled(dataset.source))
    }

    func name(_ dataset: Dataset) -> String {
        switch dataset {
        case .stepsIntraday: return "15-minute steps"
        case .sleepStages: return "Sleep stages"
        default: return dataset.title
        }
    }
}

struct ConnectWebSettings: View {
    @Environment(AppModel.self) private var model
    @State private var now = Date()

    var body: some View {
        let pace = model.connectWebPace(now: now)
        Form {
            PaneHeader(
                pane: .connectWeb,
                title: "Garmin Connect web",
                text: "Adds 15-minute steps and the sleep stage timeline. Unofficial, and separate from the Personal API key."
            ) {
                if hasSession {
                    Toggle("Download Connect web data", isOn: Binding(
                        get: { model.settings.connectWebEnabled },
                        set: { value in Task { await model.setConnectWebEnabled(value) } }
                    ))
                    .labelsHidden()
                    .disabled(model.connectWebSigningIn)
                }
            }
            if let pace {
                let throttles = pace.throttles.filter(\.isGarmin)
                if !throttles.isEmpty {
                    Section {
                        ForEach(throttles, id: \.reason) { throttle in
                            throttleBanner(throttle)
                        }
                    }
                }
            }
            accountSection
            archiveSection(pace)
            if let pace {
                paceSection(pace)
            }
            Section("About Connect web") {
                SettingsNote("Connect web is the interface Garmin's own apps use. It isn't an official API: Garmin can change or block it at any time, and its terms may not allow this kind of use. FitVault uses it only for data the Personal API doesn't offer (for now, 15-minute steps and the sleep stage timeline), makes about one request per second, and never signs in on its own.")
            }
        }
        .task {
            await model.refreshConnectWeb()
        }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                now = Date()
            }
        }
    }

    var accountSection: some View {
        Section {
            LabeledContent("Status") {
                Text(statusText)
                    .foregroundStyle(statusColor)
            }
            if let state = model.connectWeb, state.hasSession {
                if let signedInAt = state.signedInAt {
                    LabeledContent("Signed in", value: signedInAt.formatted(date: .abbreviated, time: .shortened))
                }
                if let refresh = state.refreshTokenExpiresAt {
                    LabeledContent("Sign-in valid until", value: refresh.formatted(date: .abbreviated, time: .shortened))
                }
            }
            HStack {
                if model.connectWebSigningIn {
                    ProgressView()
                        .controlSize(.small)
                    Text("Waiting for you to sign in in the browser…")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Cancel") {
                        model.cancelConnectWebSignIn()
                    }
                } else {
                    if model.syncing {
                        SettingsNote("Available when the current sync finishes.")
                    }
                    Spacer()
                    if hasSession {
                        Button("Sign out") {
                            Task { await model.signOutConnectWeb() }
                        }
                        .disabled(model.syncing)
                        Button("Sign in again…") {
                            model.signInConnectWeb()
                        }
                        .disabled(model.syncing)
                    } else {
                        Button("Sign in with Garmin…") {
                            model.signInConnectWeb()
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(model.syncing)
                    }
                }
            }
            if let message = model.connectWebMessage {
                SettingsNote(message, style: Color.statusGood)
            }
            if let error = model.connectWebError {
                SettingsNote(error, style: .red)
            }
        } header: {
            Text("Account")
        } footer: {
            SettingsNote("You sign in on Garmin's page in the browser. Your password stays with Garmin. FitVault keeps only the sign-in session, in your Keychain.")
        }
    }

    func archiveSection(_ pace: ConnectWebPace?) -> some View {
        Section {
            Toggle("Restore archived days", isOn: Binding(
                get: { model.settings.connectWebRestoreArchived },
                set: { value in model.setRestoreArchived(value) }
            ))
            .disabled(!model.settings.connectWebEnabled)
            if let pace, let restore = pace.restore {
                let total = restore.restored + restore.waiting + restore.remaining
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("Progress")
                        Spacer()
                        Text(PaceText.finish(pace, restore: restore, now: now))
                            .foregroundStyle(.secondary)
                    }
                    if total > 0 {
                        ProgressView(value: Double(restore.restored), total: Double(total))
                            .accessibilityLabel("Archived days restored")
                    }
                    SettingsNote(PaceText.archived(restore))
                }
                LabeledContent("Restores, last 24 hours", value: restoreQuota(pace))
            }
        } header: {
            Text("Archived days")
        } footer: {
            SettingsNote("Garmin archives 15-minute steps and sleep stage timelines after a few months. FitVault asks Garmin to restore \(model.settings.connectWebRestoresPerDay) archived days a day and downloads them as soon as Garmin has them.")
        }
    }

    func paceSection(_ pace: ConnectWebPace) -> some View {
        Section {
            if pace.throttle(.rateLimited) == nil {
                LabeledContent("Garmin rate limit", value: "Not limited")
            }
            LabeledContent("Request pace", value: PaceText.requestPace(pace.requestInterval))
            if model.syncing, let eta = model.connectWebETA {
                LabeledContent("Current download", value: "About \(PaceText.countdown(eta)) left")
            }
        } header: {
            Text("Pace and limits")
        } footer: {
            SettingsNote("Garmin doesn't publish its limits. When it answers \u{201C}too many requests\u{201D}, FitVault pauses Connect web for a few hours and your other Garmin data keeps syncing. Estimates assume FitVault keeps running and syncing every \(model.settings.syncIntervalHours) hours.")
        }
    }

    var hasSession: Bool {
        model.connectWeb?.hasSession ?? false
    }

    func throttleBanner(_ throttle: ConnectWebThrottle) -> some View {
        SettingsRow(
            title: throttle.reason == .rateLimited ? "Garmin is rate-limiting FitVault" : "Garmin's restore limit is reached",
            detail: throttle.reason == .rateLimited
                ? "Connect web resumes \(PaceText.resumes(throttle.until, now: now)). Your other Garmin data keeps syncing."
                : "Restores resume \(PaceText.resumes(throttle.until, now: now)). New 15-minute steps and sleep stages keep downloading."
        ) {
            IconTile(symbol: "hourglass", color: .orange, size: 28)
        } control: {
            EmptyView()
        }
    }

    func restoreQuota(_ pace: ConnectWebPace) -> String {
        let used = "\(pace.restoresUsed) of \(pace.restoresPerDay) used"
        guard pace.throttle(.restoresRefused) == nil, let quota = pace.throttle(.restoreQuotaUsed) else {
            return used
        }
        return "\(used), more from \(PaceText.clock(quota.until, now: now))"
    }

    var statusText: String {
        guard let state = model.connectWeb else {
            return "Checking…"
        }
        switch state.session {
        case .signedOut:
            return "Not signed in"
        case .unreadable:
            return "Sign-in couldn't be read"
        case .signInRequired:
            return "Sign-in needed"
        case .coolingDown(let until):
            return "Paused by Garmin until \(PaceText.clock(until, now: now))"
        case .signedIn:
            return state.enabled ? "On" : "Signed in, off"
        }
    }

    var statusColor: Color {
        switch model.connectWeb?.session {
        case .signedIn:
            return model.settings.connectWebEnabled ? .statusGood : .secondary
        case .signInRequired, .coolingDown, .unreadable:
            return .statusWarning
        default:
            return .secondary
        }
    }
}

struct WatchSettings: View {
    @Environment(AppModel.self) private var model

    var watch: WatchConnection {
        model.watch
    }

    var body: some View {
        Form {
            PaneHeader(
                pane: .watch,
                title: "Live heart rate",
                text: "Shows the heart rate your watch broadcasts over Bluetooth in the menu bar. Readings stay on this Mac and aren't saved."
            ) {
                Toggle("Connect to my watch", isOn: Binding(
                    get: { model.settings.watchConnection },
                    set: { value in model.update { $0.watchConnection = value } }
                ))
                .labelsHidden()
            }
            if model.settings.watchConnection {
                watchSection
                if model.settings.watchName != nil {
                    pairingSection
                }
                Section {
                    SettingsNote("Start Broadcast Heart Rate on the watch. On most Garmin watches it's under Sensors & Accessories > Wrist Heart Rate. You can also turn on heart rate broadcasting in an activity's settings so it starts with the activity.", style: .primary)
                } header: {
                    Text("On the watch")
                } footer: {
                    SettingsNote("Do this each time you want live data here: the watch stops broadcasting when you press STOP, and broadcasting uses more battery. FitVault remembers your watch and connects on its own whenever it sees the broadcast.")
                }
            }
        }
    }

    var watchSection: some View {
        Section("Your watch") {
            switch watch.status {
            case .bluetoothOff:
                problem("Bluetooth is off", "Turn it on in Control Center.")
            case .notAllowed:
                SettingsRow(title: "FitVault isn't allowed to use Bluetooth") {
                    warningTile
                } control: {
                    Button("Open Privacy Settings") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Bluetooth") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
            case .unsupported:
                problem("Not available on this Mac", "This Mac doesn't support Bluetooth Low Energy.")
            case .unavailable:
                problem("The Bluetooth helper is missing", "Reinstall FitVault to get it back.")
            default:
                if let name = model.settings.watchName {
                    SettingsRow(
                        title: name,
                        detail: statusText,
                        detailStyle: watch.isConnected || watch.isSampling ? AnyShapeStyle(Color.statusGood) : AnyShapeStyle(.secondary)
                    ) {
                        IconTile(symbol: "dot.radiowaves.left.and.right", color: .blue, size: 28)
                    } control: {
                        Button("Forget") {
                            model.forgetWatch()
                        }
                        .help("Forget this watch")
                    }
                    .monospacedDigit()
                } else {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text("Looking for heart rate broadcasts…")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(watch.sensors) { sensor in
                        LabeledContent(sensor.name) {
                            Button("Use") {
                                model.useWatch(sensor)
                            }
                        }
                    }
                }
            }
        }
    }

    var pairingSection: some View {
        Section {
            Toggle(isOn: Binding(
                get: { model.settings.watchPairing },
                set: { value in model.update { $0.watchPairing = value } }
            )) {
                Text("Pair this Mac with the watch")
                Text("Adds stress, Body Battery, respiration, steps, calories and floors")
            }
            if model.settings.watchPairing {
                pairingStatus
            }
        } header: {
            Text("More from Garmin watches")
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                SettingsNote("Live while the watch broadcasts. When your iPhone isn't connected to the watch, FitVault also reads them every 30 seconds without the broadcast, holding the connection for about a second so your iPhone can always get back in.")
                SettingsNote("The first time, macOS shows a pairing code: check it matches the watch and accept it on both. This uses Garmin's private protocol, which a watch update could break. To undo, turn this off and remove the watch under System Settings > Bluetooth.")
            }
        }
    }

    var warningTile: some View {
        IconTile(symbol: "exclamationmark.triangle.fill", color: .orange, size: 28)
    }

    func problem(_ title: String, _ detail: String) -> some View {
        SettingsRow(title: title, detail: detail) {
            warningTile
        } control: {
            EmptyView()
        }
    }

    @ViewBuilder
    var pairingStatus: some View {
        switch watch.pairing {
        case .requesting:
            Label("Accept the pairing code on the Mac and on the watch.", systemImage: "lock.open")
                .foregroundStyle(Color.statusWarning)
        case .paired:
            LabeledContent("Pairing") {
                Text("Paired")
                    .foregroundStyle(Color.statusGood)
            }
        case .refused:
            SettingsRow(title: "Pairing didn't finish", detail: "If the watch was reset or paired again, remove it under System Settings > Bluetooth first.") {
                Button("Try again") {
                    watch.retryPairing()
                }
            }
        case nil:
            LabeledContent("Pairing", value: "Pairs the next time the watch is reachable")
        }
    }

    var statusText: String {
        switch watch.status {
        case .connected:
            return watch.heartRate.map { "Connected · \($0) bpm" } ?? "Connected"
        case .sampling:
            return watch.heartRate.map { "Every 30 s · \($0) bpm" } ?? "Reading every 30 s"
        case .connecting:
            return "Connecting…"
        default:
            return "Waiting for the broadcast"
        }
    }
}

struct BackupSettings: View {
    @Environment(AppModel.self) private var model

    var folder: URL {
        BackupManager.folder(for: model.settings, paths: model.vault.paths)
    }

    var lastBackup: String {
        guard let date = model.lastBackupAt else {
            return "No backup yet"
        }
        return "Last backup \(date.formatted(date: .abbreviated, time: .shortened))"
    }

    var body: some View {
        Form {
            PaneHeader(pane: .backups, title: lastBackup, text: "FitVault makes a verified copy of your data once a day.") {
                Button(model.backingUp ? "Backing up…" : "Back up now") {
                    Task { await model.backupNow() }
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.backingUp || model.database == nil)
            }
            if let error = model.backupError {
                Section {
                    SettingsRow(title: "The last backup failed", detail: error) {
                        IconTile(symbol: "exclamationmark.triangle.fill", color: .orange, size: 28)
                    } control: {
                        EmptyView()
                    }
                }
            }
            Section {
                HStack(spacing: 10) {
                    IconTile(symbol: "folder.fill", color: .blue, size: 28)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.settings.backupFolder == nil ? "Default folder" : folder.lastPathComponent)
                        Text(AppLocation.display(folder))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(folder.path)
                    }
                    Spacer(minLength: 12)
                    Button("Show") {
                        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                        NSWorkspace.shared.open(folder)
                    }
                    .help("Show in Finder")
                    Button("Choose…") {
                        choose()
                    }
                }
                if model.settings.backupFolder != nil {
                    HStack {
                        Spacer()
                        Button("Use default folder") {
                            model.update { $0.backupFolder = nil }
                        }
                    }
                }
            } header: {
                Text("Location")
            } footer: {
                SettingsNote("Choose a folder in iCloud Drive or on an external disk to keep a copy off this Mac.")
            }
            Section("Keep") {
                stepper("Daily backups", in: 1...60, \.backupDailyRetention)
                stepper("Weekly backups", in: 0...52, \.backupWeeklyRetention)
            }
        }
    }

    func stepper(_ title: String, in range: ClosedRange<Int>, _ path: WritableKeyPath<FitVaultCore.Settings, Int>) -> some View {
        LabeledContent(title) {
            HStack(spacing: 8) {
                Text("\(model.settings[keyPath: path])")
                    .monospacedDigit()
                Stepper(title, value: Binding(
                    get: { model.settings[keyPath: path] },
                    set: { value in model.update { $0[keyPath: path] = value } }
                ), in: range)
                .labelsHidden()
            }
        }
    }

    func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Use for backups"
        guard panel.runModal() == .OK, let url = panel.url else {
            return
        }
        model.update { $0.backupFolder = url.path }
    }
}

struct UpdateSettings: View {
    @Environment(Updater.self) private var updater

    var body: some View {
        Form {
            PaneHeader(pane: .updates, title: "FitVault \(Updater.version)", text: status) {
                if Updater.isConfigured {
                    if updater.updateAvailable {
                        Button("Update…") {
                            updater.checkForUpdates()
                        }
                        .buttonStyle(.borderedProminent)
                    } else {
                        Button("Check now") {
                            updater.checkForUpdates()
                        }
                        .disabled(!updater.canCheck)
                    }
                }
            }
            if Updater.isConfigured {
                Section {
                    Toggle("Check for updates automatically", isOn: Binding(
                        get: { updater.automaticallyChecks },
                        set: { updater.automaticallyChecks = $0 }
                    ))
                } footer: {
                    SettingsNote("Updates come from the FitVault releases on GitHub and are signed, so only official builds install.")
                }
                Section {
                    Toggle("Get beta updates", isOn: Binding(
                        get: { updater.betaUpdates },
                        set: { updater.setBetaUpdates($0) }
                    ))
                } footer: {
                    SettingsNote(betaNote)
                }
            }
        }
    }

    var betaNote: String {
        if Updater.isBeta, !updater.betaUpdates {
            return "You're using a beta. FitVault goes back to regular versions when the next one is out."
        }
        return "Try every change as soon as it's built, before it's in a regular version. FitVault looks for betas every hour. Betas can have bugs."
    }

    var status: String {
        guard Updater.isConfigured else {
            return "This is a development build, so automatic updates are off."
        }
        if let version = updater.availableVersion {
            return "FitVault \(version) is available."
        }
        guard let last = updater.lastCheck else {
            return "Not checked for updates yet."
        }
        return "Last checked \(last.formatted(date: .abbreviated, time: .shortened))."
    }
}
