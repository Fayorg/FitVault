import ArgumentParser
import Foundation

struct StatusCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "status",
        abstract: "Show what is in the vault and how syncing is going."
    )

    @OptionGroup var options: VaultOptions

    func run() async throws {
        try await options.run(.status)
    }
}

struct DatabaseCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "db",
        abstract: "Database helpers.",
        subcommands: [Path.self]
    )

    struct Path: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Print the database file path.")

        @OptionGroup var options: VaultOptions

        func run() async throws {
            print(options.vault.paths.database.path)
        }
    }
}
