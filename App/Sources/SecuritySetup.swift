import FitVaultCore
import SwiftUI

struct SecuritySetupSheet: View {
    var mode: SecuritySetup.Mode = .setUp

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        SecuritySetup(mode: mode) {
            dismiss()
        } done: {
            dismiss()
        }
        .frame(width: 500)
        .interactiveDismissDisabled(model.lockStep != nil)
    }
}

struct SecuritySetup: View {
    enum Mode {
        case setUp
        case lock
        case startOver
    }

    enum Page {
        case password
        case recover
        case words
        case check
        case working
        case done
    }

    var mode: Mode = .setUp
    var showsResult = true
    let cancel: () -> Void
    let done: () -> Void

    @Environment(AppModel.self) private var model
    @State private var page: Page = .password
    @State private var key = BackupKey.random()
    @State private var isNewKey = true
    @State private var password: LockPassword = .password("")
    @State private var touchID = true
    @State private var locks = true
    @State private var checkedWords = false
    @State private var working = false
    @State private var message: String?

    var isPIN: Bool {
        if case .pin = password {
            return true
        }
        return false
    }

    var locksVault: Bool {
        mode == .lock || (mode == .setUp && (locks || isPIN))
    }

    var hasTouchID: Bool {
        model.door.guards.presence.isAvailable
    }

    var body: some View {
        content
            .task {
                findKey()
            }
    }

    @ViewBuilder
    var content: some View {
        switch page {
        case .password:
            NewPasswordForm(
                title: mode == .startOver ? "Choose a new password" : "Set a password or PIN",
                text: text,
                button: "Continue",
                allowsPIN: model.door.guards.pin.isAvailable && (mode != .startOver || model.vault.lock.isOn),
                message: message,
                password: $password,
                cancel: cancel,
                choose: next
            ) {
                if mode != .startOver {
                    options
                }
            }
        case .recover:
            VStack(alignment: .leading, spacing: 16) {
                SheetTitle(title: "Enter your password or recovery words", text: "This Mac doesn't have the key for your backups anymore.")
                UnlockFields(working: working, message: message, button: "Continue", hasPassword: model.settings.backupEncryption?.hasPassword ?? true, cancel: cancel, unlock: recover)
            }
            .padding(20)
        case .words:
            words
        case .check:
            RecoveryWordCheck(words: key.words, button: locksVault ? "Lock" : "Turn on", working: false, message: nil, showWords: showWords) {
                checkedWords = true
                finish()
            }
        case .working:
            progress
        case .done:
            SecurityDone(done: done)
        }
    }

    var text: String {
        switch mode {
        case .setUp: return "One lock for your data on this Mac, your backups and AI apps."
        case .lock: return "It locks your data on this Mac and replaces the password of your backups. Your recovery words stay the same."
        case .startOver: return "New backups use it, with 12 new recovery words."
        }
    }

    @ViewBuilder
    var options: some View {
        VStack(alignment: .leading, spacing: 12) {
            if mode == .setUp, !isPIN {
                Toggle(isOn: $locks) {
                    Text("Ask for it when FitVault starts")
                    Text("This also encrypts your data on this Mac.")
                }
            }
            if locksVault, hasTouchID {
                Toggle(isOn: $touchID) {
                    Text("Unlock with Touch ID")
                    Text("Your \(isPIN ? "PIN" : "password") always works too.")
                }
            }
            if locksVault {
                SettingsNote(model.canChangeLock ? "FitVault syncs and answers AI apps only after you unlock it. Exports and copies that Time Machine already made stay readable." : "Available when the current sync or backup is done.", page: "security")
            }
        }
    }

    var words: some View {
        VStack(alignment: .leading, spacing: 16) {
            SheetTitle(title: isNewKey ? "Save your 12 recovery words" : "Your 12 recovery words", text: "Write them down in order, or put them in a password manager.")
            RecoveryWordsView(words: key.words)
            SettingsNote(isPIN ? "If you forget the PIN or this Mac breaks, only these words open your data. Not even FitVault can help." : "If you lose both the password and these words, nobody can open your data. Not even FitVault.", style: Color.statusWarning)
            SettingsNote("These words belong to FitVault. They aren't a crypto wallet. Never type them into a website.")
            HStack {
                Spacer()
                Button("Back") {
                    page = .password
                }
                .keyboardShortcut(.cancelAction)
                Button("I saved them") {
                    page = .check
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
    }

    var progress: some View {
        VStack(alignment: .leading, spacing: 16) {
            SheetTitle(title: locksVault ? "Locking FitVault" : "Saving your password", text: locksVault ? "This can take a minute. If something goes wrong, your data stays as it is." : "This takes a few seconds.")
            ProgressView(value: model.lockStep.flatMap(LockText.fraction)) {
                Text(model.lockStep.map { LockText.step($0, turningOn: true) } ?? "Saving…")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .progressViewStyle(.linear)
        }
        .padding(20)
    }

    func findKey() {
        guard mode != .startOver, page == .password, model.settings.backupEncryption != nil else {
            return
        }
        do {
            key = try model.encryption.currentKey()
            isNewKey = false
        } catch BackupError.keyMissing {
            page = .recover
        } catch {
            message = error.localizedDescription
        }
    }

    func recover(_ unlock: BackupUnlock) {
        working = true
        message = nil
        let encryption = model.encryption
        Task {
            do {
                try await Task.detached { try encryption.recover(unlock) }.value
                page = .password
                findKey()
            } catch {
                message = error.localizedDescription
            }
            working = false
        }
    }

    func next() {
        message = nil
        if locksVault, !model.canChangeLock {
            message = VaultLockError.busy.localizedDescription
        } else if checkedWords {
            finish()
        } else {
            page = isNewKey ? .words : .check
        }
    }

    func showWords() {
        guard !isNewKey else {
            page = .words
            return
        }
        Task {
            if await Presence.confirm("show your recovery words") {
                page = .words
            }
        }
    }

    func finish() {
        page = .working
        Task {
            do {
                if locksVault {
                    try await model.turnLockOn(LockSetup(password: password, newKey: isNewKey ? key : nil, touchID: touchID && hasTouchID))
                } else {
                    try await model.setPassword(password, newKey: isNewKey ? key : nil)
                }
                if showsResult {
                    page = .done
                } else {
                    done()
                }
            } catch {
                message = error as? VaultLockError == .cancelled ? "Nothing was changed, because Touch ID was cancelled." : error.localizedDescription
                page = .password
            }
        }
    }
}

struct SecurityDone: View {
    @Environment(AppModel.self) private var model

    let done: () -> Void

    var isLocked: Bool {
        model.vault.lock.isOn
    }

    var others: [BackupPlace] {
        model.settings.backupPlaces.filter { $0.kind.leavesThisMac && !$0.encrypted }
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    HStack(spacing: 12) {
                        IconTile(symbol: "lock.fill", color: .blue, size: 36)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(isLocked ? "FitVault is locked for other programs" : "Your backups have a password")
                                .font(.headline)
                            Text(isLocked ? "It asks you to unlock it the next time it starts." : "Places you add from now on are encrypted unless you turn it off for one of them.")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                if isLocked {
                    Section {
                        ReadableCopiesRows()
                    }
                } else if !others.isEmpty {
                    Section {
                        SettingsRow(title: "\(BackupText.list(others.map(\.name))) \(others.count == 1 ? "isn't" : "aren't") encrypted yet", detail: "FitVault can encrypt the backups there from now on.") {
                            Button("Encrypt") {
                                let places = others
                                Task { await model.encryptBackups(in: places) }
                            }
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .frame(maxHeight: 600)
            .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Done", action: done)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(16)
        }
    }
}

enum LockText {
    static func step(_ step: LockSwitch.Step, turningOn: Bool) -> String {
        switch step {
        case .confirming: return turningOn ? "Preparing your lock…" : "Checking…"
        case .activityFiles(let done, let total): return "\(turningOn ? "Encrypting" : "Copying") activity files, \(done) of \(total)"
        case .database: return turningOn ? "Encrypting your data…" : "Copying your data…"
        case .finishing: return "Finishing…"
        }
    }

    static func fraction(_ step: LockSwitch.Step) -> Double? {
        if case .activityFiles(let done, let total) = step {
            return Double(done) / Double(max(total, 1))
        }
        return nil
    }
}
