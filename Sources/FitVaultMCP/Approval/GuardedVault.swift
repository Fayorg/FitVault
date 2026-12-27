import FitVaultCore
import Foundation
import GarminPersonalAPI
import MCP

enum ApprovalReply {
    static let refused = "The user didn't allow this. Don't ask for the same thing again and don't look for another way to get it. Go on without it, or ask the user what they'd like to do."
    static let waiting = "The user hasn't answered yet. Tell them FitVault is asking for permission in the menu bar, then call this tool again with exactly the same arguments. Don't look for another way to get the data."
    static let unreachable = "FitVault asks the user before it shares or changes data, but the FitVault app isn't running and couldn't be opened. Ask the user to open FitVault, then try again. Don't look for another way to get the data."

    static let locked = "FitVault is locked and the user didn't unlock it. Ask them to click the FitVault icon in the menu bar and unlock it, then try again. Don't look for another way to get the data."
    static let unlocking = "FitVault is locked and is asking the user to unlock it. Tell them, then call this tool again with exactly the same arguments. Don't look for another way to get the data."

    static let instructions = """

    The user has FitVault ask them before data is shared or changed. A question can appear on their screen for each call, and the call waits for the answer.
    Ask only for the days you need. Before reading several kinds of data, call request_access once.
    If a tool says the user hasn't answered yet, tell them, then call it again with the same arguments. If they say no, accept it.
    """
}

enum CommandReply {
    static let refused = "The user didn't allow this. Don't look for another way to get the data."
    static let waiting = "Nobody answered the question in FitVault. Run this again when you're at your Mac."
    static let locked = "FitVault is locked. Click its icon in the menu bar and unlock it, then run this again."
    static let location = "Sharing GPS locations is off in FitVault Settings, so this works only without --gps. You can export the file in the FitVault app."
}

public struct GuardedVault: Sendable {
    static let commandPatience: Duration = .seconds(600)

    let desk: ApprovalDesk
    let vault: Vault
    let door: UnlockDesk?
    let patience: Duration

    public init(desk: ApprovalDesk, vault: Vault, door: UnlockDesk? = nil, patience: Duration = .seconds(50)) {
        self.desk = desk
        self.vault = vault
        self.door = door
        self.patience = patience
    }

    public func handle(_ request: AppRequest, from caller: Caller) async -> ToolAnswer {
        let deadline = ContinuousClock.now + patience
        switch await door?.wait(for: caller, patience: patience) ?? .open {
        case .open: break
        case .refused: return .failure(ApprovalReply.locked)
        case .waiting: return .failure(ApprovalReply.unlocking)
        }
        let tools: VaultTools
        do {
            tools = try VaultTools.open(vault: vault)
        } catch {
            return .failure("FitVault couldn't open the vault: \(error.localizedDescription)")
        }
        tools.applySettings()
        guard vault.asksBeforeAI else {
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
            switch await desk.ask(access, from: caller, patience: ContinuousClock.now.duration(to: deadline)) {
            case .allowed: break
            case .refused: return .failure(ApprovalReply.refused)
            case .waiting: return .failure(ApprovalReply.waiting)
            }
        }
        return await run(request, tools, withholding: await withheld(request, tools, caller).sorted())
    }

    public func run(_ command: AppCommand, from caller: Caller, print: @escaping VaultCommands.Printer) async -> Int32 {
        do {
            guard await door?.wait(for: caller, patience: Self.commandPatience) ?? .open == .open else {
                throw CommandError(CommandReply.locked)
            }
            if vault.asksBeforeAI, let access = try await VaultTools.open(vault: vault).access(to: command) {
                switch await desk.ask(access, from: caller, patience: Self.commandPatience) {
                case .allowed: break
                case .refused: throw CommandError(CommandReply.refused)
                case .waiting: throw CommandError(CommandReply.waiting)
                }
            }
            return try await VaultCommands(vault: vault, handsOver: true, print: print).run(command)
        } catch {
            print(.problem("Error: \((error as? ToolError)?.message ?? error.localizedDescription)"))
            return 1
        }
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
        lock.isOn || LockSwitch.isPending(paths) || (try? loadSettings())?.askBeforeAI ?? true
    }
}
