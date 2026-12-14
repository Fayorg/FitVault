import FitVaultCore
import FitVaultMCP
import Foundation
import MCP

let arguments = Array(CommandLine.arguments.dropFirst())
var paths = Paths.default
if let index = arguments.firstIndex(of: "--home"), index + 1 < arguments.count {
    paths = Paths(root: URL(fileURLWithPath: (arguments[index + 1] as NSString).expandingTildeInPath, isDirectory: true))
}
if arguments.contains("--version") {
    print(Vault.version)
    exit(0)
}

do {
    let tools = try VaultTools.open(vault: Vault(paths: paths))
    let server = await FitVaultServer.make(tools: tools)
    try await server.start(transport: StdioTransport())
    await server.waitUntilCompleted()
} catch {
    FileHandle.standardError.write(Data("fitvault-mcp: \(error)\n".utf8))
    exit(1)
}
