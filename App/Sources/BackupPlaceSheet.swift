import AppKit
import FitVaultCore
import SwiftUI

struct BackupPlaceSheet: View {
    enum Step: Equatable {
        case kinds
        case form
        case encryption
    }

    enum Outcome: Equatable {
        case passed(String)
        case failed(String, serverChanged: Bool)
    }

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var original: BackupPlace?
    var forRestore = false
    let saved: (BackupPlace) -> Void

    @State private var step: Step
    @State private var place: BackupPlace
    @State private var secret = ""
    @State private var usesKeyFile: Bool
    @State private var working: String?
    @State private var outcome: Outcome?
    @State private var suggestedAddress: String?
    @State private var routers: [BackupNetwork] = []
    @State private var confirmsRemoval = false
    @State private var task: Task<Void, Never>?

    init(original: BackupPlace? = nil, forRestore: Bool = false, saved: @escaping (BackupPlace) -> Void) {
        self.original = original
        self.forRestore = forRestore
        self.saved = saved
        _step = State(initialValue: original == nil ? .kinds : .form)
        _place = State(initialValue: original ?? BackupPlace(kind: .folder, encrypted: true))
        _usesKeyFile = State(initialValue: original?.keyFile != nil)
    }

    var body: some View {
        Group {
            switch step {
            case .kinds:
                BackupKindChooser(existing: model.settings.backupPlaces, choose: choose) {
                    dismiss()
                }
            case .form:
                form
            case .encryption:
                EncryptionSetup(key: .random()) {
                    step = .form
                } done: {
                    model.reloadSettings()
                    save()
                }
            }
        }
        .frame(width: 500)
        .onDisappear {
            task?.cancel()
        }
    }

    var form: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    HStack(spacing: 12) {
                        IconTile(symbol: place.symbol, color: place.color, size: 36)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(original?.name ?? place.kind.title)
                                .font(.headline)
                            Text(BackupKindChooser.detail(place.kind))
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                if original != nil {
                    statusSection
                }
                if original == nil {
                    connectionSection
                }
                if !forRestore {
                    scheduleSection
                    encryptionSection
                }
                if original != nil {
                    connectionSection
                }
            }
            .formStyle(.grouped)
            .disabled(working != nil)
            .frame(minHeight: 200, maxHeight: 600)
            .fixedSize(horizontal: false, vertical: true)
            footer
        }
        .task {
            routers = BackupNetwork.current()
        }
        .confirmationDialog("Stop backing up to \(place.name)?", isPresented: $confirmsRemoval) {
            Button("Remove place", role: .destructive) {
                model.removePlace(place)
                dismiss()
            }
        } message: {
            Text("The backups that are already there stay. You can add the place again to restore them.")
        }
    }

    @ViewBuilder
    var statusSection: some View {
        let state = model.backupState[place.id]
        Section {
            if let problem = state.problem {
                SettingsNote(problem.message, style: problem.kind == .waiting ? AnyShapeStyle(.secondary) : AnyShapeStyle(Color.statusWarning))
            }
            LabeledContent("Last backup", value: state.lastSuccessAt.map { BackupText.short($0) } ?? "None yet")
            if let count = state.backups {
                LabeledContent("Stored", value: "\(count) \(count == 1 ? "backup" : "backups"), \(BackupText.size(state.bytes ?? 0))")
            }
            if let checked = state.checkedAt {
                LabeledContent("Checked", value: "\(BackupText.day(checked)), opened again without problems")
            }
            HStack {
                if let folder {
                    Button("Show in Finder") {
                        NSWorkspace.shared.open(folder)
                    }
                }
                Spacer()
                Button("Back up now") {
                    let id = place.id
                    Task { await model.backUp([id]) }
                    dismiss()
                }
                .disabled(model.backingUp || model.restoringBackup || model.database == nil || hasChanges)
            }
        }
    }

    var folder: URL? {
        switch place.kind {
        case .thisMac: return model.vault.paths.backups
        case .folder: return place.path.map { URL(fileURLWithPath: $0, isDirectory: true) }
        case .iCloudDrive: return BackupConnector.iCloudDrive.appendingPathComponent("FitVault", isDirectory: true)
        default: return nil
        }
    }

    @ViewBuilder
    var connectionSection: some View {
        switch place.kind {
        case .thisMac:
            EmptyView()
        case .folder:
            Section {
                nameField
                LabeledContent("Folder") {
                    HStack {
                        Text(place.path.map { AppLocation.display(URL(fileURLWithPath: $0)) } ?? "Not chosen")
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .foregroundStyle(.secondary)
                        Button("Choose…", action: chooseFolder)
                    }
                }
            }
        case .iCloudDrive:
            Section {
                nameField
            } footer: {
                SettingsNote("Backups go to the FitVault folder in iCloud Drive.")
            }
        case .smb:
            Section {
                nameField
                field("Address", \.address, "smb://nas.local/backups")
                secondAddress
                field("User", \.user, "Optional")
                secretField("Password")
            } footer: {
                SettingsNote("Best is a user on the NAS that can only open the backup folder.")
            }
        case .sftp:
            Section {
                nameField
                field("Address", \.address, "nas.local")
                secondAddress
                field("User", \.user, "")
                field("Folder", \.path, "Optional, e.g. backups")
                Picker("Sign in with", selection: $usesKeyFile) {
                    Text("Password").tag(false)
                    Text("SSH key").tag(true)
                }
                if usesKeyFile {
                    LabeledContent("Key") {
                        HStack {
                            Text(place.keyFile.map { AppLocation.display(URL(fileURLWithPath: $0)) } ?? "Not chosen")
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .foregroundStyle(.secondary)
                            Button("Choose…", action: chooseKeyFile)
                        }
                    }
                }
                secretField(usesKeyFile ? "Key passphrase" : "Password", prompt: usesKeyFile ? "Empty if it has none" : nil)
                ForEach(place.serverFingerprints, id: \.self) { fingerprint in
                    LabeledContent("Server key") {
                        Text(fingerprint)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                    }
                }
            }
        case .s3:
            Section {
                nameField
                Picker("Provider", selection: Binding(
                    get: { place.provider ?? .aws },
                    set: { place.provider = $0 }
                )) {
                    ForEach(S3Provider.allCases, id: \.self) { provider in
                        Text(provider.title).tag(provider)
                    }
                }
                if place.provider == .other {
                    field("Address", \.address, "https://s3.example.com")
                }
                if let title = (place.provider ?? .aws).regionTitle {
                    field(title, \.region, (place.provider ?? .aws).regionExample)
                }
                field("Bucket", \.bucket, "")
                field("Folder", \.path, "Optional")
                field("Key ID", \.user, "")
                secretField("Secret key")
            } footer: {
                SettingsNote(place.provider == .google ? "Create an HMAC key under Cloud Storage › Settings › Interoperability." : "Best is a key that can only open this bucket.")
            }
        case .webdav:
            Section {
                nameField
                field("Address", \.address, "https://cloud.example.com")
                field("User", \.user, "")
                secretField("Password")
                field("Folder", \.path, "Optional")
            } footer: {
                SettingsNote("For Nextcloud, the address you open in the browser is enough. Create an app password there under Settings › Security.")
            }
        case .googleDrive, .oneDrive, .dropbox:
            Section {
                nameField
                LabeledContent("Account") {
                    Button(secret.isEmpty && original == nil ? "Sign in…" : "Sign in again…", action: signIn)
                }
            } footer: {
                SettingsNote("Your browser opens. FitVault can only see the files it saves there itself.")
            }
        }
    }

    var nameField: some View {
        TextField("Name", text: $place.name, prompt: Text(place.kind.title))
    }

    @ViewBuilder
    var secondAddress: some View {
        TextField(text: text(\.secondAddress), prompt: Text("Optional")) {
            Text("Second address")
            Text("Used when the first one fails, for example over a VPN")
        }
        if let suggestedAddress, (place.secondAddress ?? "").isEmpty {
            HStack {
                SettingsNote("Names ending in .local only work at home. \(suggestedAddress) also works over a VPN.")
                Button("Use it") {
                    place.secondAddress = suggestedAddress
                }
            }
        }
    }

    func text(_ path: WritableKeyPath<BackupPlace, String?>) -> Binding<String> {
        Binding(
            get: { place[keyPath: path] ?? "" },
            set: { value in
                place[keyPath: path] = value.isEmpty ? nil : value
                outcome = nil
            }
        )
    }

    func field(_ title: String, _ path: WritableKeyPath<BackupPlace, String?>, _ prompt: String) -> some View {
        TextField(title, text: text(path), prompt: Text(prompt))
            .autocorrectionDisabled()
    }

    func secretField(_ title: String, prompt: String? = nil) -> some View {
        SecureField(title, text: $secret, prompt: Text(prompt ?? (original == nil ? "" : "Unchanged")))
            .onChange(of: secret) {
                outcome = nil
            }
    }

    @ViewBuilder
    var scheduleSection: some View {
        Section {
            Picker("Back up", selection: $place.schedule) {
                ForEach(BackupSchedule.allCases, id: \.self) { schedule in
                    Text(schedule.title).tag(schedule)
                }
            }
            if place.kind.isNearby, !routers.isEmpty || place.networks != nil {
                networkRows
            }
            stepper("Daily backups to keep", in: 1...60, value: Binding(
                get: { place.keepDaily ?? model.settings.backupDailyRetention },
                set: { place.keepDaily = $0 }
            ))
            stepper("Weekly backups to keep", in: 0...104, value: Binding(
                get: { place.keepWeekly ?? model.settings.backupWeeklyRetention },
                set: { place.keepWeekly = $0 }
            ))
        }
    }

    @ViewBuilder
    var networkRows: some View {
        Picker("When", selection: Binding(
            get: { place.networks != nil },
            set: { place.networks = $0 ? named(routers) : nil }
        )) {
            Text("Whenever it can be reached").tag(false)
            Text("Only on networks I choose").tag(true)
        }
        if let networks = place.networks {
            ForEach(networks) { network in
                LabeledContent(network.name) {
                    Button("Remove") {
                        place.networks?.removeAll { $0.id == network.id }
                    }
                }
            }
            let missing = routers.filter { router in !networks.contains { $0.id == router.id } }
            if !missing.isEmpty {
                Button("Add this network") {
                    place.networks = networks + named(missing)
                }
            }
            SettingsNote("A network is recognized by its router. Over a VPN from elsewhere, this place waits.")
        }
    }

    func named(_ networks: [BackupNetwork]) -> [BackupNetwork] {
        networks.map { BackupNetwork(id: $0.id, name: "\($0.name), added \(BackupText.day(Date()))") }
    }

    func stepper(_ title: String, in range: ClosedRange<Int>, value: Binding<Int>) -> some View {
        LabeledContent(title) {
            HStack(spacing: 8) {
                Text("\(value.wrappedValue)")
                    .monospacedDigit()
                Stepper(title, value: value, in: range)
                    .labelsHidden()
            }
        }
    }

    @ViewBuilder
    var encryptionSection: some View {
        Section {
            Toggle("Encrypt backups in this place", isOn: $place.encrypted)
                .disabled(model.vault.lock.isOn)
        } footer: {
            if model.vault.lock.isOn {
                SettingsNote("Backups are always encrypted with the vault lock on.")
            } else if place.encrypted, model.settings.backupEncryption == nil {
                SettingsNote("Next, you choose a passphrase and get 12 recovery words.")
            } else if !place.encrypted, place.kind.leavesThisMac {
                SettingsNote("Not encrypted: anyone who can open this place can read your health data.", style: Color.statusWarning)
            } else if place.kind == .thisMac, !place.encrypted {
                SettingsNote("Your data on this Mac is readable anyway, so encrypting these copies adds little. FileVault protects both.")
            }
        }
    }

    var footer: some View {
        VStack(alignment: .leading, spacing: 10) {
            status
            HStack {
                if let original, original.kind != .thisMac {
                    Button("Remove…", role: .destructive) {
                        confirmsRemoval = true
                    }
                } else if original == nil {
                    Button("Back") {
                        task?.cancel()
                        working = nil
                        outcome = nil
                        step = .kinds
                    }
                }
                Spacer()
                Button("Cancel", role: .cancel) {
                    task?.cancel()
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                if place.kind != .thisMac {
                    Button(outcome == nil ? "Test" : "Test again", action: test)
                        .disabled(!isComplete || working != nil)
                }
                Button(original == nil ? "Add" : "Save", action: commit)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!isComplete || working != nil || (original != nil && !hasChanges))
            }
        }
        .padding(16)
    }

    @ViewBuilder
    var status: some View {
        if let working {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text(working)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        } else {
            switch outcome {
            case .passed(let text):
                Label(text, systemImage: "checkmark.circle.fill")
                    .font(.callout)
                    .foregroundStyle(Color.statusGood)
            case .failed(let text, let serverChanged):
                HStack(alignment: .firstTextBaseline) {
                    Label(text, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(Color.statusWarning)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                    if serverChanged {
                        Spacer()
                        Button("Set up again") {
                            save(startsOver: true)
                        }
                        .help("Only if you replaced the server or disk yourself")
                    }
                }
            case nil:
                EmptyView()
            }
        }
    }

    var isComplete: Bool {
        func filled(_ values: String?...) -> Bool {
            values.allSatisfy { !($0 ?? "").trimmingCharacters(in: .whitespaces).isEmpty }
        }
        let hasSecret = original != nil || !secret.isEmpty
        switch place.kind {
        case .thisMac, .iCloudDrive: return true
        case .folder: return filled(place.path)
        case .smb: return filled(place.address) && (!filled(place.user) || hasSecret)
        case .sftp: return filled(place.address, place.user) && (usesKeyFile ? filled(place.keyFile) : hasSecret)
        case .s3:
            let provider = place.provider ?? .aws
            return filled(place.bucket, place.user) && hasSecret && (provider != .other || filled(place.address)) && (provider.regionTitle == nil || provider == .other || filled(place.region))
        case .webdav: return filled(place.address, place.user) && hasSecret
        case .googleDrive, .oneDrive, .dropbox: return hasSecret
        }
    }

    var hasChanges: Bool {
        guard let original else {
            return true
        }
        return cleaned != original || !secret.isEmpty
    }

    var cleaned: BackupPlace {
        var place = place
        let name = place.name.trimmingCharacters(in: .whitespaces)
        place.name = name.isEmpty ? place.kind.title : name
        if !usesKeyFile {
            place.keyFile = nil
        }
        if place.kind == .s3 {
            place.provider = place.provider ?? .aws
        }
        if place.networks?.isEmpty == true {
            place.networks = nil
        }
        if let original, !place.connects(like: original), place.address != original.address || place.secondAddress != original.secondAddress {
            place.hostKeys = nil
        }
        return place
    }

    func choose(_ kind: BackupPlace.Kind) {
        place = BackupPlace(id: place.id, kind: kind, encrypted: true)
        secret = ""
        usesKeyFile = false
        outcome = nil
        suggestedAddress = nil
        if kind == .s3 {
            place.provider = .aws
        }
        if kind == .folder {
            chooseFolder()
            guard place.path != nil else {
                return
            }
        }
        step = .form
    }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Use for backups"
        panel.directoryURL = place.path.map { URL(fileURLWithPath: $0, isDirectory: true) }
        guard panel.runModal() == .OK, let url = panel.url else {
            return
        }
        if place.name == place.kind.title || place.path.map({ URL(fileURLWithPath: $0).lastPathComponent }) == place.name {
            place.name = url.lastPathComponent
        }
        place.path = url.path
        outcome = nil
    }

    func chooseKeyFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.showsHiddenFiles = true
        panel.directoryURL = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".ssh", isDirectory: true)
        guard panel.runModal() == .OK, let url = panel.url else {
            return
        }
        place.keyFile = url.path
        outcome = nil
    }

    func run(_ title: String, _ work: @escaping () async throws -> Void) {
        working = title
        outcome = nil
        task = Task {
            do {
                try await work()
            } catch is CancellationError {
                outcome = nil
            } catch {
                if !Task.isCancelled {
                    outcome = .failed(error.localizedDescription, serverChanged: original != nil && BackupPlaces.isServerChanged(error))
                }
            }
            working = nil
        }
    }

    func signIn() {
        let places = BackupPlaces(vault: model.vault)
        let kind = place.kind
        run("Waiting for the browser…") {
            secret = try await places.signIn(kind) { url in
                _ = await MainActor.run { NSWorkspace.shared.open(url) }
            }
            NSApp.activate(ignoringOtherApps: true)
            outcome = .passed("Signed in.")
        }
    }

    func test() {
        let places = BackupPlaces(vault: model.vault)
        let candidate = cleaned
        let secret = secret.isEmpty ? nil : secret
        run("Testing…") {
            let tested = try await places.test(candidate, secret: secret)
            place.hostKeys = tested.hostKeys
            place.address = tested.address
            suggestedAddress = await places.suggestedSecondAddress(tested)
            outcome = .passed("Test passed: wrote, read and deleted a file.")
        }
    }

    func commit() {
        if place.encrypted, !forRestore, model.settings.backupEncryption == nil {
            guard original == nil, place.kind != .thisMac else {
                step = .encryption
                return
            }
            let places = BackupPlaces(vault: model.vault)
            let candidate = cleaned
            let secret = secret.isEmpty ? nil : secret
            run("Testing…") {
                let tested = try await places.test(candidate, secret: secret)
                place.hostKeys = tested.hostKeys
                place.address = tested.address
                step = .encryption
            }
            return
        }
        save()
    }

    func save(startsOver: Bool = false) {
        step = .form
        var candidate = cleaned
        if startsOver {
            candidate.hostKeys = nil
        }
        if !startsOver, let original, secret.isEmpty, candidate.connects(like: original) {
            let changed = candidate
            model.update { $0.setBackupPlace(changed) }
            saved(changed)
            dismiss()
            return
        }
        let moved = original.map { !candidate.connects(like: $0) } ?? false
        if moved {
            candidate.root = nil
        }
        let places = BackupPlaces(vault: model.vault)
        let ready = candidate
        let secret = secret.isEmpty ? nil : secret
        run(original == nil ? "Adding…" : "Saving…") {
            let result = try await places.save(ready, secret: secret, startsOver: startsOver || moved)
            saved(result)
            dismiss()
        }
    }
}

struct BackupKindChooser: View {
    let existing: [BackupPlace]
    let choose: (BackupPlace.Kind) -> Void
    let cancel: () -> Void

    struct KindGroup: Identifiable {
        let title: String
        let kinds: [BackupPlace.Kind]

        var id: String { title }

        var available: [BackupPlace.Kind] {
            kinds.filter(\.isAvailable)
        }
    }

    static let groups = [
        KindGroup(title: "Near you", kinds: [.folder, .smb, .iCloudDrive]),
        KindGroup(title: "Your cloud account", kinds: [.googleDrive, .oneDrive, .dropbox]),
        KindGroup(title: "Storage and servers", kinds: [.s3, .webdav, .sftp]),
    ]

    static func detail(_ kind: BackupPlace.Kind) -> String {
        switch kind {
        case .thisMac: return "Always there, next to your data"
        case .folder: return "USB disk, any folder"
        case .smb: return "Shared folder (SMB)"
        case .iCloudDrive: return "No sign-in needed"
        case .googleDrive, .oneDrive, .dropbox: return "Sign in with your browser"
        case .s3: return "AWS, Google Cloud, B2, R2…"
        case .webdav: return "Nextcloud, ownCloud…"
        case .sftp: return "Any SSH server"
        }
    }

    var hasAccounts: Bool {
        BackupPlace.Kind.allCases.contains { $0.needsBrowser && $0.isAvailable }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Where should backups go?")
                    .font(.title3.weight(.semibold))
                Text("You can add as many as you like.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            ForEach(Self.groups) { group in
                if !group.available.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(group.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8, alignment: .top), count: 3), spacing: 8) {
                            ForEach(group.available, id: \.self) { kind in
                                tile(kind)
                            }
                        }
                    }
                }
            }
            if !hasAccounts {
                SettingsNote("For Google Drive, OneDrive, Dropbox or Proton Drive, choose \"Folder or disk\" and pick the folder their Mac app keeps in sync.")
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: cancel)
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
    }

    func isUsed(_ kind: BackupPlace.Kind) -> Bool {
        kind == .iCloudDrive && existing.contains { $0.kind == .iCloudDrive }
    }

    func tile(_ kind: BackupPlace.Kind) -> some View {
        let sample = BackupPlace(kind: kind)
        let missing = kind == .iCloudDrive && !BackupConnector.hasICloudDrive
        let used = isUsed(kind)
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return Button {
            choose(kind)
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                IconTile(symbol: sample.symbol, color: sample.color, size: 28)
                Text(kind.title)
                    .fontWeight(.medium)
                Text(used ? "Already added" : (missing ? "Off on this Mac" : Self.detail(kind)))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(10)
            .frame(maxWidth: .infinity, minHeight: 92, alignment: .topLeading)
            .background(shape.fill(Color.primary.opacity(0.04)))
            .overlay(shape.strokeBorder(Color.primary.opacity(0.1)))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .disabled(used || missing)
        .opacity(used || missing ? 0.5 : 1)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}
