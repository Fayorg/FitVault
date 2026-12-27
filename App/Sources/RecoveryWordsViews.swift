import AppKit
import FitVaultCore
import SwiftUI
import UniformTypeIdentifiers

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
        .hiddenFromScreenshots()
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

        These words open FitVault and its encrypted backups if you forget your password.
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

struct RecoveryWordsField: View {
    @Binding var text: String
    @State private var revealed = false

    static func entered(_ text: String) -> [String] {
        RecoveryWords.split(text).map { RecoveryWords.completed($0) ?? $0 }
    }

    static func isComplete(_ text: String) -> Bool {
        RecoveryWords.split(text).count == RecoveryWords.count
    }

    var entered: [String] {
        RecoveryWords.split(text)
    }

    var suggestions: [String] {
        guard let last = entered.last, text.last?.isLetter == true, !RecoveryWords.list.contains(last) else {
            return []
        }
        return RecoveryWords.suggestions(for: last)
    }

    var unknown: Int? {
        let finished = text.last?.isLetter == true ? entered.dropLast() : entered[...]
        return finished.firstIndex { RecoveryWords.completed($0) == nil }.map { $0 + 1 }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Group {
                if revealed {
                    TextField("Recovery words", text: $text, prompt: Text("12 words, in order"), axis: .vertical)
                        .lineLimit(3...4)
                        .autocorrectionDisabled()
                } else {
                    SecureField("Recovery words", text: $text, prompt: Text("12 words, in order"))
                }
            }
            .labelsHidden()
            .textFieldStyle(.roundedBorder)
            HStack(spacing: 6) {
                Text("\(entered.count) of \(RecoveryWords.count)")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                if let unknown {
                    Text("Word \(unknown) isn't a recovery word.")
                        .foregroundStyle(Color.statusWarning)
                } else if revealed, !suggestions.isEmpty {
                    ForEach(suggestions, id: \.self) { word in
                        Button(word) {
                            complete(word)
                        }
                        .controlSize(.small)
                    }
                } else {
                    Text("The first four letters of a word are enough.")
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Toggle("Show", isOn: $revealed)
            }
            .font(.caption)
            .frame(minHeight: 20)
        }
        .hiddenFromScreenshots()
    }

    func complete(_ word: String) {
        guard let last = entered.last, text.lowercased().hasSuffix(last) else {
            return
        }
        text = String(text.dropLast(last.count)) + word + " "
    }
}

struct ScreenshotShield: NSViewRepresentable {
    final class Probe: NSView {
        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            window?.sharingType = .readOnly
            newWindow?.sharingType = .none
        }
    }

    func makeNSView(context: Context) -> Probe {
        Probe()
    }

    func updateNSView(_ view: Probe, context: Context) {}
}

extension View {
    func hiddenFromScreenshots() -> some View {
        background(ScreenshotShield())
    }
}
