import ServiceManagement
import SwiftUI

struct GeneralSettings: View {
    @Environment(AppModel.self) private var model
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        Form {
            AppLocationSection()
            Section {
                Toggle("Open FitVault at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, newValue in
                        model.launchAtLogin = newValue
                        launchAtLogin = SMAppService.mainApp.status == .enabled
                    }
            }
            UpdateSection()
            CommandLineToolSection()
            FeedbackSection()
            UninstallSection()
        }
    }
}

struct FeedbackSection: View {
    @Environment(Feedback.self) private var feedback
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Section {
            if feedback.portal != nil {
                SettingsRow(title: "Feedback", detail: "Suggest something, report a problem or vote on other ideas.") {
                    IconTile(symbol: "bubble.left.and.text.bubble.right.fill", color: .blue, size: 28)
                } control: {
                    Button("Open…") {
                        openWindow(id: Feedback.windowID)
                    }
                }
            }
            SettingsRow(title: "FitVault on GitHub", detail: "The source code and every version. FitVault is free and open source.") {
                IconTile(symbol: "chevron.left.forwardslash.chevron.right", color: .gray, size: 28)
            } control: {
                Link("Open GitHub", destination: AppLinks.repository)
            }
        }
    }
}

struct UpdateSection: View {
    @Environment(Updater.self) private var updater

    var body: some View {
        Section("Updates") {
            SettingsRow(title: "FitVault \(Updater.version)", detail: status) {
                IconTile(symbol: "arrow.down", color: .orange, size: 28)
            } control: {
                if Updater.isConfigured {
                    if updater.updateAvailable {
                        Button("Update…") {
                            updater.checkForUpdates()
                        }
                        .buttonStyle(.borderedProminent)
                    } else {
                        Button("Check now") {
                            updater.checkForUpdates()
                        }
                        .disabled(!updater.canCheck)
                    }
                }
            }
            if Updater.isConfigured {
                Toggle("Check for updates automatically", isOn: Binding(
                    get: { updater.automaticallyChecks },
                    set: { updater.automaticallyChecks = $0 }
                ))
                Toggle(isOn: Binding(
                    get: { updater.betaUpdates },
                    set: { updater.setBetaUpdates($0) }
                )) {
                    Text("Get beta updates")
                    Text(betaNote)
                }
            }
        }
    }

    var betaNote: String {
        if Updater.isBeta, !updater.betaUpdates {
            return "You're using a beta. FitVault goes back to regular versions when the next one is out."
        }
        return "Every change as soon as it's built. Betas can have bugs."
    }

    var status: String {
        guard Updater.isConfigured else {
            return "This is a development build, so automatic updates are off."
        }
        if let version = updater.availableVersion {
            return "FitVault \(version) is available"
        }
        guard let last = updater.lastCheck else {
            return "Not checked for updates yet"
        }
        return "Last checked \(last.formatted(date: .abbreviated, time: .shortened))"
    }
}
