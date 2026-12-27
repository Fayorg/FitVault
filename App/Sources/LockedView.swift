import AppKit
import FitVaultCore
import SwiftUI

struct LockedView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 14) {
            IconTile(symbol: "lock.fill", color: .blue, size: 48)
            VStack(spacing: 4) {
                Text("Your vault is locked")
                    .font(.title3.weight(.semibold))
                Text("FitVault can't sync or answer AI apps until you unlock it.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.center)
            UnlockButtons()
                .controlSize(.large)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct UnlockButtons: View {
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
                Task { await model.unlock() }
            } label: {
                Text(model.door.isAsking ? "Waiting for you…" : "Unlock")
                    .frame(maxWidth: 220)
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(model.door.isAsking)
            Button("Use recovery words…") {
                openWindow(id: UnlockWindow.id)
                NSApp.activate(ignoringOtherApps: true)
            }
            .buttonStyle(.link)
            .controlSize(.small)
        }
    }
}

struct UnlockWindow: View {
    static let id = "unlock"

    @Environment(AppModel.self) private var model
    @Environment(\.dismissWindow) private var dismissWindow
    @State private var working = false
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SheetTitle(title: "Unlock your vault", text: "Use this if Touch ID and your password don't work, or if you moved your vault to another Mac.")
            UnlockFields(working: working, message: message, button: "Unlock") {
                dismissWindow(id: Self.id)
            } unlock: { unlock in
                open(unlock)
            }
        }
        .padding(20)
        .frame(width: 460)
        .onChange(of: model.isLocked, initial: true) {
            if !model.isLocked {
                dismissWindow(id: Self.id)
            }
        }
        .bringToFront()
    }

    func open(_ unlock: BackupUnlock) {
        working = true
        message = nil
        Task {
            do {
                try await model.door.unlock(with: unlock)
                Task { await model.tick() }
            } catch {
                message = error.localizedDescription
            }
            working = false
        }
    }
}
