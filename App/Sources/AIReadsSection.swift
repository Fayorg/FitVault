import AppKit
import FitVaultMCP
import SwiftUI

struct AIReadsSection: View {
    static let latestCount = 3

    @Environment(AppModel.self) private var model
    @State private var reads: [AIRead] = []
    @State private var loaded = false
    @State private var problem: String?
    @State private var showsAll = false

    var body: some View {
        let text = ReadHistoryText()
        Section {
            if let problem {
                SettingsNote(problem, style: .red)
            }
            if !loaded {
                ProgressView()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity)
            } else if !reads.isEmpty {
                ForEach(text.days(reads).flatMap(\.sessions).prefix(Self.latestCount)) { session in
                    SettingsRow(title: session.app, detail: text.kinds(session)) {
                        AppIcon(application: session.application, size: 26)
                    } control: {
                        Text(text.lastRead(session))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
                SettingsRow(title: "Last \(ReadHistory.days) days: \(text.total(reads))") {
                    Button("Show all…") {
                        showsAll = true
                    }
                    .sheet(isPresented: $showsAll) {
                        AIReadsSheet(reads: reads, clear: clear)
                    }
                }
            } else if problem == nil {
                SettingsRow(
                    title: "Nothing in the last \(ReadHistory.days) days",
                    detail: "When an AI app reads your data, you can see here what it read and when."
                ) {
                    EmptyView()
                }
            }
        } header: {
            Text("What AI apps read")
        } footer: {
            SettingsNote("Kept in your vault for \(ReadHistory.days) days. FitVault saves what was read, never the data itself, and AI apps can't see this list. Changes and refused requests aren't listed.", page: "ai-apps")
        }
        .task(id: model.ai.answeredRequests) {
            await reload()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await reload() }
        }
    }

    func reload() async {
        do {
            reads = try await model.aiReads()
            problem = nil
        } catch {
            problem = "FitVault couldn't open this list: \(error.localizedDescription)"
        }
        loaded = true
    }

    func clear() async {
        do {
            try await model.clearAIReads()
            await reload()
        } catch {
            problem = "FitVault couldn't clear this list: \(error.localizedDescription)"
        }
    }
}
