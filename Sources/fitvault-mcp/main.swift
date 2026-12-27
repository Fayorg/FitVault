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
    let app = FitVaultApp.bundle(containing: Bundle.main.executableURL)
    let runner = ToolRunner(vault: Vault(paths: paths), launch: FitVaultApp.launcher(for: app, paths: paths))
    let server = try await FitVaultServer.start(runner, transport: StdioTransport())
    await server.waitUntilCompleted()
} catch {
    FileHandle.standardError.write(Data("fitvault-mcp: \(error)\n".utf8))
    exit(1)
}
