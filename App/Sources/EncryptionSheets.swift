import AppKit
import FitVaultCore
import LocalAuthentication
import SwiftUI
import UniformTypeIdentifiers

struct EncryptionSetupSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var finished = false

    var others: [BackupPlace] {
        model.settings.backupPlaces.filter { $0.kind.leavesThisMac && !$0.encrypted }
    }

    var body: some View {
        Group {
            if finished {
                VStack(alignment: .leading, spacing: 16) {
                    SheetTitle(title: "Encryption is on", text: finishedText)
                    HStack {
                        Spacer()
                        if others.isEmpty {
                            Button("Done") {
                                dismiss()
                            }
                            .keyboardShortcut(.defaultAction)
                        } else {
                            Button("Not now", role: .cancel) {
                                dismiss()
                            }
                            .keyboardShortcut(.cancelAction)
                            Button("Encrypt from now on") {
                                encryptOthers()
                            }
                            .buttonStyle(.borderedProminent)
                            .keyboardShortcut(.defaultAction)
                        }
                    }
                }
                .padding(20)
            } else {
                EncryptionSetup(key: .random()) {
                    dismiss()
                } done: {
                    model.reloadSettings()
                    finished = true
                }
            }
        }
        .frame(width: 500)
    }

    var finishedText: String {
        guard !others.isEmpty else {
            return "Places you add from now on are encrypted unless you turn it off for one of them."
        }
        return "\(BackupText.list(others.map(\.name))) still \(others.count == 1 ? "gets" : "get") readable backups. Do you want to encrypt new backups there too?"
    }

    func encryptOthers() {
        let places = others
        model.update { settings in
            for var place in places {
                place.encrypted = true
                settings.setBackupPlace(place)
            }
        }
        dismiss()
        Task {
            for place in places {
                var encrypted = place
                encrypted.encrypted = true
                await model.placeSaved(encrypted, previous: place)
            }
        }
    }
}

struct SheetTitle: View {
    let title: String
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.title3.weight(.semibold))
            Text(text)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct EncryptionSetup: View {
    enum Step {
        case passphrase
        case words
        case check
    }

    @Environment(AppModel.self) private var model

    let cancel: () -> Void
    let done: () -> Void

    @State private var key: BackupKey
    @State private var step: Step = .passphrase
    @State private var passphrase = ""
    @State private var asked: [Int] = []
    @State private var answers = ["", ""]
    @State private var working = false
    @State private var message: String?

    init(key: BackupKey, cancel: @escaping () -> Void, done: @escaping () -> Void) {
        self.cancel = cancel
        self.done = done
        _key = State(initialValue: key)
    }

    var body: some View {
        switch step {
        case .passphrase:
            PassphraseForm(title: "Choose a passphrase", text: "You only need it to restore on another Mac.", button: "Continue", working: false, message: nil, initial: passphrase, cancel: cancel) { chosen in
                passphrase = chosen
                step = .words
            }
        case .words:
            VStack(alignment: .leading, spacing: 16) {
                SheetTitle(title: "Save your 12 recovery words", text: "Write them down in order, or put them in a password manager.")
                RecoveryWordsView(words: key.words)
                SettingsNote("If you lose both the passphrase and these words, nobody can open these backups. Not even FitVault.", style: Color.statusWarning)
                SettingsNote("These words belong to FitVault. They aren't a crypto wallet. Never type them into a website.")
                HStack {
                    Spacer()
                    Button("Back") {
                        step = .passphrase
                    }
                    .keyboardShortcut(.cancelAction)
                    Button("I saved them") {
                        asked = Array(key.words.indices.shuffled().prefix(2)).sorted()
                        answers = ["", ""]
                        message = nil
                        step = .check
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
            .padding(20)
        case .check:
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
                if let message {
                    SettingsNote(message, style: Color.statusWarning)
                }
                HStack {
                    if working {
                        ProgressView()
                            .controlSize(.small)
                    }
                    Spacer()
                    Button("Show the words again") {
                        step = .words
                    }
                    .keyboardShortcut(.cancelAction)
                    Button("Turn on", action: turnOn)
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                        .disabled(answers.contains { $0.trimmingCharacters(in: .whitespaces).isEmpty } || working)
                }
            }
            .padding(20)
        }
    }

    func turnOn() {
        let words = key.words
        for (position, answer) in zip(asked, answers) where RecoveryWords.completed(answer) != words[position] {
            message = "That isn't word \(position + 1). Check what you saved."
            return
        }
        working = true
        message = nil
        let encryption = BackupEncryption(vault: model.vault)
        let key = key
        let passphrase = passphrase
        Task {
            do {
                try await Task.detached { try encryption.turnOn(key, passphrase: passphrase) }.value
                working = false
                done()
            } catch {
                working = false
                message = error.localizedDescription
            }
        }
    }
}

struct PassphraseForm: View {
    let title: String
    let text: String
    let button: String
    let working: Bool
    let message: String?
    var initial = ""
    let cancel: () -> Void
    let choose: (String) -> Void

    @State private var passphrase = ""
    @State private var again = ""
    @State private var revealed = false

    var isLongEnough: Bool {
        passphrase.count >= BackupError.minimumPassphrase
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SheetTitle(title: title, text: text)
            Grid(alignment: .leadingFirstTextBaseline, verticalSpacing: 10) {
                GridRow {
                    Text("Passphrase")
                    field("Passphrase", $passphrase)
                }
                GridRow {
                    Text("Again")
                    field("Passphrase again", $again)
                }
                GridRow {
                    Color.clear
                        .gridCellUnsizedAxes([.horizontal, .vertical])
                    HStack(spacing: 6) {
                        Text("At least \(BackupError.minimumPassphrase) characters.")
                            .foregroundStyle(.secondary)
                            .fixedSize()
                        Button("Suggest one") {
                            passphrase = RecoveryWords.suggestedPassphrase()
                            again = passphrase
                            revealed = true
                        }
                        .buttonStyle(.link)
                        Spacer()
                        Toggle("Show", isOn: $revealed)
                    }
                    .font(.caption)
                }
            }
            if let message {
                SettingsNote(message, style: Color.statusWarning)
            } else if !again.isEmpty, again != passphrase, again.count >= passphrase.count {
                SettingsNote("The two passphrases are different.", style: Color.statusWarning)
            }
            HStack {
                if working {
                    ProgressView()
                        .controlSize(.small)
                }
                Spacer()
                Button("Cancel", role: .cancel, action: cancel)
                    .keyboardShortcut(.cancelAction)
                Button(button) {
                    choose(passphrase)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!isLongEnough || passphrase != again || working)
            }
        }
        .padding(20)
        .onAppear {
            passphrase = initial
            again = initial
        }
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
        .frame(width: 370)
    }
}

struct RecoveryWordsView: View {
    let words: [String]
    @State private var copied = false
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Grid(horizontalSpacing: 8, verticalSpacing: 8) {
                ForEach(0..<4, id: \.self) { row in
                    GridRow {
                        ForEach(0..<3, id: \.self) { column in
                            word(row * 3 + column)
                        }
                    }
                }
            }
            HStack {
                Button(copied ? "Copied" : "Copy", action: copy)
                Button("Save as file…", action: save)
                Button("Print…", action: printWords)
            }
            if let message {
                SettingsNote(message, style: Color.statusWarning)
            }
        }
    }

    func word(_ index: Int) -> some View {
        HStack(spacing: 8) {
            Text("\(index + 1)")
                .foregroundStyle(.secondary)
                .frame(width: 18, alignment: .trailing)
            Text(words[index])
                .fontWeight(.medium)
                .textSelection(.enabled)
            Spacer(minLength: 0)
        }
        .font(.body.monospaced())
        .padding(.vertical, 7)
        .padding(.horizontal, 8)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.05)))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Word \(index + 1): \(words[index])")
    }

    var document: String {
        let list = words.enumerated().map { "\($0 + 1). \($1)" }.joined(separator: "\n")
        return """
        FitVault recovery words
        Created \(Date().formatted(date: .long, time: .omitted))

        \(list)

        These words open your encrypted FitVault backups if you forget the passphrase.
        Keep them private. Anyone who has them and a backup file can read your data.
        They aren't a crypto wallet. Never type them into a website.
        """
    }

    func copy() {
        let item = NSPasteboardItem()
        item.setString(words.joined(separator: " "), forType: .string)
        item.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([item])
        copied = true
    }

    func save() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "FitVault recovery words.txt"
        panel.allowedContentTypes = [.plainText]
        panel.message = "Don't keep this file next to your backups."
        guard panel.runModal() == .OK, let url = panel.url else {
            return
        }
        do {
            try Data(document.utf8).write(to: url, options: .atomic)
            message = nil
        } catch {
            message = error.localizedDescription
        }
    }

    func printWords() {
        let info = NSPrintInfo()
        let width = info.paperSize.width - info.leftMargin - info.rightMargin
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: width, height: 500))
        view.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        view.string = document
        view.textColor = .black
        let operation = NSPrintOperation(view: view, printInfo: info)
        operation.jobTitle = "FitVault recovery words"
        operation.run()
    }
}

struct EncryptionSheet: View {
    enum Page {
        case overview
        case words([String])
        case passphrase
        case startOver
        case unlock
    }

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var page: Page = .overview
    @State private var hasKey = true
    @State private var fileVaultOff = false
    @State private var working = false
    @State private var message: String?
    @State private var note: String?
    @State private var confirmsStartOver = false

    var encryption: BackupEncryption {
        BackupEncryption(vault: model.vault)
    }

    var body: some View {
        Group {
            switch page {
            case .overview:
                overview
            case .words(let words):
                VStack(alignment: .leading, spacing: 16) {
                    SheetTitle(title: "Your 12 recovery words", text: "They open your backups without the passphrase. Never type them into a website.")
                    RecoveryWordsView(words: words)
                    HStack {
                        Spacer()
                        Button("Done") {
                            page = .overview
                        }
                        .keyboardShortcut(.defaultAction)
                    }
                }
                .padding(20)
            case .passphrase:
                PassphraseForm(title: "Choose a new passphrase", text: "Your recovery words stay the same. The new passphrase opens older backups too, once the next backup in a place is done.", button: "Change", working: working, message: message) {
                    page = .overview
                    message = nil
                } choose: { passphrase in
                    changePassphrase(passphrase)
                }
            case .startOver:
                EncryptionSetup(key: .random()) {
                    page = .overview
                } done: {
                    model.reloadSettings()
                    note = "New backups use the new words and passphrase."
                    page = .overview
                }
            case .unlock:
                VStack(alignment: .leading, spacing: 16) {
                    SheetTitle(title: "Enter your passphrase or recovery words", text: "Then this Mac can make encrypted backups again.")
                    UnlockFields(working: working, message: message, button: "Continue") {
                        page = .overview
                        message = nil
                    } unlock: { unlock in
                        recover(unlock)
                    }
                }
                .padding(20)
            }
        }
        .frame(width: 500)
        .task {
            check()
            fileVaultOff = await Task.detached { FileVault.isOff() }.value
        }
        .confirmationDialog("Start over with new words?", isPresented: $confirmsStartOver) {
            Button("Start over") {
                page = .startOver
            }
        } message: {
            Text("New backups get a new passphrase and new recovery words. Backups made until now still need the old ones, so keep those.")
        }
    }

    var overview: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    HStack(spacing: 12) {
                        IconTile(symbol: "lock.fill", color: .blue, size: 36)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Encryption is on")
                                .font(.headline)
                            Text("One passphrase and one set of recovery words for all places.")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                if !hasKey {
                    Section {
                        SettingsRow(title: "The key is missing", detail: "This Mac can't make encrypted backups until you enter the passphrase or recovery words.") {
                            IconTile(symbol: "exclamationmark.triangle.fill", color: .orange, size: 28)
                        } control: {
                            Button("Enter…") {
                                page = .unlock
                            }
                        }
                    }
                }
                Section {
                    SettingsRow(title: "Recovery words", detail: model.settings.recoveryWordsSavedAt.map { "Saved \(BackupText.day($0))" } ?? "Look at them again to save them") {
                        Button("Show…") {
                            Task { await showWords() }
                        }
                        .disabled(!hasKey)
                    }
                    SettingsRow(title: "Passphrase", detail: "Someone who copied an old backup and knows the old passphrase can still open that one.") {
                        Button("Change…") {
                            message = nil
                            page = .passphrase
                        }
                        .disabled(!hasKey)
                    }
                    SettingsRow(title: "New words", detail: "If someone else saw your words or passphrase") {
                        Button("Start over…") {
                            confirmsStartOver = true
                        }
                    }
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        if let note {
                            SettingsNote(note, style: Color.statusGood)
                        }
                        if let message {
                            SettingsNote(message, style: Color.statusWarning)
                        }
                        SettingsNote("Encryption covers backups. The data on this Mac stays readable for you and your AI apps.")
                        if fileVaultOff {
                            SettingsNote("FileVault is off, so anyone with this Mac in their hands could read that data. Turn it on in System Settings › Privacy & Security.", style: Color.statusWarning)
                        }
                    }
                }
            }
            .formStyle(.grouped)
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

    func check() {
        do {
            _ = try encryption.currentKey()
            hasKey = true
        } catch BackupError.keyMissing {
            hasKey = false
        } catch {
            message = error.localizedDescription
        }
    }

    func showWords() async {
        message = nil
        do {
            if let words = try await RecoveryWordsAccess.words(vault: model.vault) {
                page = .words(words)
            }
        } catch {
            message = error.localizedDescription
        }
    }

    func changePassphrase(_ passphrase: String) {
        working = true
        message = nil
        let encryption = encryption
        Task {
            do {
                try await Task.detached { try encryption.changePassphrase(passphrase) }.value
                model.reloadSettings()
                note = "Passphrase changed."
                page = .overview
            } catch {
                message = error.localizedDescription
            }
            working = false
        }
    }

    func recover(_ unlock: BackupUnlock) {
        working = true
        message = nil
        let encryption = encryption
        Task {
            do {
                try await Task.detached { try encryption.recover(unlock) }.value
                hasKey = true
                note = "This Mac can make encrypted backups again."
                page = .overview
                Task { await model.backUp() }
            } catch {
                message = error.localizedDescription
            }
            working = false
        }
    }
}

@MainActor
enum RecoveryWordsAccess {
    static func words(vault: Vault) async throws -> [String]? {
        do {
            guard try await LAContext().evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "show your recovery words") else {
                return nil
            }
        } catch let error as LAError where [.userCancel, .appCancel, .systemCancel].contains(error.code) {
            return nil
        }
        return try BackupEncryption(vault: vault).currentKey().words
    }
}

struct UnlockFields: View {
    let working: Bool
    let message: String?
    let button: String
    var cancel: (() -> Void)?
    let unlock: (BackupUnlock) -> Void

    @State private var usesWords = false
    @State private var passphrase = ""
    @State private var words = ""
    @State private var hidesMessage = false

    init(working: Bool, message: String?, button: String, cancel: (() -> Void)? = nil, unlock: @escaping (BackupUnlock) -> Void) {
        self.working = working
        self.message = message
        self.button = button
        self.cancel = cancel
        self.unlock = unlock
    }

    var entered: [String] {
        RecoveryWords.split(words)
    }

    var suggestions: [String] {
        guard let last = entered.last, words.last?.isLetter == true, !RecoveryWords.list.contains(last) else {
            return []
        }
        return RecoveryWords.suggestions(for: last)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("Open with", selection: $usesWords) {
                Text("Passphrase").tag(false)
                Text("Recovery words").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .onChange(of: usesWords) {
                hidesMessage = true
            }
            if usesWords {
                TextField("Recovery words", text: $words, prompt: Text("12 words, in order"), axis: .vertical)
                    .labelsHidden()
                    .lineLimit(3...4)
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                HStack(spacing: 6) {
                    Text("\(entered.count) of \(RecoveryWords.count)")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                    ForEach(suggestions, id: \.self) { word in
                        Button(word) {
                            complete(word)
                        }
                        .controlSize(.small)
                    }
                    if suggestions.isEmpty {
                        Text("The first four letters of a word are enough.")
                            .foregroundStyle(.secondary)
                    }
                }
                .font(.caption)
                .frame(minHeight: 20)
            } else {
                SecureField("Passphrase", text: $passphrase)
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
        usesWords ? entered.count == RecoveryWords.count : !passphrase.isEmpty
    }

    func complete(_ word: String) {
        guard let last = entered.last, words.lowercased().hasSuffix(last) else {
            return
        }
        words = String(words.dropLast(last.count)) + word + " "
    }

    func submit() {
        guard isComplete, !working else {
            return
        }
        hidesMessage = false
        unlock(usesWords ? .words(entered.map { RecoveryWords.completed($0) ?? $0 }) : .passphrase(passphrase))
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
