import FitVaultCore
import FitVaultMCP
import SwiftUI

struct AIPrivacySection: View {
    @Environment(AppModel.self) private var model
    @State private var forgot = false

    var isLockOn: Bool {
        model.vault.lock.isOn
    }

    var body: some View {
        Section {
            Toggle(isOn: Binding(
                get: { model.settings.askBeforeAI },
                set: { value in model.update { $0.askBeforeAI = value } }
            )) {
                Text("Ask me before AI apps read or change data")
                Text("A question opens under the menu bar. Allow lasts 10 minutes for the same data and counts once for a change. Deleting always asks.\(isLockOn ? " The lock in Security keeps this on." : "")")
            }
            .disabled(isLockOn)
            if model.settings.askBeforeAI {
                if let problem = model.ai.problem {
                    SettingsNote(problem, style: .red)
                }
                if !model.ai.appsToRestart.isEmpty {
                    SettingsRow(
                        title: "Restart \(model.ai.appsToRestart.formatted(.list(type: .and)))",
                        detail: "Still using an older version of FitVault, which doesn't ask."
                    ) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .accessibilityHidden(true)
                    } control: {
                        Button("Check again") {
                            Task { await model.ai.findAppsToRestart(model.settings) }
                        }
                    }
                }
                ForEach(model.settings.aiPermissions) { permission in
                    SettingsRow(title: permission.name, detail: summary(permission)) {
                        Button("Remove") {
                            model.update { settings in
                                settings.aiPermissions.removeAll { $0.client == permission.client }
                            }
                        }
                    }
                }
                SettingsRow(title: "Recent answers", detail: "Forget what you allowed or refused in the last hour.") {
                    Button(forgot ? "Forgotten" : "Forget") {
                        model.ai.desk.forgetAnswers()
                        forgot = true
                    }
                    .disabled(forgot)
                }
            }
            Toggle(isOn: Binding(
                get: { model.settings.shareLocationWithAI },
                set: { value in model.update { $0.shareLocationWithAI = value } }
            )) {
                Text("Share GPS locations with AI apps")
                Text("When off, AI apps never get the coordinates of your activities. Town names stay visible.")
            }
        } header: {
            Text("Privacy")
        } footer: {
            if model.settings.askBeforeAI, !isLockOn {
                SettingsNote("An AI app that can run commands on your Mac, like Claude Code, could still open FitVault's files without asking. A password in Security stops that.", page: "security")
            }
        }
        .task(id: model.settings.askBeforeAI) {
            forgot = false
            await model.ai.findAppsToRestart(model.settings)
        }
        .onChange(of: model.ai.isAsking) {
            forgot = false
        }
    }

    func summary(_ permission: AIPermission) -> String {
        let reads = permission.reads.compactMap(DataKind.init).map(\.title)
        let changes = permission.changes.compactMap(DataKind.init).map(\.changeTitle)
        return [("Can always see", reads), ("Can always change", changes)]
            .filter { !$0.1.isEmpty }
            .map { "\($0.0): \($0.1.joined(separator: "; "))" }
            .joined(separator: "\n")
    }
}
