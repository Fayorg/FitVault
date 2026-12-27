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
