import FitVaultCore
import SwiftUI

struct LockSheet: View {
    enum Page {
        case overview
        case setUp
        case recover
        case check([String])
        case words([String])
        case working
        case done
    }

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var page: Page = .overview
    @State private var working = false
    @State private var message: String?

    var body: some View {
        Group {
            switch page {
            case .overview: overview
            case .setUp:
                EncryptionSetup(key: .random()) {
                    page = .overview
                } done: {
                    model.reloadSettings()
                    lock()
                }
            case .recover: recover
            case .check(let words):
                RecoveryWordCheck(words: words, button: "Lock", working: false, message: message) {
                    show(words)
                } done: {
                    lock()
                }
            case .words(let words):
                VStack(alignment: .leading, spacing: 16) {
                    SheetTitle(title: "Your 12 recovery words", text: "Write them down in order, or put them in a password manager.")
                    RecoveryWordsView(words: words)
                    HStack {
                        Spacer()
                        Button("I saved them") {
                            page = .check(words)
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
                .padding(20)
            case .working: progress
            case .done: done
            }
        }
        .frame(width: 500)
        .interactiveDismissDisabled(model.lockStep != nil)
    }

    var overview: some View {
        VStack(alignment: .leading, spacing: 18) {
            SheetTitle(title: "Lock your vault", text: "FitVault encrypts your data on this Mac. Other programs, like an AI app that runs commands, can't read it anymore.")
            VStack(alignment: .leading, spacing: 12) {
                ExplanationRow(symbol: "touchid", title: "You unlock it once each time FitVault starts", text: "With Touch ID or your Mac password. Until then, FitVault doesn't sync or answer AI apps.")
                ExplanationRow(symbol: "terminal", title: "The fitvault command goes through the app", text: "Exports need your Allow. Your Garmin key, restores and backup places can only be changed in the app.")
                ExplanationRow(symbol: "key", title: "Your recovery words open it too", text: "Keep them safe. Without them or your passphrase, nobody can open your vault if this Mac breaks.")
                ExplanationRow(symbol: "eye", title: "Some things stay readable", text: "Your exports, copies that Time Machine already made, and what AI apps already read.")
            }
            if let message {
                SettingsNote(message, style: Color.statusWarning)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                Button("Continue", action: start)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.canChangeLock)
            }
        }
        .padding(20)
    }

    var recover: some View {
        VStack(alignment: .leading, spacing: 16) {
            SheetTitle(title: "Enter your passphrase or recovery words", text: "This Mac doesn't have the key for your backups anymore.")
            UnlockFields(working: working, message: message, button: "Continue") {
                message = nil
                page = .overview
            } unlock: { unlock in
                recover(unlock)
            }
        }
        .padding(20)
    }

    var progress: some View {
        VStack(alignment: .leading, spacing: 16) {
            SheetTitle(title: "Locking your vault", text: "This can take a minute. If something goes wrong, your data stays as it is.")
            ProgressView(value: model.lockStep.flatMap(LockText.fraction)) {
                Text(model.lockStep.map { LockText.step($0, turningOn: true) } ?? "Finishing…")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .progressViewStyle(.linear)
        }
        .padding(20)
    }

    var done: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    HStack(spacing: 12) {
                        IconTile(symbol: "lock.fill", color: .blue, size: 36)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Your vault lock is on")
                                .font(.headline)
                            Text("FitVault asks you to unlock it the next time it starts.")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                Section {
                    ReadableCopiesRows()
                }
            }
            .formStyle(.grouped)
            .frame(maxHeight: 600)
            .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Done") {
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
            .padding(16)
        }
    }

    func start() {
        message = nil
        guard model.settings.backupEncryption != nil else {
            page = .setUp
            return
        }
        do {
            page = .check(try BackupEncryption(vault: model.vault).currentKey().words)
        } catch BackupError.keyMissing {
            page = .recover
        } catch {
            message = error.localizedDescription
        }
    }

    func show(_ words: [String]) {
        Task {
            if await Presence.confirm("show your recovery words") {
                page = .words(words)
            }
        }
    }

    func recover(_ unlock: BackupUnlock) {
        working = true
        message = nil
        let encryption = BackupEncryption(vault: model.vault)
        Task {
            do {
                try await Task.detached { try encryption.recover(unlock) }.value
                start()
            } catch {
                message = error.localizedDescription
            }
            working = false
        }
    }

    func lock() {
        message = nil
        page = .working
        Task {
            do {
                try await model.turnLockOn()
                page = .done
            } catch {
                message = error as? VaultLockError == .cancelled ? "Nothing was changed, because Touch ID was cancelled." : error.localizedDescription
                page = .overview
            }
        }
    }
}

struct RecoveryWordCheck: View {
    let words: [String]
    let button: String
    let working: Bool
    let message: String?
    let showWords: () -> Void
    let done: () -> Void

    @State private var asked: [Int]
    @State private var answers = ["", ""]
    @State private var mistake: String?

    init(words: [String], button: String, working: Bool, message: String?, showWords: @escaping () -> Void, done: @escaping () -> Void) {
        self.words = words
        self.button = button
        self.working = working
        self.message = message
        self.showWords = showWords
        self.done = done
        _asked = State(initialValue: Array(words.indices.shuffled().prefix(2)).sorted())
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SheetTitle(title: "Check your recovery words", text: "Enter two of them from what you saved.")
            Grid(alignment: .leadingFirstTextBaseline, verticalSpacing: 10) {
                ForEach(asked.indices, id: \.self) { index in
                    GridRow {
                        Text("Word \(asked[index] + 1)")
                        TextField("Word \(asked[index] + 1)", text: $answers[index])
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                            .autocorrectionDisabled()
                            .frame(width: 220)
                    }
                }
            }
            if let message = mistake ?? message {
                SettingsNote(message, style: Color.statusWarning)
            }
            HStack {
                if working {
                    ProgressView()
                        .controlSize(.small)
                }
                Spacer()
                Button("Show the words again", action: showWords)
                    .keyboardShortcut(.cancelAction)
                Button(button, action: check)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(answers.contains { $0.trimmingCharacters(in: .whitespaces).isEmpty } || working)
            }
        }
        .padding(20)
    }

    func check() {
        for (position, answer) in zip(asked, answers) where RecoveryWords.completed(answer) != words[position] {
            mistake = "That isn't word \(position + 1). Check what you saved."
            return
        }
        mistake = nil
        done()
    }
}
