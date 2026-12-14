import ArgumentParser
import FitVaultCore
import Foundation
import GarminPersonalAPI

@main
struct FitVaultCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "fitvault",
        abstract: "Keep a local, private copy of your Garmin Connect data.",
        version: Vault.version,
        subcommands: [SyncCommand.self, SetupCommand.self, StatusCommand.self, ExportCommand.self, BackupCommand.self, KeyCommand.self, ConnectCommand.self, AICommand.self, DatabaseCommand.self, FitCommand.self]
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
        APIKeyResolver(explicitFile: keyFile.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) })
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
}
