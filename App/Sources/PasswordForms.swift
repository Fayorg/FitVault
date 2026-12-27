import FitVaultCore
import SwiftUI

struct NewPasswordForm<Options: View>: View {
    let title: String
    let text: String
    let button: String
    var cancelTitle = "Cancel"
    var allowsPIN = true
    var working = false
    var message: String?
    @Binding var password: LockPassword
    let cancel: () -> Void
    let choose: () -> Void
    @ViewBuilder var options: Options

    @State private var again = ""
    @State private var revealed = false

    var isPIN: Bool {
        if case .pin = password {
            return true
        }
        return false
    }

    var typed: Binding<String> {
        Binding {
            switch password {
            case .password(let text), .pin(let text): return text
            }
        } set: { text in
            password = isPIN ? .pin(PINText.digits(text)) : .password(text)
        }
    }

    var isValid: Bool {
        isPIN ? LockPassword.isPIN(typed.wrappedValue) : typed.wrappedValue.count >= BackupError.minimumPassphrase
    }

    var name: String {
        isPIN ? "PIN" : "Password"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SheetTitle(title: title, text: text)
            if allowsPIN {
                Picker("Kind", selection: Binding(get: { isPIN }, set: { pick($0) })) {
                    Text("Password").tag(false)
                    Text("PIN").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            Grid(alignment: .leadingFirstTextBaseline, verticalSpacing: 10) {
                GridRow {
                    Text(name)
                        .frame(width: 70, alignment: .leading)
                    field(name, typed)
                }
                GridRow {
                    Text("Again")
                    field("\(name) again", Binding(get: { again }, set: { again = isPIN ? PINText.digits($0) : $0 }))
                }
                GridRow {
                    Color.clear
                        .gridCellUnsizedAxes([.horizontal, .vertical])
                    HStack(spacing: 6) {
                        Text(isPIN ? "4 to 6 digits. 6 is safer." : "At least \(BackupError.minimumPassphrase) characters.")
                            .foregroundStyle(.secondary)
                            .fixedSize()
                        if !isPIN {
                            Button("Suggest one") {
                                let suggestion = RecoveryWords.suggestedPassphrase()
                                password = .password(suggestion)
                                again = suggestion
                                revealed = true
                            }
                            .buttonStyle(.link)
                        }
                        Spacer()
                        Toggle("Show", isOn: $revealed)
                    }
                    .font(.caption)
                }
            }
            if isPIN {
                SettingsNote("A PIN is easy to guess, so it only works on this Mac. On another Mac, your backups open with your 12 recovery words.")
            }
            options
            if let message {
                SettingsNote(message, style: Color.statusWarning)
            } else if !again.isEmpty, again != typed.wrappedValue, again.count >= typed.wrappedValue.count {
                SettingsNote(isPIN ? "The two PINs are different." : "The two passwords are different.", style: Color.statusWarning)
            }
            HStack {
                if working {
                    ProgressView()
                        .controlSize(.small)
                }
                Spacer()
                Button(cancelTitle, role: .cancel, action: cancel)
                    .keyboardShortcut(.cancelAction)
                    .disabled(working)
                Button(button, action: choose)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!isValid || typed.wrappedValue != again || working)
            }
        }
        .padding(20)
        .onAppear {
            again = typed.wrappedValue
        }
    }

    func pick(_ pin: Bool) {
        password = pin ? .pin("") : .password("")
        again = ""
        revealed = false
    }

    @ViewBuilder
    func field(_ title: String, _ text: Binding<String>) -> some View {
        Group {
            if revealed {
                TextField(title, text: text)
                    .autocorrectionDisabled()
            } else {
                SecureField(title, text: text)
            }
        }
        .labelsHidden()
        .textFieldStyle(.roundedBorder)
        .frame(width: isPIN ? 120 : 370, alignment: .leading)
        .frame(width: 370, alignment: .leading)
    }
}

extension NewPasswordForm where Options == EmptyView {
    init(title: String, text: String, button: String, cancelTitle: String = "Cancel", allowsPIN: Bool, working: Bool, message: String?, password: Binding<LockPassword>, cancel: @escaping () -> Void, choose: @escaping () -> Void) {
        self.init(title: title, text: text, button: button, cancelTitle: cancelTitle, allowsPIN: allowsPIN, working: working, message: message, password: password, cancel: cancel, choose: choose) {
            EmptyView()
        }
    }
}

enum PINText {
    static func digits(_ text: String) -> String {
        String(text.filter { $0.isASCII && $0.isNumber }.prefix(LockPassword.pinLength.upperBound))
    }
}

struct UnlockForm: View {
    let button: String
    let reason: String
    var progress: String?
    var startsWithTouchID = false
    var cancel: (() -> Void)?
    let unlock: (VaultUnlock) async throws -> Void

    @Environment(AppModel.self) private var model
    @State private var usesWords = false
    @State private var text = ""
    @State private var words = ""
    @State private var working = false
    @State private var message: String?
    @FocusState private var isFocused: Bool

    var pinLength: Int? {
        if case .pin(let digits) = model.door.method?.kind {
            return digits
        }
        return nil
    }

    var name: String {
        pinLength == nil ? "password" : "PIN"
    }

    var isComplete: Bool {
        usesWords ? RecoveryWordsField.isComplete(words) : (pinLength.map { text.count == $0 } ?? !text.isEmpty)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if usesWords {
                RecoveryWordsField(text: $words)
            } else {
                HStack(spacing: 8) {
                    SecureField(name.localizedCapitalized, text: $text, prompt: Text(pinLength.map { "\($0)-digit PIN" } ?? "Password"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: pinLength == nil ? .infinity : 130)
                        .focused($isFocused)
                        .onSubmit(submit)
                        .disabled(working)
                    if model.door.canTouch {
                        Button {
                            open(.touchID(reason))
                        } label: {
                            Label("Touch ID", systemImage: "touchid")
                        }
                        .disabled(working)
                    }
                }
            }
            if let message {
                SettingsNote(message, style: Color.statusWarning)
            }
            HStack {
                if working {
                    ProgressView()
                        .controlSize(.small)
                    if let progress {
                        Text(progress)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Button(usesWords ? "Use your \(name)" : "Use recovery words") {
                        usesWords.toggle()
                        message = nil
                        isFocused = !usesWords
                    }
                    .buttonStyle(.link)
                }
                Spacer()
                if let cancel {
                    Button("Cancel", role: .cancel, action: cancel)
                        .keyboardShortcut(.cancelAction)
                        .disabled(working)
                }
                Button(button, action: submit)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!isComplete || working)
            }
        }
        .onAppear {
            isFocused = true
            if startsWithTouchID, model.door.canTouch {
                open(.touchID(reason))
            }
        }
        .onChange(of: text) {
            guard let pinLength else {
                return
            }
            text = String(PINText.digits(text).prefix(pinLength))
            if text.count == pinLength {
                submit()
            }
        }
    }

    func submit() {
        guard isComplete, !working else {
            return
        }
        open(usesWords ? .words(RecoveryWordsField.entered(words)) : .password(text))
    }

    func open(_ way: VaultUnlock) {
        working = true
        message = nil
        Task {
            do {
                try await unlock(way)
            } catch VaultLockError.cancelled {
            } catch {
                message = error.localizedDescription
            }
            text = ""
            working = false
            isFocused = !usesWords
        }
    }
}

struct ConfirmView: View {
    let title: String
    let text: String
    let button: String
    let reason: String
    var progress: String?
    let cancel: () -> Void
    let confirm: (VaultUnlock) async throws -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SheetTitle(title: title, text: text)
            UnlockForm(button: button, reason: reason, progress: progress, startsWithTouchID: true, cancel: cancel, unlock: confirm)
        }
        .padding(20)
    }
}

struct UnlockFields: View {
    let working: Bool
    let message: String?
    let button: String
    var hasPassword = true
    var cancel: (() -> Void)?
    let unlock: (BackupUnlock) -> Void

    @State private var prefersWords = false
    @State private var password = ""
    @State private var words = ""
    @State private var hidesMessage = false

    var usesWords: Bool {
        prefersWords || !hasPassword
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if hasPassword {
                Picker("Open with", selection: $prefersWords) {
                    Text("Password").tag(false)
                    Text("Recovery words").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .onChange(of: prefersWords) {
                    hidesMessage = true
                }
            }
            if usesWords {
                RecoveryWordsField(text: $words)
            } else {
                SecureField("Password", text: $password)
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(submit)
            }
            if let message, !hidesMessage {
                SettingsNote(message, style: Color.statusWarning)
            }
            HStack {
                if working {
                    ProgressView()
                        .controlSize(.small)
                }
                Spacer()
                if let cancel {
                    Button("Cancel", role: .cancel, action: cancel)
                        .keyboardShortcut(.cancelAction)
                }
                Button(button, action: submit)
                    .buttonStyle(.borderedProminent)
                    .disabled(!isComplete || working)
            }
        }
    }

    var isComplete: Bool {
        usesWords ? RecoveryWordsField.isComplete(words) : !password.isEmpty
    }

    func submit() {
        guard isComplete, !working else {
            return
        }
        hidesMessage = false
        unlock(usesWords ? .words(RecoveryWordsField.entered(words)) : .passphrase(password))
    }
}
