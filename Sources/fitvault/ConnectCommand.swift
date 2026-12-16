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
        does not offer: 15-minute steps and the sleep stage timeline. You sign in on Garmin's own page in your \
        browser; FitVault never sees your password and keeps only the session tokens in the Keychain. \
        Garmin can change or block this interface at any time.
        """,
        subcommands: [Login.self, Status.self, Test.self, Restore.self, Logout.self]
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
            print("Run 'fitvault sync' to download 15-minute steps and sleep stages.")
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
            let account = ConnectWebAccount(vault: vault)
            let state = await account.state(settings: settings)
            for line in ConnectText.lines(state, showAccount: showAccount) {
                print(line)
            }
            for line in ConnectText.paceLines(state: state, settings: settings, progress: account.restoreProgress(settings: settings)) {
                print(line)
            }
        }
    }

    struct Restore: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Turn the slow restore of archived days on or off.",
            discussion: "Garmin archives 15-minute steps and sleep stage timelines after a few months. While this is on, each sync asks Garmin to restore a few archived days (20 a day by default) and downloads them as soon as Garmin has them."
        )

        @OptionGroup var options: VaultOptions

        @Argument(help: "on or off")
        var state: String

        func run() async throws {
            guard state == "on" || state == "off" else {
                throw ValidationError("Use 'on' or 'off'.")
            }
            let vault = options.vault
            try ConnectWebAccount(vault: vault).setRestoreArchived(state == "on")
            for line in ConnectText.paceLines(state: nil, settings: try vault.loadSettings(), progress: nil) {
                print(line)
            }
        }
    }

    struct Test: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Fetch one day of 15-minute steps and that night's sleep stages to check the sign-in. Writes nothing to the vault.")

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
            if result.sleepSegments > 0 {
                print("Night ending \(day): \(result.sleepSegments) sleep stage segments")
            } else if result.sleepRecorded {
                print("Night ending \(day): no sleep stage timeline. Garmin archives older nights, which then come back without one.")
            } else {
                print("Night ending \(day): no sleep recorded.")
            }
        }
    }

    struct Logout: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Remove the Connect web sign-in from the Keychain and turn Connect web off. Synced data stays.")

        @OptionGroup var options: VaultOptions

        func run() async throws {
            try await ConnectWebAccount(vault: options.vault).signOut()
            print("Signed out of Garmin Connect web and turned it off. Synced 15-minute steps and sleep stages stay in the vault.")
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

    static func paceLines(state: ConnectWebState?, settings: Settings, progress: RestoreProgress?, now: Date = Date()) -> [String] {
        let pace = ConnectWebPace(state: state, progress: progress, settings: settings, now: now)
        var lines = ["Request pace: \(requestPace(pace.requestInterval))"]
        guard settings.connectWebRestoreArchived else {
            lines.append("Restoring archived days: off ('fitvault connect restore on' to turn it on)")
            return lines
        }
        guard let restore = pace.restore else {
            lines.append("Restoring archived days: on, \(settings.connectWebRestoresPerDay) a day")
            return lines
        }
        var line = "Archived days: \(restore.restored) restored, \(restore.waiting) waiting, \(restore.remaining) to go"
        if restore.unavailable > 0 {
            line += ", \(restore.unavailable) not available"
        }
        if let finish = pace.restoreFinish {
            line += " (done around \(day(finish)))"
        }
        lines.append(line)
        var quota = "Restores in the last 24 hours: \(pace.restoresUsed) of \(pace.restoresPerDay)"
        if let refused = pace.throttle(.restoresRefused) {
            quota += ". Garmin's daily limit was reached; requests resume after \(date(refused.until))"
        } else if let used = pace.throttle(.restoreQuotaUsed) {
            quota += ", next after \(date(used.until))"
        }
        lines.append(quota)
        return lines
    }

    static func requestPace(_ interval: TimeInterval) -> String {
        interval == 1 ? "1 request per second" : "1 request every \(interval.formatted(.number.precision(.fractionLength(0...1)))) seconds"
    }

    static func day(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return formatter.string(from: date)
    }

    static func restoreSummary(_ summary: RestoreSummary) -> String? {
        guard !summary.isEmpty else {
            return nil
        }
        var parts: [String] = []
        if summary.restored > 0 {
            parts.append("\(summary.restored) restored")
        }
        if summary.requested > 0 {
            parts.append("\(summary.requested) requested")
        }
        if summary.unavailable > 0 {
            parts.append("\(summary.unavailable) not available")
        }
        if summary.limitReached {
            parts.append("Garmin's daily limit reached")
        }
        if let problem = summary.problem {
            parts.append(problem)
        }
        return "Archived days: " + parts.joined(separator: ", ")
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
