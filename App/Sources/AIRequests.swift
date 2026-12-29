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
    private(set) var answeredRequests = 0

    @ObservationIgnored var confirm: (ApprovalQuestion) async -> Bool = { _ in true }
    @ObservationIgnored private var listener: AppListener?
    @ObservationIgnored private var panel: ApprovalPanel?

    var isAsking: Bool {
        !desk.pending.isEmpty
    }

    func apply(_ settings: FitVaultCore.Settings) {
        desk.permissions = settings.aiPermissions
        desk.period = settings.aiAnswerPeriod
    }

    func start(
        vault: Vault,
        door: UnlockDesk,
        busy: @escaping @MainActor () -> String?,
        save: @escaping @MainActor ([AIPermission]) -> Void,
        finished: @escaping @MainActor () async -> Void
    ) {
        guard listener == nil else {
            return
        }
        desk.permissionsChanged = save
        desk.pendingChanged = { [weak self] in
            self?.showQuestions()
        }
        let guarded = GuardedVault(desk: desk, vault: vault, door: door)
        do {
            listener = try AppListener(at: vault.paths.aiSocket) { [weak self] command, request, pid, print in
                if let reason = await busy() {
                    print(.problem(reason))
                    return 1
                }
                let code = await guarded.run(command, from: Caller(client: request.client, pid: pid), print: print)
                await finished()
                await self?.countAnswer()
                return code
            } handler: { [weak self] request, pid in
                if let reason = await busy() {
                    return .failure(reason)
                }
                let answer = await guarded.handle(request, from: Caller(client: request.client, pid: pid))
                await self?.countAnswer()
                return answer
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

    private func countAnswer() {
        answeredRequests += 1
    }

    private func showQuestions() {
        guard isAsking else {
            panel?.orderOut(nil)
            return
        }
        let panel = panel ?? ApprovalPanel(desk: desk, confirm: confirm)
        self.panel = panel
        panel.present()
    }
}
