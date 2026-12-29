import FitVaultMCP
import SwiftUI

struct AIReadsSheet: View {
    static let indent: CGFloat = 21

    @Environment(\.dismiss) private var dismiss
    let reads: [AIRead]
    let clear: () async -> Void
    @State private var client: String?
    @State private var opened: [String: Bool] = [:]
    @State private var confirmsClear = false

    var apps: [(client: String, name: String)] {
        var apps: [(client: String, name: String)] = []
        for read in reads where !apps.contains(where: { $0.client == read.client }) {
            apps.append((read.client, read.app))
        }
        return apps.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    var body: some View {
        let text = ReadHistoryText()
        let days = text.days(client == nil ? reads : reads.filter { $0.client == client })
        let newest = days.first?.sessions.first?.id
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 16) {
                SheetTitle(title: "What AI apps read", text: "The last \(ReadHistory.days) days. FitVault saves what was read, never the data itself.")
                Spacer(minLength: 0)
                Picker("Show one app", selection: $client) {
                    Text("All apps").tag(String?.none)
                    ForEach(apps, id: \.client) { app in
                        Text(app.name).tag(Optional(app.client))
                    }
                }
                .labelsHidden()
                .fixedSize()
            }
            .padding(20)
            Divider()
            Form {
                ForEach(days) { day in
                    Section {
                        ForEach(day.sessions) { session in
                            let isOpen = opened[session.id] ?? (session.id == newest)
                            row(session, text, isOpen: isOpen)
                            if isOpen {
                                ForEach(session.reads) { read in
                                    row(read, text)
                                }
                            }
                        }
                    } header: {
                        Text(text.title(day))
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            Divider()
            HStack {
                Button("Clear history…") {
                    confirmsClear = true
                }
                Spacer()
                Button("Done") {
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
        }
        .frame(width: 600, height: 580)
        .confirmationDialog("Clear this history?", isPresented: $confirmsClear) {
            Button("Clear history", role: .destructive) {
                dismiss()
                Task { await clear() }
            }
        } message: {
            Text("This deletes the list of what AI apps read. Your data and your answers stay as they are. Older backups can still contain the list.")
        }
    }

    func row(_ session: ReadSession, _ text: ReadHistoryText, isOpen: Bool) -> some View {
        Button {
            withAnimation {
                opened[session.id] = !isOpen
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(isOpen ? 90 : 0))
                    .frame(width: Self.indent - 10)
                AppIcon(application: session.application, size: 26)
                VStack(alignment: .leading, spacing: 2) {
                    Text(session.app)
                    Text(text.kinds(session))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                VStack(alignment: .trailing, spacing: 2) {
                    Text(text.times(session))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Text(text.summary(session))
                        .font(.caption)
                        .foregroundStyle(tone(session.allowance))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityValue(isOpen ? "Expanded" : "Collapsed")
    }

    func row(_ read: AIRead, _ text: ReadHistoryText) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(text.time(read.readAt))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(minWidth: 36, alignment: .leading)
            VStack(alignment: .leading, spacing: 1) {
                Text(text.headline(read))
                Text(text.detail(read))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 12)
            Text(read.allowed.title)
                .font(.caption)
                .foregroundStyle(tone(read.allowed))
        }
        .font(.callout)
        .padding(.leading, Self.indent)
        .accessibilityElement(children: .combine)
    }

    func tone(_ allowance: Allowance?) -> AnyShapeStyle {
        allowance == .questionsOff ? AnyShapeStyle(Color.statusWarning) : AnyShapeStyle(.secondary)
    }
}
