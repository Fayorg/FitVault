import FitVaultCore
import Foundation
import GarminPersonalAPI
import MCP

enum ApprovalReply {
    static let refused = "The user didn't allow this. Don't ask for the same thing again and don't look for another way to get it. Go on without it, or ask the user what they'd like to do."
    static let waiting = "The user hasn't answered yet. Tell them FitVault is asking for permission in the menu bar, then call this tool again with exactly the same arguments. Don't look for another way to get the data."
    static let unreachable = "FitVault asks the user before it shares or changes data, but the FitVault app isn't running and couldn't be opened. Ask the user to open FitVault, then try again. Don't look for another way to get the data."

    static let instructions = """

    The user has FitVault ask them before data is shared or changed. A question can appear on their screen for each call, and the call waits for the answer.
    Ask only for the days you need. Before reading several kinds of data, call request_access once.
    If a tool says the user hasn't answered yet, tell them, then call it again with the same arguments. If they say no, accept it.
    """
}

public struct GuardedVault: Sendable {
    let desk: ApprovalDesk
    let asks: @Sendable () -> Bool
    let open: @Sendable () throws -> VaultTools

    public init(desk: ApprovalDesk, asks: @escaping @Sendable () -> Bool, open: @escaping @Sendable () throws -> VaultTools) {
        self.desk = desk
        self.asks = asks
        self.open = open
    }

    public init(desk: ApprovalDesk, vault: Vault) {
        self.init(desk: desk, asks: { vault.asksBeforeAI }, open: { try VaultTools.open(vault: vault) })
    }

    public func handle(_ request: AppRequest, from caller: Caller) async -> ToolAnswer {
        let tools: VaultTools
        do {
            tools = try open()
        } catch {
            return .failure("FitVault couldn't open the vault: \(error.localizedDescription)")
        }
        tools.applySettings()
        guard asks() else {
            return await run(request, tools, withholding: [])
        }
        let access: AccessRequest?
        do {
            if let tool = request.tool {
                access = try await tools.access(to: tool, arguments: request.arguments)
            } else {
                access = tools.access(toResource: request.resource ?? "")
            }
        } catch {
            return await ToolAnswer.catching { throw error }
        }
        if let access {
            switch await desk.ask(access, from: caller) {
            case .allowed: break
            case .refused: return .failure(ApprovalReply.refused)
            case .waiting: return .failure(ApprovalReply.waiting)
            }
        }
        return await run(request, tools, withholding: await withheld(request, tools, caller).sorted())
    }

    private func run(_ request: AppRequest, _ tools: VaultTools, withholding keys: [String]) async -> ToolAnswer {
        if let tool = request.tool {
            return await tools.answer(tool, arguments: request.arguments, withholding: keys)
        }
        return await ToolAnswer.catching {
            try await tools.resource(request.resource ?? "")
        }
    }

    private func withheld(_ request: AppRequest, _ tools: VaultTools, _ caller: Caller) async -> [String] {
        guard let tool = request.tool else {
            return []
        }
        var keys: [String] = []
        for extra in tools.extras(of: tool, arguments: request.arguments) where await !desk.covers(.read([extra.need]), for: caller) {
            keys += extra.keys
        }
        return keys
    }
}

extension Vault {
    public var asksBeforeAI: Bool {
        (try? loadSettings())?.askBeforeAI ?? true
    }
}
