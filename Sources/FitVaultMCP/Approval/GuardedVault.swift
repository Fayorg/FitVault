import FitVaultCore
import Foundation
import GarminPersonalAPI
import MCP

enum ApprovalReply {
    static let refused = "The user didn't allow this. Don't ask for the same thing again and don't look for another way to get it. Go on without it, or ask the user what they'd like to do."
    static let waiting = "The user hasn't answered yet. Tell them FitVault is asking for permission in the menu bar, then call this tool again with exactly the same arguments. Don't look for another way to get the data."
    static let unreachable = "FitVault asks the user before it shares or changes data, but the FitVault app isn't running and couldn't be opened. Ask the user to open FitVault, then try again. Don't look for another way to get the data."

    static let eachRequest = "The user answers every request on its own, so nothing can be allowed in advance. Go on and call the tools you need. Each of them asks."

    static let locked = "FitVault is locked and the user didn't unlock it. Ask them to click the FitVault icon in the menu bar and unlock it, then try again. Don't look for another way to get the data."
    static let unlocking = "FitVault is locked and is asking the user to unlock it. Tell them, then call this tool again with exactly the same arguments. Don't look for another way to get the data."

    static let instructions = """

    The user has FitVault ask them before data is shared or changed. A question can appear on their screen for each call, and the call waits for the answer.
    Ask only for the kinds of data and the days you need. Before calling several reading tools, call request_access once with everything you'll read. Deleting always asks.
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
        guard vault.asksBeforeAI else {
            return await tools.answerWithoutAsking(request, from: caller)
        }
        let access: AccessRequest?
        do {
            access = try await tools.access(to: request)
        } catch {
            return await ToolAnswer.catching { throw error }
        }
        if request.tool == "request_access", await desk.period == .everyTime {
            return ToolAnswer(text: ApprovalReply.eachRequest, isError: false)
        }
        guard let access else {
            return await tools.answer(request)
        }
        switch await desk.ask(access, from: caller, patience: ContinuousClock.now.duration(to: deadline)) {
        case .allowed(let allowance): return await tools.answer(request, reading: access, from: caller, allowed: allowance)
        case .refused: return .failure(ApprovalReply.refused)
        case .waiting: return .failure(ApprovalReply.waiting)
        }
    }

    public func run(_ command: AppCommand, from caller: Caller, print: @escaping VaultCommands.Printer) async -> Int32 {
        do {
            guard await door?.wait(for: caller, patience: Self.commandPatience) ?? .open == .open else {
                throw CommandError(CommandReply.locked)
            }
            let tools = vault.asksBeforeAI ? try VaultTools.open(vault: vault) : nil
            guard let tools, let access = try await tools.access(to: command) else {
                return try await VaultCommands(vault: vault, handsOver: true, print: print).run(command)
            }
            switch await desk.ask(access, from: caller, patience: Self.commandPatience) {
            case .allowed(let allowance):
                let output = HeldOutput()
                let code = try await VaultCommands(vault: vault, handsOver: true, print: output.hold).run(command)
                if code == 0 {
                    try await tools.record(access, from: caller, allowed: allowance)
                }
                output.release(to: print)
                return code
            case .refused: throw CommandError(CommandReply.refused)
            case .waiting: throw CommandError(CommandReply.waiting)
            }
        } catch {
            print(.problem("Error: \((error as? ToolError)?.message ?? error.localizedDescription)"))
            return 1
        }
    }
}

private final class HeldOutput: @unchecked Sendable {
    private let lock = NSLock()
    private var outputs: [CommandOutput] = []

    func hold(_ output: CommandOutput) {
        lock.withLock { outputs.append(output) }
    }

    func release(to print: VaultCommands.Printer) {
        lock.withLock { outputs }.forEach(print)
    }
}

extension Vault {
    public var asksBeforeAI: Bool {
        lock.isOn || LockSwitch.isPending(paths) || (try? loadSettings())?.askBeforeAI ?? true
    }
}
