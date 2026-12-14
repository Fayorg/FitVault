import AppKit
import FitVaultCore
import GarminPersonalAPI
import ServiceManagement
import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettings()
                .tabItem { Label("General", systemImage: "gearshape") }
            DataSettings()
                .tabItem { Label("Data", systemImage: "externaldrive") }
            ConnectWebSettings()
                .tabItem { Label("Connect web", systemImage: "globe") }
            BackupSettings()
                .tabItem { Label("Backups", systemImage: "clock.arrow.circlepath") }
            ClaudeSettings()
                .tabItem { Label("Claude", systemImage: "sparkles") }
            UpdateSettings()
                .tabItem { Label("Updates", systemImage: "arrow.down.circle") }
        }
        .frame(width: 520)
        .bringToFront()
    }
}

struct GeneralSettings: View {
    @Environment(AppModel.self) private var model
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var key = ""
    @State private var keyMessage: String?
    @State private var keyOK = false
    @State private var working = false
    @State private var hasExpiry = false
    @State private var expiry = Calendar.current.date(byAdding: .year, value: 1, to: Date()) ?? Date()

    var body: some View {
        Form {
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
                Toggle("Download original activity files (FIT)", isOn: Binding(
                    get: { model.settings.downloadActivityFiles },
                    set: { value in model.update { $0.downloadActivityFiles = value } }
                ))
            }
            Section("Garmin Personal API key") {
                LabeledContent("Key") {
                    Text(model.keySource.map { "Found in \($0.rawValue)" } ?? "Not set")
                        .foregroundStyle(model.keySource == nil ? Color.red : Color.secondary)
                }
                HStack {
                    SecureField("Paste a new key", text: $key)
                        .textFieldStyle(.roundedBorder)
                    Button("Save") {
                        Task { await save() }
                    }
                    .disabled(key.trimmingCharacters(in: .whitespaces).isEmpty || working)
                    Button("Test connection") {
                        Task { await test() }
                    }
                    .disabled(model.keySource == nil || working)
                }
                if let keyMessage {
                    Text(keyMessage)
                        .font(.caption)
                        .foregroundStyle(keyOK ? Color.green : Color.red)
                }
                Toggle("Remind me before the key expires", isOn: $hasExpiry)
                    .onChange(of: hasExpiry) { _, enabled in
                        model.update { $0.apiKeyExpiry = enabled ? CalendarDate(expiry, in: .current) : nil }
                    }
                if hasExpiry {
                    DatePicker("Key expires on", selection: $expiry, displayedComponents: .date)
                        .onChange(of: expiry) { _, date in
                            model.update { $0.apiKeyExpiry = CalendarDate(date, in: .current) }
                        }
                    Text("Garmin doesn't report the expiry date, so enter the one shown when you created the key. FitVault reminds you 14 days before.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            if let date = model.settings.apiKeyExpiry {
                hasExpiry = true
                expiry = date.startOfDay(in: .current)
            }
        }
    }

    func save() async {
        working = true
        defer { working = false }
        do {
            let validUntil = try await model.saveKey(key)
            key = ""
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
    @Environment(AppModel.self) private var model
    @State private var choice: HistoryChoice = .everything
    @State private var customStart = Date()

    var body: some View {
        Form {
            Section("History") {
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
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Apply") {
                        Task {
                            await model.chooseHistory(choice, customStart: choice == .custom ? CalendarDate(customStart, in: .current) : nil)
                        }
                    }
                }
                Text("Choosing more history downloads the extra days on the next sync. Choosing less keeps the data you already have.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Datasets") {
                ForEach(Dataset.allCases.filter { $0.source == .personalAPI }, id: \.self) { dataset in
                    toggle(dataset)
                }
            }
            Section("Connect web (unofficial)") {
                ForEach(Dataset.allCases.filter { $0.source == .connectWeb }, id: \.self) { dataset in
                    toggle(dataset)
                        .disabled(!model.settings.connectWebEnabled)
                }
                if !model.settings.connectWebEnabled {
                    Text("Sign in on the Connect web tab to use these.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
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
        .formStyle(.grouped)
        .frame(height: 520)
        .onAppear {
            choice = model.settings.historyChoice ?? .everything
            if let start = model.settings.historyStart {
                customStart = start.startOfDay(in: .current)
            }
        }
    }
}

extension DataSettings {
    func toggle(_ dataset: Dataset) -> some View {
        Toggle(dataset.title, isOn: Binding(
            get: { model.settings.isEnabled(dataset) },
            set: { value in model.update { $0.datasetOverrides[dataset.rawValue] = value } }
        ))
    }
}

struct ConnectWebSettings: View {
    @Environment(AppModel.self) private var model
    @State private var now = Date()

    var body: some View {
        Form {
            Section {
                Text("Unofficial. Signs in with your Garmin account in the browser, separately from the Personal API key.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section("Garmin Connect web") {
                LabeledContent("Status") {
                    Text(statusText)
                        .foregroundStyle(statusColor)
                }
                if let state = model.connectWeb, state.hasSession {
                    if let signedInAt = state.signedInAt {
                        LabeledContent("Signed in") {
                            Text(signedInAt.formatted(date: .abbreviated, time: .shortened))
                        }
                    }
                    if let refresh = state.refreshTokenExpiresAt {
                        LabeledContent("Sign-in valid until") {
                            Text(refresh.formatted(date: .abbreviated, time: .shortened))
                        }
                    }
                }
                Toggle("Download Connect web data", isOn: Binding(
                    get: { model.settings.connectWebEnabled },
                    set: { value in Task { await model.setConnectWebEnabled(value) } }
                ))
                .disabled(!hasSession || model.connectWebSigningIn)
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
                        Button(hasSession ? "Sign in again…" : "Sign in with Garmin…") {
                            model.signInConnectWeb()
                        }
                        .disabled(model.syncing)
                        if hasSession {
                            Button("Sign out") {
                                Task { await model.signOutConnectWeb() }
                            }
                            .disabled(model.syncing)
                        }
                    }
                }
                Toggle("Restore archived days", isOn: Binding(
                    get: { model.settings.connectWebRestoreArchived },
                    set: { value in model.setRestoreArchived(value) }
                ))
                .disabled(!model.settings.connectWebEnabled)
                Text(restoreText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if model.syncing, !model.connectWebSigningIn {
                    Text("Available when the current sync finishes.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let message = model.connectWebMessage {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.green)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let error = model.connectWebError {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let pace = model.connectWebPace(now: now) {
                Section("Pace and limits") {
                    ForEach(pace.throttles.filter(\.isGarmin), id: \.reason) { throttle in
                        throttleBanner(throttle)
                    }
                    if pace.throttle(.rateLimited) == nil {
                        LabeledContent("Garmin rate limit", value: "Not limited")
                    }
                    LabeledContent("Request pace", value: PaceText.requestPace(pace.requestInterval))
                    if model.syncing, let eta = model.connectWebETA {
                        LabeledContent("Current download", value: "About \(PaceText.countdown(eta)) left")
                    }
                    if let restore = pace.restore {
                        LabeledContent("Restores, last 24 hours", value: restoreQuota(pace))
                        LabeledContent("Archived days", value: PaceText.archived(restore))
                        LabeledContent("Estimated finish", value: PaceText.finish(pace, restore: restore, now: now))
                    }
                    Text("Garmin doesn't publish its limits. When it answers \u{201C}too many requests\u{201D}, FitVault pauses Connect web for a few hours and your other Garmin data keeps syncing. Estimates assume FitVault keeps running and syncing every \(model.settings.syncIntervalHours) hours.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Section("About Connect web") {
                Text("Connect web is the interface Garmin's own apps use. It isn't an official API: Garmin can change or block it at any time, and its terms may not allow this kind of use. FitVault uses it only for data the Personal API doesn't offer (for now, 15-minute steps), makes about one request per second, and never signs in on its own.")
                    .fixedSize(horizontal: false, vertical: true)
                Text("Your password stays with Garmin. FitVault keeps only the sign-in session, in your Keychain.")
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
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

    var hasSession: Bool {
        model.connectWeb?.hasSession ?? false
    }

    func throttleBanner(_ throttle: ConnectWebThrottle) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(throttle.reason == .rateLimited ? "Garmin is rate-limiting FitVault" : "Garmin's restore limit is reached")
                    .fontWeight(.semibold)
                Text(throttle.reason == .rateLimited
                    ? "Connect web resumes \(PaceText.resumes(throttle.until, now: now)). Your other Garmin data keeps syncing."
                    : "Restores resume \(PaceText.resumes(throttle.until, now: now)). New 15-minute steps keep downloading.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } icon: {
            Image(systemName: "hourglass")
                .foregroundStyle(.orange)
        }
    }

    func restoreQuota(_ pace: ConnectWebPace) -> String {
        let used = "\(pace.restoresUsed) of \(pace.restoresPerDay) used"
        guard pace.throttle(.restoresRefused) == nil, let quota = pace.throttle(.restoreQuotaUsed) else {
            return used
        }
        return "\(used), more from \(PaceText.clock(quota.until, now: now))"
    }

    var restoreText: String {
        "Garmin archives 15-minute data after a few months. FitVault asks Garmin to restore \(model.settings.connectWebRestoresPerDay) archived days a day and downloads them as soon as Garmin has them."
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
            return model.settings.connectWebEnabled ? .green : .secondary
        case .signInRequired, .coolingDown, .unreadable:
            return .orange
        default:
            return .secondary
        }
    }
}

struct BackupSettings: View {
    @Environment(AppModel.self) private var model

    var folder: URL {
        BackupManager.folder(for: model.settings, paths: model.vault.paths)
    }

    var body: some View {
        Form {
            Section {
                LabeledContent("Folder") {
                    Text(folder.path)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(.secondary)
                }
                HStack {
                    Spacer()
                    Button("Choose…") {
                        choose()
                    }
                    Button("Use default") {
                        model.update { $0.backupFolder = nil }
                    }
                    .disabled(model.settings.backupFolder == nil)
                    Button("Show in Finder") {
                        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                        NSWorkspace.shared.open(folder)
                    }
                }
                Text("Choose a folder in iCloud Drive or on an external disk to keep a copy off this Mac.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Keep") {
                Stepper("\(model.settings.backupDailyRetention) daily backups", value: Binding(
                    get: { model.settings.backupDailyRetention },
                    set: { value in model.update { $0.backupDailyRetention = value } }
                ), in: 1...60)
                Stepper("\(model.settings.backupWeeklyRetention) weekly backups", value: Binding(
                    get: { model.settings.backupWeeklyRetention },
                    set: { value in model.update { $0.backupWeeklyRetention = value } }
                ), in: 0...52)
            }
            Section {
                LabeledContent("Last backup") {
                    if let date = model.lastBackupAt {
                        Text(date.formatted(date: .abbreviated, time: .shortened))
                    } else {
                        Text("Never")
                    }
                }
                if let error = model.backupError {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                HStack {
                    Spacer()
                    Button(model.backingUp ? "Backing up…" : "Back up now") {
                        Task { await model.backupNow() }
                    }
                    .disabled(model.backingUp || model.database == nil)
                }
            }
        }
        .formStyle(.grouped)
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

struct ClaudeSettings: View {
    @Environment(AppModel.self) private var model
    @State private var proposal: Proposal?
    @State private var message: String?
    @State private var copied = false
    @State private var cliTarget = CommandLineTool.installedTarget()

    struct Proposal: Identifiable {
        let id = UUID()
        let current: String
        let proposed: String
    }

    var connected: Bool {
        guard let path = model.mcpExecutablePath else {
            return false
        }
        return ClaudeDesktop.configuredCommand() == path
    }

    var body: some View {
        Form {
            AIPrivacySection()
            Section("Claude Desktop") {
                LabeledContent("Status") {
                    if connected {
                        Label("Connected", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    } else if let command = ClaudeDesktop.configuredCommand() {
                        Text("Uses \(command)")
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Not connected")
                            .foregroundStyle(.secondary)
                    }
                }
                HStack {
                    Spacer()
                    Button(connected ? "Reconnect…" : "Connect to Claude Desktop…") {
                        prepare()
                    }
                    .disabled(model.mcpExecutablePath == nil)
                }
                Text("Adds FitVault to Claude Desktop's MCP servers. Your current config is backed up first. Restart Claude Desktop afterwards.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let message {
                    Text(message)
                        .font(.caption)
                }
            }
            Section("Claude Code") {
                if let path = model.mcpExecutablePath {
                    Text(ClaudeCode.addCommand(executable: path))
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                    HStack {
                        Spacer()
                        Button(copied ? "Copied" : "Copy command") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(ClaudeCode.addCommand(executable: path), forType: .string)
                            copied = true
                        }
                    }
                }
            }
            Section("Command-line tool") {
                LabeledContent("fitvault") {
                    Text(cliTarget == model.cliExecutablePath ? "Installed in ~/.local/bin" : "Not linked to this app")
                        .foregroundStyle(.secondary)
                }
                HStack {
                    Spacer()
                    Button("Install in ~/.local/bin") {
                        guard let path = model.cliExecutablePath else { return }
                        do {
                            try CommandLineTool.install(pointingTo: path)
                            cliTarget = CommandLineTool.installedTarget()
                        } catch {
                            message = error.localizedDescription
                        }
                    }
                    .disabled(model.cliExecutablePath == nil || cliTarget == model.cliExecutablePath)
                }
            }
        }
        .formStyle(.grouped)
        .sheet(item: $proposal) { proposal in
            ConfigDiffView(proposal: proposal) { approved in
                self.proposal = nil
                guard approved else { return }
                do {
                    let backup = try ClaudeDesktop.apply(proposal.proposed)
                    message = backup.map { "Connected. Backup saved as \($0.lastPathComponent). Restart Claude Desktop." } ?? "Connected. Restart Claude Desktop."
                } catch {
                    message = error.localizedDescription
                }
            }
        }
    }

    func prepare() {
        guard let path = model.mcpExecutablePath else {
            return
        }
        do {
            proposal = Proposal(current: ClaudeDesktop.currentText(), proposed: try ClaudeDesktop.proposedText(command: path))
        } catch {
            message = "Claude Desktop's config isn't valid JSON, so FitVault won't change it: \(error.localizedDescription)"
        }
    }
}

struct ConfigDiffView: View {
    let proposal: ClaudeSettings.Proposal
    let completion: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Update Claude Desktop's configuration?")
                .font(.headline)
            Text(ClaudeDesktop.configURL.path)
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(alignment: .top, spacing: 12) {
                pane("Current", proposal.current)
                pane("New", proposal.proposed)
            }
            HStack {
                Spacer()
                Button("Cancel") {
                    completion(false)
                }
                .keyboardShortcut(.cancelAction)
                Button("Back up and update") {
                    completion(true)
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 720, height: 420)
    }

    func pane(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.subheadline.weight(.semibold))
            ScrollView {
                Text(text)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
            }
            .background(Color(nsColor: .textBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 6))
        }
    }
}

struct UpdateSettings: View {
    @Environment(Updater.self) private var updater

    var body: some View {
        Form {
            LabeledContent("Version", value: Updater.version)
            if Updater.isConfigured {
                Toggle("Check for updates automatically", isOn: Binding(
                    get: { updater.automaticallyChecks },
                    set: { updater.automaticallyChecks = $0 }
                ))
                if let last = updater.lastCheck {
                    LabeledContent("Last checked", value: last.formatted(date: .abbreviated, time: .shortened))
                }
                HStack {
                    Spacer()
                    Button("Check now") {
                        updater.checkForUpdates()
                    }
                    .disabled(!updater.canCheck)
                }
                Text("Updates come from the FitVault releases on GitHub and are signed, so only official builds install.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text("This is a development build, so automatic updates are off.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}
