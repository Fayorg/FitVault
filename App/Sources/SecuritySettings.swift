import FitVaultCore
import SwiftUI

struct SecuritySettings: View {
    enum Sheet: String, Identifiable {
        case setUp
        case change
        case words
        case enterKey
        case startOver
        case turnOff

        var id: String { rawValue }
    }

    @Environment(AppModel.self) private var model
    @State private var sheet: Sheet?
    @State private var hasKey = true
    @State private var fileVaultOff = false
    @State private var confirmsStartOver = false
    @State private var changingTouchID = false
    @State private var message: String?

    var isOn: Bool {
        model.vault.lock.isOn
    }

    var header: BackupKeyHeader? {
        model.settings.backupEncryption
    }

    var name: String {
        if case .pin = model.door.method?.kind {
            return "PIN"
        }
        return "password"
    }

    var hasTouchID: Bool {
        model.door.guards.presence.isAvailable
    }

    var body: some View {
        Form {
            PaneHeader(pane: .security, title: isOn ? "FitVault is locked with a \(name)" : "FitVault isn't locked", text: summary) {
                if !isOn {
                    Button(header == nil ? "Set a password…" : "Lock FitVault…") {
                        sheet = .setUp
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.lockStep != nil)
                }
            }
            if header != nil {
                if !hasKey {
                    Section {
                        SettingsRow(title: "The key for your backups is missing", detail: "This Mac can't make encrypted backups until you enter the password or recovery words.") {
                            IconTile(symbol: "exclamationmark.triangle.fill", color: .orange, size: 28)
                        } control: {
                            Button("Enter…") {
                                sheet = .enterKey
                            }
                        }
                    }
                }
                access
            }
            protection
            if isOn {
                Section {
                    ReadableCopiesRows()
                }
                Section {
                    SettingsRow(title: "Turn off the lock", detail: "Your data on this Mac goes back to how it was. Your backups stay encrypted.") {
                        Button("Turn off…") {
                            sheet = .turnOff
                        }
                        .disabled(!model.canChangeLock)
                    }
                }
            }
        }
        .task(id: isOn) {
            model.reloadSettings()
            model.door.check()
            checkKey()
            if !isOn {
                fileVaultOff = await Task.detached { FileVault.isOff() }.value
            }
        }
        .sheet(item: $sheet, onDismiss: checkKey) { sheet in
            switch sheet {
            case .setUp: SecuritySetupSheet(mode: header == nil ? .setUp : .lock)
            case .change: ChangePasswordSheet()
            case .words: RecoveryWordsSheet()
            case .enterKey: EnterKeySheet()
            case .startOver: StartOverSheet()
            case .turnOff: TurnOffSheet()
            }
        }
        .confirmationDialog("Start over with new words?", isPresented: $confirmsStartOver) {
            Button("Start over") {
                sheet = .startOver
            }
        } message: {
            Text("You get 12 new recovery words and choose a new \(name). Backups made until now still need the old ones, so keep those.")
        }
    }

    var summary: String {
        if isOn {
            return model.door.method?.touchID == true ? "It asks for Touch ID or your \(name) each time it starts." : "It asks for your \(name) each time it starts."
        }
        return header == nil ? "Set a password or PIN. It locks your data, your backups and what AI apps can see." : "Your password only protects your backups. Lock the data on this Mac with it too."
    }

    var access: some View {
        Section {
            SettingsRow(title: name == "PIN" ? "PIN" : "Password", detail: passwordDetail) {
                Button(isOn || header?.hasPassword == true ? "Change…" : "Set…") {
                    sheet = .change
                }
                .disabled(!hasKey)
            }
            if isOn {
                Toggle(isOn: Binding(get: { model.door.method?.touchID == true }, set: { value in Task { await setTouchID(value) } })) {
                    Text("Unlock with Touch ID")
                    Text(hasTouchID ? "Your \(name) always works too." : "Touch ID isn't available on this Mac right now.")
                }
                .disabled(changingTouchID || (!hasTouchID && model.door.method?.touchID != true))
            }
            SettingsRow(title: "Recovery words", detail: wordsDetail) {
                Button("Show…") {
                    sheet = .words
                }
                .disabled(!hasKey)
            }
            SettingsRow(title: "New words", detail: "If someone else saw your words or \(name)") {
                Button("Start over…") {
                    confirmsStartOver = true
                }
            }
        } footer: {
            if let message {
                SettingsNote(message, style: Color.statusWarning)
            }
        }
    }

    var passwordDetail: String {
        if isOn {
            return name == "PIN" ? "Opens FitVault on this Mac. Backups open on another Mac with your recovery words." : "Opens FitVault and your backups."
        }
        return header?.hasPassword == true ? "Opens your backups on another Mac." : "Not set. Your backups open on another Mac with your recovery words only."
    }

    var wordsDetail: String {
        let saved = model.settings.recoveryWordsSavedAt.map { "Saved \(BackupText.day($0)). " } ?? ""
        return "\(saved)They open everything if you forget your \(name)."
    }

    var protection: some View {
        Section {
            SettingsRow(title: "Data on this Mac", detail: dataDetail) {
                IconTile(symbol: "internaldrive.fill", color: .blue, size: 28)
            } control: {
                ProtectionMark(isOn: isOn)
            }
            SettingsRow(title: "Backups", detail: backupsDetail) {
                IconTile(symbol: SettingsPane.backups.symbol, color: SettingsPane.backups.color, size: 28)
            } control: {
                ProtectionMark(isOn: header != nil && model.settings.backupPlaces.allSatisfy(\.encrypted))
            }
            SettingsRow(title: "AI apps", detail: aiDetail) {
                IconTile(symbol: SettingsPane.aiApps.symbol, color: SettingsPane.aiApps.color, size: 28)
            } control: {
                ProtectionMark(isOn: isOn)
            }
            if isOn {
                Toggle(isOn: Binding(get: { model.settings.confirmsAllow }, set: { value in Task { await setConfirmsAllow(value) } })) {
                    Text("Use Touch ID to allow AI requests")
                    Text("FitVault asks for Touch ID or your Mac password after you click Allow. For AI apps that can control your mouse.")
                }
            }
        } header: {
            Text("What it protects")
        } footer: {
            if !isOn, fileVaultOff {
                SettingsNote("FileVault is off, so anyone with this Mac in their hands could read your data. Turn it on in System Settings › Privacy & Security.", style: Color.statusWarning, page: "security")
            } else {
                SettingsNote(isOn ? "Exports and what AI apps already read stay readable." : "FileVault protects your data while this Mac is off, but not from programs you run.", page: "security")
            }
        }
    }

    var dataDetail: String {
        isOn ? "Encrypted. Only the FitVault app can open it, after you unlock it." : "Not encrypted. Programs you run can read it."
    }

    var backupsDetail: String {
        guard header != nil else {
            return "Not encrypted."
        }
        let readable = model.settings.backupPlaces.filter { !$0.encrypted }.map(\.name)
        return readable.isEmpty ? "New backups are encrypted in every place." : "Not encrypted in \(BackupText.list(readable)). Change it in Backups."
    }

    var aiDetail: String {
        if isOn {
            return "They always ask you first, also when they run commands."
        }
        return model.settings.askBeforeAI ? "They ask you first, but one that runs commands could still open the files." : "They can read everything without asking."
    }

    func checkKey() {
        guard header != nil else {
            hasKey = true
            return
        }
        do {
            _ = try model.encryption.currentKey()
            hasKey = true
        } catch BackupError.keyMissing {
            hasKey = false
        } catch {
            message = error.localizedDescription
        }
    }

    func setTouchID(_ value: Bool) async {
        changingTouchID = true
        message = nil
        do {
            try await model.setTouchID(value)
        } catch VaultLockError.cancelled {
        } catch {
            message = error.localizedDescription
        }
        changingTouchID = false
    }

    func setConfirmsAllow(_ value: Bool) async {
        if !value, await !Presence.confirm("allow AI requests with a click") {
            return
        }
        model.update { $0.confirmsAllow = value }
    }
}

struct ProtectionMark: View {
    let isOn: Bool

    var body: some View {
        Label(isOn ? "Locked" : "Open", systemImage: isOn ? "lock.fill" : "lock.open")
            .labelStyle(.titleAndIcon)
            .foregroundStyle(isOn ? AnyShapeStyle(Color.statusGood) : AnyShapeStyle(.secondary))
    }
}

struct ChangePasswordSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var confirmed = false

    var body: some View {
        Group {
            if model.vault.lock.isOn, !confirmed {
                ConfirmView(title: "Change your password or PIN", text: "Unlock first, so FitVault knows it's you.", button: "Continue", reason: "change how FitVault is locked") {
                    dismiss()
                } confirm: { way in
                    try await model.door.confirm(way)
                    confirmed = true
                }
            } else {
                ChangePasswordForm(title: model.vault.lock.isOn ? "Choose a new password or PIN" : "Choose a new password", text: text, cancelTitle: "Cancel") {
                    dismiss()
                }
            }
        }
        .frame(width: 500)
    }

    var text: String {
        model.vault.lock.isOn
            ? "Your recovery words stay the same."
            : "Your recovery words stay the same. The new password opens older backups too, once the next backup in a place is done."
    }
}

struct ChangePasswordForm: View {
    let title: String
    let text: String
    let cancelTitle: String
    let done: () -> Void

    @Environment(AppModel.self) private var model
    @State private var password: LockPassword = .password("")
    @State private var working = false
    @State private var message: String?

    var body: some View {
        NewPasswordForm(
            title: title,
            text: text,
            button: "Change",
            cancelTitle: cancelTitle,
            allowsPIN: model.vault.lock.isOn && model.door.guards.pin.isAvailable,
            working: working,
            message: message,
            password: $password,
            cancel: done,
            choose: change
        )
    }

    func change() {
        working = true
        message = nil
        Task {
            do {
                try await model.setPassword(password)
                done()
            } catch {
                message = error.localizedDescription
            }
            working = false
        }
    }
}

struct RecoveryWordsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var words: [String]?
    @State private var message: String?

    var body: some View {
        Group {
            if let words {
                VStack(alignment: .leading, spacing: 16) {
                    SheetTitle(title: "Your 12 recovery words", text: "They open FitVault and your backups without the password. Never type them into a website.")
                    RecoveryWordsView(words: words)
                    HStack {
                        Spacer()
                        Button("Done") {
                            dismiss()
                        }
                        .keyboardShortcut(.defaultAction)
                    }
                }
                .padding(20)
            } else if model.vault.lock.isOn {
                ConfirmView(title: "Show your recovery words", text: "Anyone who sees them can open your data.", button: "Show", reason: "show your recovery words") {
                    dismiss()
                } confirm: { way in
                    try await model.door.confirm(way)
                    words = try model.encryption.currentKey().words
                }
            } else {
                VStack(alignment: .leading, spacing: 16) {
                    SheetTitle(title: "Show your recovery words", text: message ?? "Waiting for Touch ID or your Mac password…")
                    HStack {
                        Spacer()
                        Button("Cancel", role: .cancel) {
                            dismiss()
                        }
                        .keyboardShortcut(.cancelAction)
                    }
                }
                .padding(20)
                .task {
                    guard await Presence.confirm("show your recovery words") else {
                        dismiss()
                        return
                    }
                    do {
                        words = try model.encryption.currentKey().words
                    } catch {
                        message = error.localizedDescription
                    }
                }
            }
        }
        .frame(width: 500)
    }
}

struct EnterKeySheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var working = false
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SheetTitle(title: "Enter your password or recovery words", text: "Then this Mac can make encrypted backups again.")
            UnlockFields(working: working, message: message, button: "Continue", hasPassword: model.settings.backupEncryption?.hasPassword ?? true, cancel: { dismiss() }, unlock: recover)
        }
        .padding(20)
        .frame(width: 500)
    }

    func recover(_ unlock: BackupUnlock) {
        working = true
        message = nil
        let encryption = model.encryption
        Task {
            do {
                try await Task.detached { try encryption.recover(unlock) }.value
                dismiss()
                Task { await model.backUp() }
            } catch {
                message = error.localizedDescription
            }
            working = false
        }
    }
}

struct StartOverSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var confirmed = false

    var body: some View {
        if model.vault.lock.isOn, !confirmed {
            ConfirmView(title: "Start over with new words", text: "Unlock first, so FitVault knows it's you.", button: "Continue", reason: "make new recovery words") {
                dismiss()
            } confirm: { way in
                try await model.door.confirm(way)
                confirmed = true
            }
            .frame(width: 500)
        } else {
            SecuritySetup(mode: .startOver, showsResult: false) {
                dismiss()
            } done: {
                dismiss()
            }
            .frame(width: 500)
        }
    }
}

struct TurnOffSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ConfirmView(
            title: "Turn off the lock?",
            text: "Your data, Garmin key and sign-in go back to how they were. Programs on this Mac can then read them without asking.",
            button: "Turn off",
            reason: "turn off the lock",
            progress: model.lockStep.map { LockText.step($0, turningOn: false) }
        ) {
            dismiss()
        } confirm: { way in
            try await model.turnLockOff(way)
            dismiss()
        }
        .frame(width: 500)
        .interactiveDismissDisabled(model.lockStep != nil)
    }
}

enum FileVault {
    static func isOff() -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/fdesetup")
        process.arguments = ["status"]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else {
            return false
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self).contains("FileVault is Off")
    }
}
