import AppKit
import SwiftUI

@MainActor
@Observable
final class AppDelegate: NSObject, NSApplicationDelegate {
    var openedFile: URL?

    func application(_ application: NSApplication, open urls: [URL]) {
        openedFile = urls.first { $0.isFileURL }
    }
}

@main
struct FitVaultApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var model = AppModel()
    @State private var updater = Updater()
    @State private var feedback = Feedback()

    var body: some Scene {
        MenuBarExtra {
            MenuView()
                .environment(model)
                .environment(updater)
                .environment(feedback)
        } label: {
            MenuBarLabel()
                .environment(model)
                .environment(delegate)
        }
        .menuBarExtraStyle(.window)

        Window("Welcome to FitVault", id: "onboarding") {
            OnboardingView()
                .environment(model)
        }
        .windowResizability(.contentSize)
        .windowStyle(.hiddenTitleBar)
        .handlesExternalEvents(matching: [])

        Window("Export", id: "export") {
            ExportView()
                .environment(model)
        }
        .windowResizability(.contentSize)
        .handlesExternalEvents(matching: [])

        Window("Restore", id: "restore") {
            RestoreView()
                .environment(model)
        }
        .windowResizability(.contentSize)

        Window("Unlock FitVault", id: UnlockWindow.id) {
            UnlockWindow()
                .environment(model)
        }
        .windowResizability(.contentSize)
        .handlesExternalEvents(matching: [])

        Window("Feedback", id: Feedback.windowID) {
            FeedbackView()
                .environment(feedback)
        }
        .defaultSize(width: 480, height: 720)
        .windowResizability(.contentMinSize)
        .handlesExternalEvents(matching: [])

        Settings {
            SettingsView()
                .environment(model)
                .environment(updater)
                .environment(feedback)
        }
    }
}

struct MenuBarLabel: View {
    @Environment(AppModel.self) private var model
    @Environment(AppDelegate.self) private var delegate
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        label
            .onChange(of: delegate.openedFile, initial: true) {
                guard let file = delegate.openedFile else {
                    return
                }
                delegate.openedFile = nil
                model.backupToRestore = file
                openWindow(id: "restore")
                NSApp.activate(ignoringOtherApps: true)
            }
            .onChange(of: model.isLocked) {
                if model.started, model.needsOnboarding {
                    openWindow(id: "onboarding")
                    NSApp.activate(ignoringOtherApps: true)
                }
            }
            .task {
                if AppLocation.offerMoveAtLaunch() {
                    return
                }
                model.door.askForPassword = {
                    openWindow(id: UnlockWindow.id)
                    NSApp.activate(ignoringOtherApps: true)
                }
                await model.start()
                if model.needsOnboarding {
                    openWindow(id: "onboarding")
                    NSApp.activate(ignoringOtherApps: true)
                }
            }
    }

    var accessibilityLabel: String {
        if model.ai.isAsking {
            return "FitVault, an AI app is waiting for your answer"
        }
        return model.isLocked ? "FitVault, locked" : "FitVault"
    }

    @ViewBuilder
    var label: some View {
        if model.watch.showsHeartRate, !model.ai.isAsking {
            HStack(spacing: 3) {
                Image(systemName: model.watch.isLive ? "heart.fill" : "heart")
                Text(model.watch.heartRate.map(String.init) ?? "--")
                    .monospacedDigit()
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(model.watch.heartRate.map { "Heart rate \($0) beats per minute" } ?? "Heart rate unavailable")
        } else {
            icon
                .accessibilityLabel(accessibilityLabel)
        }
    }

    var icon: Image {
        guard let symbol = model.menuBarSymbol else {
            return Image("MenuBarIcon")
        }
        return Image(systemName: symbol)
    }
}

extension View {
    func bringToFront() -> some View {
        onAppear {
            NSApp.activate(ignoringOtherApps: true)
        }
    }
}
