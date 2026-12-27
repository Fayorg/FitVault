import ArgumentParser
import FitVaultCore
import Foundation
import GarminPersonalAPI

struct KeyCommand: AsyncParsableCommand {
    static let inApp = "Settings > Account"

    static let configuration = CommandConfiguration(
        commandName: "key",
        abstract: "Manage the Garmin Personal API key.",
        subcommands: [Status.self, Test.self, Store.self, Remove.self]
    )

    struct Status: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Show where the API key is read from.")

        @OptionGroup var options: VaultOptions

        func run() async throws {
            _ = try options.readableVault(inApp: KeyCommand.inApp)
            guard let source = await options.keyResolver.resolvedSource() else {
                print("No API key found. Run 'fitvault key set' or set GARMIN_PERSONAL_API_KEY.")
                throw ExitCode(1)
            }
            print("API key found in: \(source.rawValue)")
        }
    }

    struct Test: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Exchange the API key for an access token to check that it works.")

        @OptionGroup var options: VaultOptions

        func run() async throws {
            let vault = try options.readableVault(inApp: KeyCommand.inApp)
            let client = vault.makeClient(settings: try vault.loadSettings(), keyResolver: options.keyResolver)
            let token = try await client.accessToken(forceRefresh: true)
            let formatter = DateFormatter()
            formatter.dateStyle = .medium
            formatter.timeStyle = .short
            print("API key works. Access token valid until \(formatter.string(from: token.expiresAt)).")
        }
    }

    struct Store: AsyncParsableCommand {
        static let configuration = CommandConfiguration(commandName: "set", abstract: "Store the API key in the macOS Keychain (read from the terminal or stdin).")

        @OptionGroup var options: VaultOptions

        func run() async throws {
            let vault = try options.readableVault(inApp: KeyCommand.inApp)
            let value = Console.secret("Garmin Personal API key: ")
            guard let key = value?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else {
                throw ValidationError("No key was entered.")
            }
            try vault.saveAPIKey(key)
            print("API key saved to the Keychain.")
        }
    }

    struct Remove: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Remove the API key from the macOS Keychain.")

        @OptionGroup var options: VaultOptions

        func run() async throws {
            let vault = try options.readableVault(inApp: KeyCommand.inApp)
            try vault.saveAPIKey(nil)
            print("API key removed from the Keychain.")
        }
    }
}
