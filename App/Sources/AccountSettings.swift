import FitVaultCore
import GarminPersonalAPI
import SwiftUI

struct AccountSettings: View {
    var body: some View {
        Form {
            KeySection()
            ConnectWebSection()
        }
    }
}

struct KeySection: View {
    static let createURL = URL(string: "https://connect.garmin.com/app/settings/personalApiToken")!

    @Environment(AppModel.self) private var model
    @State private var key = ""
    @State private var replacingKey = false
    @State private var message: String?
    @State private var succeeded = false
    @State private var working = false
    @State private var hasExpiry = false
    @State private var expiry = Calendar.current.date(byAdding: .year, value: 1, to: Date()) ?? Date()

    var showsKeyField: Bool {
        replacingKey || model.keySource == nil
    }

    var body: some View {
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
                if model.keySource == nil {
                    Link("Create a key…", destination: Self.createURL)
                } else {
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
            if let message {
                SettingsNote(message, style: succeeded ? Color.statusGood : Color.red)
            }
            Toggle(isOn: $hasExpiry) {
                Text("Remind me before the key expires")
                if hasExpiry {
                    Text("14 days before. Garmin shows the date when you create the key.")
                }
            }
            .onChange(of: hasExpiry) { _, enabled in
                model.update { $0.apiKeyExpiry = enabled ? CalendarDate(expiry, in: .current) : nil }
            }
            if hasExpiry {
                DatePicker("Expires on", selection: $expiry, displayedComponents: .date)
                    .onChange(of: expiry) { _, date in
                        model.update { $0.apiKeyExpiry = CalendarDate(date, in: .current) }
                    }
            }
        } footer: {
            SettingsNote("FitVault downloads your data with this key. It stays in your \(model.vault.lock.isOn ? "locked vault" : "Keychain") and only goes to Garmin.")
        }
        .onAppear {
            if let date = model.settings.apiKeyExpiry {
                hasExpiry = true
                expiry = date.startOfDay(in: .current)
            }
        }
    }

    func save() async {
        await check {
            let validUntil = try await model.saveKey(key)
            key = ""
            replacingKey = false
            return "Saved. Access token valid until \(validUntil.formatted(date: .abbreviated, time: .shortened))."
        }
    }

    func test() async {
        await check {
            let validUntil = try await model.testKey()
            return "Connected. Access token valid until \(validUntil.formatted(date: .abbreviated, time: .shortened))."
        }
    }

    func check(_ work: () async throws -> String) async {
        working = true
        defer { working = false }
        do {
            message = try await work()
            succeeded = true
        } catch {
            message = error.localizedDescription
            succeeded = false
        }
    }
}

struct ConnectWebSection: View {
    @Environment(AppModel.self) private var model
    @State private var now = Date()

    var body: some View {
        let pace = model.connectWebPace(now: now)
        Section {
            SettingsRow(title: "Garmin Connect web", detail: "Adds 15-minute steps and sleep stages") {
                IconTile(symbol: "globe", color: .indigo, size: 28)
            } control: {
                mainControl
            }
            if model.connectWebSigningIn {
                SettingsNote("Waiting for you to sign in in the browser…")
            }
            if let message = model.connectWebMessage {
                SettingsNote(message, style: Color.statusGood)
            }
            if let error = model.connectWebError {
                SettingsNote(error, style: .red)
            }
            ForEach(pace?.throttles.filter(\.isGarmin) ?? [], id: \.reason) { throttle in
                throttleBanner(throttle)
            }
            if let state = model.connectWeb, state.session != .signedOut {
                signInRow(state)
            }
            if model.settings.connectWebEnabled {
                olderDays(pace)
            }
            if let pace {
                details(pace)
            }
        } header: {
            Text("More data (optional)")
        } footer: {
            SettingsNote("This isn't an official API. Garmin can change or block it at any time, and its terms may not allow this use. You sign in on Garmin's page, so FitVault never sees your password.", page: "connect-web")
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

    @ViewBuilder
    var mainControl: some View {
        if model.connectWebSigningIn {
            ProgressView()
                .controlSize(.small)
            Button("Cancel") {
                model.cancelConnectWebSignIn()
            }
        } else if model.connectWeb?.hasSession ?? false {
            Toggle("Download Connect web data", isOn: Binding(
                get: { model.settings.connectWebEnabled },
                set: { value in Task { await model.setConnectWebEnabled(value) } }
            ))
            .labelsHidden()
        } else {
            signInButton("Sign in with Garmin…", prominent: true)
        }
    }

    func signInRow(_ state: ConnectWebState) -> some View {
        SettingsRow(title: signInTitle(state), detail: signInDetail(state), detailStyle: needsSignIn(state) ? AnyShapeStyle(Color.statusWarning) : AnyShapeStyle(.secondary)) {
            if !model.connectWebSigningIn, state.hasSession {
                Button("Sign out") {
                    Task { await model.signOutConnectWeb() }
                }
                .disabled(model.syncing)
                .help(syncingHelp)
                if needsSignIn(state) || state.refreshExpiresSoon() {
                    signInButton("Sign in again…", prominent: needsSignIn(state))
                }
            }
        }
    }

    @ViewBuilder
    func signInButton(_ title: String, prominent: Bool) -> some View {
        let button = Button(title) {
            model.signInConnectWeb()
        }
        .disabled(model.syncing)
        .help(syncingHelp)
        if prominent {
            button.buttonStyle(.borderedProminent)
        } else {
            button
        }
    }

    var syncingHelp: String {
        model.syncing ? "Available when the current sync finishes" : ""
    }

    func needsSignIn(_ state: ConnectWebState) -> Bool {
        switch state.session {
        case .signInRequired, .unreadable:
            return true
        case .signedOut, .signedIn, .coolingDown:
            return false
        }
    }

    func signInTitle(_ state: ConnectWebState) -> String {
        switch state.session {
        case .signedOut: return "Not signed in"
        case .signedIn, .coolingDown: return "Signed in"
        case .signInRequired: return "The sign-in has ended"
        case .unreadable: return "The sign-in couldn't be read"
        }
    }

    func signInDetail(_ state: ConnectWebState) -> String? {
        switch state.session {
        case .signedOut:
            return nil
        case .signedIn, .coolingDown:
            return state.refreshTokenExpiresAt.map { "Until \($0.formatted(date: .abbreviated, time: .omitted)). Renews itself while FitVault syncs." }
        case .signInRequired:
            return "Your other Garmin data keeps syncing."
        case .unreadable(let message):
            return message
        }
    }

    @ViewBuilder
    func olderDays(_ pace: ConnectWebPace?) -> some View {
        Toggle(isOn: Binding(
            get: { model.settings.connectWebRestoreArchived },
            set: { value in model.setRestoreArchived(value) }
        )) {
            Text("Restore archived days")
            Text("Garmin archives this data after a few months. FitVault gets \(model.settings.connectWebRestoresPerDay) archived days back per day.")
        }
        if let pace, let restore = pace.restore {
            let total = restore.restored + restore.waiting + restore.remaining
            if total > 0 {
                VStack(alignment: .leading, spacing: 6) {
                    ProgressView(value: Double(restore.restored), total: Double(total))
                        .accessibilityLabel("Archived days restored")
                    HStack(alignment: .firstTextBaseline) {
                        Text(PaceText.archived(restore))
                        Spacer(minLength: 12)
                        Text(PaceText.finish(pace, restore: restore, now: now))
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
        }
    }

    func details(_ pace: ConnectWebPace) -> some View {
        ExpandingRow(title: "Pace and limits") {
            LabeledContent("Garmin rate limit", value: pace.throttle(.rateLimited) == nil ? "Not limited" : "Limited")
            LabeledContent("Request pace", value: PaceText.requestPace(pace.requestInterval))
            if pace.restore != nil {
                LabeledContent("Restores, last 24 hours", value: restoreQuota(pace))
            }
            if model.syncing, let eta = model.connectWebETA {
                LabeledContent("Current download", value: "About \(PaceText.countdown(eta)) left")
            }
        }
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
}
