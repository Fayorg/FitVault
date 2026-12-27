import AppKit
import FitVaultCore
import SwiftUI

struct LockedView: View {
    var body: some View {
        VStack(spacing: 14) {
            IconTile(symbol: "lock.fill", color: .blue, size: 48)
            VStack(spacing: 4) {
                Text("FitVault is locked")
                    .font(.title3.weight(.semibold))
                Text("It can't sync or answer AI apps until you unlock it.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.center)
            UnlockButton()
                .controlSize(.large)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct UnlockButton: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(spacing: 8) {
            if let problem = model.door.problem {
                Text(problem)
                    .font(.system(size: 12))
                    .foregroundStyle(Color.statusWarning)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button {
                if model.door.isAsking {
                    openWindow(id: UnlockWindow.id)
                    NSApp.activate(ignoringOtherApps: true)
                } else {
                    Task { await model.unlock() }
                }
            } label: {
                Text(model.door.isTouching ? "Waiting for Touch ID…" : "Unlock")
                    .frame(maxWidth: 220)
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(model.door.isTouching)
        }
    }
}

struct UnlockWindow: View {
    static let id = "unlock"

    @Environment(AppModel.self) private var model
    @Environment(\.dismissWindow) private var dismissWindow
    @State private var usedWords = false

    var body: some View {
        Group {
            if usedWords, !model.isLocked {
                ChangePasswordForm(title: "Choose a new password?", text: "You used your recovery words. If you forgot your password or PIN, choose a new one now.", cancelTitle: "Not now", done: close)
                    .frame(width: 500)
            } else {
                form
            }
        }
        .onChange(of: model.isLocked, initial: true) {
            if !model.isLocked, !usedWords {
                close()
            }
        }
        .onDisappear {
            model.door.refuse()
            usedWords = false
        }
        .bringToFront()
    }

    var form: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                IconTile(symbol: "lock.fill", color: .blue, size: 44)
                SheetTitle(title: "Unlock FitVault", text: text)
            }
            if let problem = model.door.problem {
                SettingsNote(problem, style: Color.statusWarning)
            }
            UnlockForm(button: "Unlock", reason: "unlock FitVault", cancel: close, unlock: unlock)
        }
        .padding(20)
        .frame(width: 420)
    }

    var text: String {
        model.door.caller.map { "\($0.name) asks for data. You can still refuse after you unlock." } ?? "Then it can sync and answer AI apps."
    }

    func unlock(_ way: VaultUnlock) async throws {
        if case .words = way {
            usedWords = true
        }
        do {
            try await model.door.unlock(with: way)
        } catch {
            usedWords = false
            throw error
        }
        Task { await model.tick() }
    }

    func close() {
        dismissWindow(id: Self.id)
    }
}
