import SwiftUI

struct AppLocationSection: View {
    var body: some View {
        if AppLocation.canMove {
            Section {
                SettingsRow(
                    title: "FitVault isn't in the Applications folder",
                    detail: "It's running from \(AppLocation.locationDescription). Claude, the fitvault command and updates need it to stay in one place."
                ) {
                    IconTile(symbol: "exclamationmark.triangle.fill", color: .orange, size: 28)
                } control: {
                    Button("Move to Applications") {
                        AppLocation.moveAndRelaunch()
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        }
    }
}

struct CommandLineToolSection: View {
    @Environment(AppModel.self) private var model
    @State private var target = CommandLineTool.installedTarget()
    @State private var message: String?

    var installed: Bool {
        target != nil && target == model.cliExecutablePath
    }

    var body: some View {
        Section {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("fitvault")
                        .font(.body.monospaced())
                    Text(installed ? "Installed in ~/.local/bin" : "Not installed")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 12)
                if installed {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(Color.statusGood)
                        .accessibilityHidden(true)
                } else {
                    Button("Install") {
                        install()
                    }
                    .disabled(model.cliExecutablePath == nil)
                }
            }
        } header: {
            Text("Command-line tool")
        } footer: {
            SettingsNote(message ?? "Lets you run 'fitvault ai' and the other commands in a terminal.", style: message == nil ? Color.secondary : Color.red)
        }
    }

    func install() {
        guard let path = model.cliExecutablePath else {
            return
        }
        do {
            try CommandLineTool.install(pointingTo: path)
            target = CommandLineTool.installedTarget()
            message = nil
        } catch {
            message = error.localizedDescription
        }
    }
}

struct UninstallSection: View {
    @Environment(AppModel.self) private var model
    @State private var working = false

    var body: some View {
        Section {
            SettingsRow(
                title: "Uninstall FitVault",
                detail: "Removes the app, its login item, its AI app connections and the fitvault command. Your data stays unless you choose to remove it too."
            ) {
                Button("Uninstall…") {
                    working = true
                    Task {
                        await Uninstaller.confirmAndRun(model: model)
                        working = false
                    }
                }
                .disabled(model.syncing || working)
            }
        } footer: {
            if model.syncing {
                SettingsNote("Available when the current sync finishes.")
            }
        }
    }
}
