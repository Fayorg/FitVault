import ArgumentParser
import FitVaultCore
import Foundation
import GarminPersonalAPI

struct HistorySelection {
    let choice: HistoryChoice
    let customStart: CalendarDate?

    init(choice: HistoryChoice, customStart: CalendarDate? = nil) {
        self.choice = choice
        self.customStart = customStart
    }

    init?(argument: String) {
        let value = argument.trimmingCharacters(in: .whitespaces).lowercased()
        if let choice = HistoryChoice(rawValue: value), choice != .custom {
            self.init(choice: choice)
        } else if let date = CalendarDate(value) {
            self.init(choice: .custom, customStart: date)
        } else {
            return nil
        }
    }

    static func ask() throws -> HistorySelection {
        let choices = HistoryChoice.allCases
        print("How much history should FitVault download from Garmin?")
        for (index, choice) in choices.enumerated() {
            print("  \(index + 1). \(choice.title)")
        }
        while true {
            guard let answer = Console.prompt("Choose 1-\(choices.count): ") else {
                throw ValidationError("No history choice was made.")
            }
            guard let number = Int(answer), choices.indices.contains(number - 1) else {
                print("Please enter a number between 1 and \(choices.count).")
                continue
            }
            let choice = choices[number - 1]
            guard choice == .custom else {
                return HistorySelection(choice: choice)
            }
            while true {
                guard let text = Console.prompt("Start date (YYYY-MM-DD): ") else {
                    throw ValidationError("No start date was given.")
                }
                if let date = CalendarDate(text) {
                    return HistorySelection(choice: .custom, customStart: date)
                }
                print("That is not a valid date.")
            }
        }
    }
}

struct SetupCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "setup",
        abstract: "Choose how much history to download."
    )

    @OptionGroup var options: VaultOptions

    @Option(help: "6m, 1y, 2y, 3y, 5y, all, or a start date (YYYY-MM-DD).")
    var history: String?

    func run() async throws {
        let vault = try options.readableVault(inApp: "Settings > Data")
        let selection: HistorySelection
        if let history {
            guard let parsed = HistorySelection(argument: history) else {
                throw ValidationError("Unknown history choice '\(history)'. Use 6m, 1y, 2y, 3y, 5y, all or YYYY-MM-DD.")
            }
            selection = parsed
        } else {
            guard Console.isInteractive else {
                throw ValidationError("Pass --history when not running in a terminal.")
            }
            selection = try HistorySelection.ask()
        }
        let settings = try await vault.applyHistory(selection.choice, customStart: selection.customStart)
        if selection.choice == .everything {
            print("History: \(selection.choice.title). FitVault finds where your data starts.")
        } else {
            print("History: since \(settings.historyStart?.description ?? "?").")
        }
    }
}
