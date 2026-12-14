import ArgumentParser
import FitVaultCore
import Foundation

struct AICommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "ai",
        abstract: "Connect FitVault's MCP server to AI apps on this Mac.",
        discussion: "Apps: \(AIApp.all.map(\.id).joined(separator: ", ")).",
        subcommands: [List.self, Add.self, Remove.self, Show.self],
        defaultSubcommand: List.self
    )

    struct ServerOptions: ParsableArguments {
        @Option(name: .customLong("server"), help: "Path to fitvault-mcp (default: the one next to this command).")
        var server: String?

        func connector() throws -> Connector {
            if let server {
                let url = URL(fileURLWithPath: (server as NSString).expandingTildeInPath).standardizedFileURL
                guard FileManager.default.isExecutableFile(atPath: url.path) else {
                    throw ValidationError("\(url.path) isn't an executable file.")
                }
                return Connector(server: url.path)
            }
            let executable = Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])
            let sibling = executable.resolvingSymlinksInPath().deletingLastPathComponent().appendingPathComponent("fitvault-mcp")
            guard FileManager.default.isExecutableFile(atPath: sibling.path) else {
                throw ValidationError("Couldn't find fitvault-mcp next to this command. Pass --server with its path.")
            }
            return Connector(server: sibling.path)
        }
    }

    struct AppArgument: ParsableArguments {
        @Argument(help: "The app, e.g. claude-desktop, claude-code, codex or gemini. Run 'fitvault ai list' to see them all.")
        var app: String

        func resolve() throws -> AIApp {
            guard let app = AIApp.named(app) else {
                throw ValidationError("Unknown app '\(app)'. Choose one of: \(AIApp.all.map(\.id).joined(separator: ", ")).")
            }
            return app
        }
    }

    struct List: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Show which AI apps are connected.")

        @OptionGroup var options: ServerOptions

        func run() async throws {
            let connector = try options.connector()
            var rows: [(String, String, String)] = []
            for app in AIApp.all where app != .other {
                rows.append((app.id, app.name, await describe(app, connector)))
            }
            let idWidth = rows.map(\.0.count).max() ?? 0
            let nameWidth = rows.map(\.1.count).max() ?? 0
            for (id, name, status) in rows {
                print("\(id.padding(toLength: idWidth, withPad: " ", startingAt: 0))  \(name.padding(toLength: nameWidth, withPad: " ", startingAt: 0))  \(status)")
            }
            print("")
            print("Server: \(connector.server)")
            print("Connect an app with 'fitvault ai add <app>'. 'fitvault ai show other' prints a config for any other MCP app.")
        }

        func describe(_ app: AIApp, _ connector: Connector) async -> String {
            let state = await connector.state(of: app)
            switch state {
            case .connected:
                return "Connected"
            case .otherCommand(let command):
                return "Uses another copy of FitVault: \(command)"
            case .unreadable(let message):
                return "Can't read its config: \(message)"
            case .notConnected:
                guard await connector.isInstalled(app) else {
                    return "Not found on this Mac"
                }
                return app.isManual ? "Not connected (add by hand: fitvault ai show \(app.id))" : "Not connected"
            }
        }
    }

    struct Add: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Connect FitVault to an app.")

        @OptionGroup var target: AppArgument
        @OptionGroup var options: ServerOptions

        func run() async throws {
            let app = try target.resolve()
            let connector = try options.connector()
            let outcome: ConnectOutcome
            do {
                outcome = try await connector.connect(app)
            } catch let error as ConnectError {
                Console.error(error.message)
                throw ExitCode(1)
            }
            switch outcome {
            case .unchanged:
                print("FitVault is already connected to \(app.name).")
            case .openedApp:
                print("Opened \(app.name) to finish adding FitVault.")
            case .changed(let backup):
                print("Connected FitVault to \(app.name).")
                if let backup {
                    print("The previous config was saved as \(backup.path).")
                }
            }
            if outcome != .unchanged, let hint = app.reloadHint {
                print(hint)
            }
        }
    }

    struct Remove: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Disconnect FitVault from an app.")

        @OptionGroup var target: AppArgument
        @OptionGroup var options: ServerOptions

        func run() async throws {
            let app = try target.resolve()
            let connector = try options.connector()
            do {
                switch try await connector.disconnect(app) {
                case .unchanged, .openedApp:
                    print("FitVault isn't connected to \(app.name).")
                case .changed(let backup):
                    print("Disconnected FitVault from \(app.name).")
                    if let backup {
                        print("The previous config was saved as \(backup.path).")
                    }
                }
            } catch let error as ConnectError {
                Console.error(error.message)
                throw ExitCode(1)
            }
        }
    }

    struct Show: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Print the config to add FitVault to an app by hand.")

        @OptionGroup var target: AppArgument
        @OptionGroup var options: ServerOptions

        func run() async throws {
            let app = try target.resolve()
            let connector = try options.connector()
            print(connector.instructions(for: app))
            print("")
            print(connector.snippet(for: app))
        }
    }
}
