import FitVaultCore
import Foundation
import MCP

public enum FitVaultServer {
    public static let instructions = """
    FitVault is the user's local copy of their Garmin Connect data plus their coaching tables. It runs on their Mac; nothing leaves it except what you include in the conversation.
    Start with vault_overview to see today's date and which data exists. Units: kg, kcal, meters, seconds unless a column says _h or _min. Dates are local YYYY-MM-DD.
    Read tools never change anything. Write tools only touch coaching tables (goals, training and meal plans, grocery lists, notes, meal and strength logs); Garmin data is read-only. Bodyweight and height are logged by the user in Garmin Connect and arrive with the next sync.
    Use run_sql with describe_schema for anything the other tools don't cover.
    """

    public static func make(tools: VaultTools) async -> Server {
        let server = Server(
            name: "fitvault",
            version: Vault.version,
            title: "FitVault",
            instructions: instructions,
            capabilities: Server.Capabilities(
                prompts: .init(listChanged: false),
                tools: .init(listChanged: false)
            )
        )
        await server.withMethodHandler(ListTools.self) { _ in
            ListTools.Result(tools: tools.tools)
        }
        await server.withMethodHandler(CallTool.self) { params in
            await tools.call(params.name, arguments: params.arguments)
        }
        await server.withMethodHandler(ListPrompts.self) { _ in
            ListPrompts.Result(prompts: Prompts.all)
        }
        await server.withMethodHandler(GetPrompt.self) { params in
            try Prompts.get(params.name, arguments: params.arguments, today: tools.today)
        }
        return server
    }
}
