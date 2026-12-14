import ArgumentParser
import FitVaultCore
import Foundation
import GarminPersonalAPI

struct ConnectCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "connect",
        abstract: "Manage the optional Garmin Connect web sign-in (unofficial).",
        discussion: """
        Connect web is an optional, unofficial second source used only for data the Personal API \
        does not offer, starting with 15-minute steps. You sign in on Garmin's own page in your \
        browser; FitVault never sees your password and keeps only the session tokens in the Keychain. \
        Garmin can change or block this interface at any time.
        """,
        subcommands: [Login.self, Status.self, Test.self, Logout.self]
    )

    struct Login: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Sign in on Garmin's page in your browser and turn Connect web on.")

        @OptionGroup var options: VaultOptions

        @Option(help: "Seconds to wait for the browser sign-in.")
        var timeout: Int = 600

        @Flag(name: .customLong("no-browser"), help: "Print the sign-in address instead of opening the browser.")
        var noBrowser = false

        func run() async throws {
            print(ConnectText.disclaimer)
            let noBrowser = noBrowser
            let account = ConnectWebAccount(vault: options.vault)
            let result = try await account.signIn(timeout: TimeInterval(timeout)) { url in
                if noBrowser {
                    print("Open this address in your browser to sign in:")
                    print(url.absoluteString)
                } else {
                    print("Opening Garmin's sign-in page in your browser…")
                    try ConnectText.open(url)
                    print("If nothing opened, visit: \(url.absoluteString)")
                }
                print("Waiting for the sign-in to finish (Ctrl-C to cancel)…")
            }
            print("Signed in to Garmin Connect. Connect web is on.")
            if !result.accountChecked {
                print("FitVault could not yet check that this is the same Garmin account as your API key. Sync your profile first and sign in again if you use more than one Garmin account.")
            }
            print("Run 'fitvault sync' to download 15-minute steps.")
        }
    }

    struct Status: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Show whether Connect web is on and signed in.")

        @OptionGroup var options: VaultOptions

        @Flag(name: .customLong("show-account"), help: "Also show the Garmin account's display name.")
        var showAccount = false

        func run() async throws {
            let vault = options.vault
            let settings = try vault.loadSettings()
            let state = await ConnectWebAccount(vault: vault).state(settings: settings)
            for line in ConnectText.lines(state, showAccount: showAccount) {
                print(line)
            }
        }
    }

    struct Test: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Fetch one day of 15-minute steps to check the sign-in. Writes nothing to the vault.")

        @OptionGroup var options: VaultOptions

        @Option(help: "Day to fetch (YYYY-MM-DD, default today).")
        var date: String?

        func run() async throws {
            let day: CalendarDate
            if let date {
                guard let parsed = CalendarDate(date) else {
                    throw ValidationError("Use a date like 2026-12-13.")
                }
                day = parsed
            } else {
                day = .today()
            }
            let result = try await ConnectWebAccount(vault: options.vault).test(day: day)
            var line = "\(day): \(result.buckets) buckets, \(result.steps) steps"
            if let total = result.dailySummarySteps {
                line += " (daily summary: \(total))"
            }
            print(line)
            if result.buckets == 0 {
                print("Garmin returned no 15-minute data for this day.")
            } else if result.isPlaceholder {
                print("Garmin returned an empty placeholder. It archives older intraday data, which then comes back empty.")
            }
        }
    }

    struct Logout: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Remove the Connect web sign-in from the Keychain and turn Connect web off. Synced data stays.")

        @OptionGroup var options: VaultOptions

        func run() async throws {
            try await ConnectWebAccount(vault: options.vault).signOut()
            print("Signed out of Garmin Connect web and turned it off. Synced 15-minute steps stay in the vault.")
        }
    }
}

enum ConnectText {
    static let disclaimer = """
    Garmin Connect web is unofficial: it uses the same interface as Garmin's own apps, which Garmin \
    can change or block. FitVault uses it only for data the Personal API lacks. You sign in on Garmin's \
    page; FitVault never sees your password.
    """

    static func open(_ url: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = [url.absoluteString]
        try process.run()
        process.waitUntilExit()
    }

    static func date(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }

    static func summary(_ state: ConnectWebState) -> String {
        guard state.enabled else {
            return state.hasSession ? "off (signed in)" : "off"
        }
        switch state.session {
        case .signedIn:
            return "on, signed in"
        case .signedOut:
            return "on, not signed in (run 'fitvault connect login')"
        case .signInRequired:
            return "on, sign-in needed (run 'fitvault connect login')"
        case .coolingDown(let until):
            return "on, paused until \(date(until)) because Garmin asked FitVault to slow down"
        case .unreadable(let message):
            return "on, session unreadable: \(message)"
        }
    }

    static func lines(_ state: ConnectWebState, showAccount: Bool) -> [String] {
        var lines = ["Garmin Connect web (unofficial): \(summary(state))"]
        if let signedInAt = state.signedInAt {
            lines.append("Signed in: \(date(signedInAt))")
        }
        if let access = state.accessTokenExpiresAt, state.hasSession {
            lines.append("Access token valid until: \(date(access)) (renewed automatically)")
        }
        if let refresh = state.refreshTokenExpiresAt, state.hasSession {
            lines.append("Sign-in valid until: \(date(refresh)) (extended each time the access token renews)")
        }
        if showAccount, let name = state.displayName {
            lines.append("Account: \(name)")
        }
        return lines
    }
}
