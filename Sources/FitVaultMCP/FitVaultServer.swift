import FitVaultCore
import Foundation
import MCP

public enum FitVaultServer {
    public static let instructions = """
    FitVault is the user's local copy of their Garmin Connect data plus their coaching tables. It runs on their Mac; nothing leaves it except what you include in the conversation.
    Start with vault_overview to see today's date and which data exists. Units: kg, kcal, meters, seconds unless a column says _h or _min. Dates are local YYYY-MM-DD.
    Read tools never change anything. Write tools only touch coaching tables (goals, training and meal plans, grocery lists, notes, meal and strength logs); Garmin data is read-only. Bodyweight and height are logged by the user in Garmin Connect and arrive with the next sync.
    Use run_sql with describe_schema for anything the other tools don't cover.
    For laps, sets, splits and second-by-second data of one activity, call activity_fit.
    For a weekly check-in, call weekly_checkin first and follow its steps.
    """

    public static let resources = [
        Resource(name: "schema", uri: "fitvault://schema", title: "Vault schema", description: "Tables, views, columns and units.", mimeType: "application/json"),
        Resource(name: "profile", uri: "fitvault://profile", title: "Profile and goals", description: "Garmin profile settings, active goals and the latest weight.", mimeType: "application/json"),
    ]

    final class Client: @unchecked Sendable {
        private let lock = NSLock()
        private var value = ClientInfo(name: "unknown")

        var info: ClientInfo {
            get { lock.withLock { value } }
            set { lock.withLock { value = newValue } }
        }
    }

    public static func start(_ runner: ToolRunner, transport: any Transport) async throws -> Server {
        let client = Client()
        let server = await make(runner, client: client)
        try await server.start(transport: transport) { info, _ in
            client.info = ClientInfo(name: info.name, title: info.title)
        }
        return server
    }

    static func make(_ runner: ToolRunner, client: Client) async -> Server {
        let server = Server(
            name: "fitvault",
            version: Vault.version,
            title: "FitVault",
            instructions: instructions + (runner.asks ? "\n" + ApprovalReply.instructions : ""),
            capabilities: Server.Capabilities(
                prompts: .init(listChanged: false),
                resources: .init(subscribe: false, listChanged: false),
                tools: .init(listChanged: false)
            )
        )
        await server.withMethodHandler(ListResources.self) { _ in
            ListResources.Result(resources: resources)
        }
        await server.withMethodHandler(ReadResource.self) { params in
            let text = try await runner.resource(params.uri, client: client.info)
            return ReadResource.Result(contents: [.text(text, uri: params.uri, mimeType: "application/json")])
        }
        await server.withMethodHandler(ListTools.self) { _ in
            ListTools.Result(tools: runner.asks ? [ToolCatalog.requestAccess] + ToolCatalog.all : ToolCatalog.all)
        }
        await server.withMethodHandler(CallTool.self) { params in
            try await runner.call(params.name, arguments: params.arguments, client: client.info).result
        }
        await server.withMethodHandler(ListPrompts.self) { _ in
            ListPrompts.Result(prompts: Prompts.all)
        }
        await server.withMethodHandler(GetPrompt.self) { params in
            try Prompts.get(params.name, arguments: params.arguments, today: runner.today)
        }
        return server
    }
}
