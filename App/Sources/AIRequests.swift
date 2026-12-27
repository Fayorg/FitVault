import AppKit
import FitVaultCore
import FitVaultMCP
import Foundation

@MainActor
@Observable
final class AIRequests {
    nonisolated static let serverName = "fitvault-mcp"

    let desk = ApprovalDesk()
    private(set) var problem: String?
    private(set) var appsToRestart: [String] = []

    @ObservationIgnored private var listener: AppListener?
    @ObservationIgnored private var panel: ApprovalPanel?

    var isAsking: Bool {
        !desk.pending.isEmpty
    }

    func start(vault: Vault, isRestoring: @escaping @MainActor () -> Bool, save: @escaping @MainActor ([AIPermission]) -> Void) {
        guard listener == nil else {
            return
        }
        desk.permissionsChanged = save
        desk.pendingChanged = { [weak self] in
            self?.showQuestions()
        }
        let guarded = GuardedVault(desk: desk, vault: vault)
        do {
            listener = try AppListener(at: vault.paths.aiSocket) { request, pid in
                guard await !isRestoring() else {
                    return .failure("FitVault is restoring a backup. Try again in a few minutes.")
                }
                return await guarded.handle(request, from: Caller(client: request.client, pid: pid))
            }
            problem = nil
        } catch {
            problem = "FitVault can't answer AI apps: \(error.localizedDescription)"
        }
    }

    func findAppsToRestart(_ settings: FitVaultCore.Settings) async {
        guard settings.askBeforeAI, let start = settings.aiAskingSince else {
            appsToRestart = []
            return
        }
        appsToRestart = await Task.detached {
            let names = RunningProgram.all(named: Self.serverName)
                .filter { $0.startedAt < start }
                .map { $0.hostApplication?.deletingPathExtension().lastPathComponent ?? "An AI app in a terminal" }
            return Set(names).sorted()
        }.value
    }

    private func showQuestions() {
        guard isAsking else {
            panel?.orderOut(nil)
            return
        }
        let panel = panel ?? ApprovalPanel(desk: desk)
        self.panel = panel
        panel.present()
    }
}
