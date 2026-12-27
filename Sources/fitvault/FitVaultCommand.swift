import ArgumentParser
import FitVaultCore
import FitVaultMCP
import Foundation
import GarminPersonalAPI

@main
struct FitVaultCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "fitvault",
        abstract: "Keep a local, private copy of your Garmin Connect data.",
        version: Vault.version,
        subcommands: [SyncCommand.self, SetupCommand.self, StatusCommand.self, ExportCommand.self, BackupCommand.self, RestoreCommand.self, KeyCommand.self, ConnectCommand.self, AICommand.self, DatabaseCommand.self, FitCommand.self]
    )
}

struct VaultOptions: ParsableArguments {
    @Option(name: .customLong("home"), help: "FitVault data folder (default: ~/Library/Application Support/FitVault or $FITVAULT_HOME).")
    var home: String?

    @Option(name: .customLong("key-file"), help: "Read the Garmin API key from this file.")
    var keyFile: String?

    var vault: Vault {
        guard let home else {
            return Vault()
        }
        return Vault(paths: Paths(root: URL(fileURLWithPath: (home as NSString).expandingTildeInPath, isDirectory: true)))
    }

    var keyResolver: APIKeyResolver {
        vault.keyResolver(explicitFile: keyFile.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) })
    }

    var isLocked: Bool {
        let vault = vault
        return vault.lock.isOn || LockSwitch.isPending(vault.paths)
    }

    func readableVault(inApp place: String) throws -> Vault {
        guard !isLocked else {
            throw CommandError("Your vault is locked, so this works only in the FitVault app: \(place).")
        }
        return vault
    }

    @discardableResult
    func run(_ command: AppCommand, quiet: Bool = false) async throws -> SavedExport? {
        let vault = vault
        let saved = LastExport()
        let show: VaultCommands.Printer = { output in
            switch output {
            case .line(let text): print(text)
            case .progress(let text): if !quiet { Console.error(text) }
            case .problem(let text): Console.error(text)
            case .exported(let url, let bytes, let items): saved.value = SavedExport(url: url, bytes: bytes, items: items)
            case .finished: break
            }
        }
        let code = isLocked ? try await askApp(command, vault, show) : try await VaultCommands(vault: vault, keyResolver: keyResolver, print: show).run(command)
        guard code == 0 else {
            throw ExitCode(code)
        }
        return saved.value
    }

    private func askApp(_ command: AppCommand, _ vault: Vault, _ show: @escaping VaultCommands.Printer) async throws -> Int32 {
        guard keyFile == nil else {
            throw CommandError("--key-file can't be used while your vault is locked.")
        }
        let app = FitVaultApp.bundle(containing: Bundle.main.executableURL)
        do {
            return try await AppClient.run(
                AppRequest(client: .commandLine, command: command),
                on: vault.paths.aiSocket,
                launch: FitVaultApp.launcher(for: app, paths: vault.paths),
                print: show
            )
        } catch AppSocketError.notListening {
            throw CommandError("Your vault is locked and only the FitVault app can open it. Open FitVault, then run this again.")
        }
    }
}

struct SavedExport: Sendable {
    let url: URL
    let bytes: Int64
    let items: Int
}

private final class LastExport: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: SavedExport?

    var value: SavedExport? {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

enum Console {
    static var isInteractive: Bool {
        isatty(STDIN_FILENO) == 1
    }

    static func error(_ message: String) {
        FileHandle.standardError.write(Data((message + "\n").utf8))
    }

    static func prompt(_ message: String) -> String? {
        print(message, terminator: "")
        fflush(stdout)
        return readLine()?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func secret(_ message: String) -> String? {
        let value: String?
        if isInteractive {
            var buffer = [CChar](repeating: 0, count: 4096)
            value = readpassphrase(message, &buffer, buffer.count, 0).map { String(cString: $0) }
            buffer.withUnsafeMutableBufferPointer { pointer in
                for index in pointer.indices {
                    pointer[index] = 0
                }
            }
        } else {
            value = readLine(strippingNewline: true)
        }
        return value
    }

    static func confirm(_ message: String) -> Bool {
        ["y", "yes"].contains((prompt("\(message) [y/N] ") ?? "").lowercased())
    }
}
