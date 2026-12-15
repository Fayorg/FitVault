import AppKit
import SwiftUI

@main
struct FitVaultApp: App {
    @State private var model = AppModel()
    @State private var updater = Updater()

    var body: some Scene {
        MenuBarExtra {
            MenuView()
                .environment(model)
                .environment(updater)
        } label: {
            MenuBarLabel()
                .environment(model)
        }
        .menuBarExtraStyle(.window)

        Window("Welcome to FitVault", id: "onboarding") {
            OnboardingView()
                .environment(model)
        }
        .windowResizability(.contentSize)
        .windowStyle(.hiddenTitleBar)

        Window("Export", id: "export") {
            ExportView()
                .environment(model)
        }
        .windowResizability(.contentSize)

        Settings {
            SettingsView()
                .environment(model)
                .environment(updater)
        }
    }
}

struct MenuBarLabel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        label
            .task {
                if AppLocation.offerMoveAtLaunch() {
                    return
                }
                await model.start()
                if model.needsOnboarding {
                    openWindow(id: "onboarding")
                    NSApp.activate(ignoringOtherApps: true)
                }
            }
    }

    @ViewBuilder
    var label: some View {
        if model.watch.showsHeartRate {
            HStack(spacing: 3) {
                Image(systemName: model.watch.isConnected ? "heart.fill" : "heart")
                Text(model.watch.heartRate.map(String.init) ?? "--")
                    .monospacedDigit()
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(model.watch.heartRate.map { "Heart rate \($0) beats per minute" } ?? "Heart rate unavailable")
        } else {
            Image(systemName: model.menuBarSymbol)
        }
    }
}

extension View {
    func bringToFront() -> some View {
        onAppear {
            NSApp.activate(ignoringOtherApps: true)
        }
    }
}
