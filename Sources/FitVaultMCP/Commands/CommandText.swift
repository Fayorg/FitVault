import FitVaultCore
import Foundation
import GarminPersonalAPI

public enum CommandText {
    public static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    public static func date(_ date: Date) -> String {
        date.formatted(date: .abbreviated, time: .shortened)
    }

    public static func encryption(_ encrypted: Bool) -> String {
        encrypted ? "encrypted" : "not encrypted"
    }
}

enum StatusText {
    static func history(_ settings: Settings, start: CalendarDate) -> String {
        switch settings.historyChoice {
        case .everything?:
            return HistoryChoice.everything.title
        case .custom?, nil:
            return "since \(start)"
        case let choice?:
            return "\(choice.title) (since \(start))"
        }
    }

    static func pad(_ text: String, _ width: Int) -> String {
        text.count >= width ? text + " " : text + String(repeating: " ", count: width - text.count)
    }

    static func table(_ status: VaultStatus, settings: Settings) -> [String] {
        var lines = [pad("Dataset", 22) + pad("Data from", 12) + pad("Up to", 12) + pad("History", 10) + "Last error"]
        for dataset in Dataset.allCases {
            let enabled = settings.isEnabled(dataset)
            guard let state = status.states[dataset.rawValue] else {
                let off = dataset.source == .connectWeb && !settings.connectWebEnabled ? "off (Connect web)" : "disabled"
                lines.append(pad(dataset.rawValue, 22) + (enabled ? "never synced" : off))
                continue
            }
            let history = dataset.kind == .reference ? "-" : (state.backfillDone ? "done" : "pending")
            lines.append(
                pad(dataset.rawValue, 22)
                    + pad(state.dataFloor?.description ?? "-", 12)
                    + pad(state.newestSynced?.description ?? "-", 12)
                    + pad(history, 10)
                    + (state.lastError ?? "")
            )
        }
        lines.append("")
        lines += status.tables.map { pad($0.name, 22) + "\($0.rows)" }
        lines.append(pad("raw_payload", 22) + "\(status.rawPayloads)")
        lines.append(pad("activity files", 22) + "\(status.activityFiles)")
        return lines
    }
}

enum SyncText {
    static func time() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter.string(from: Date())
    }

    static func progress(_ event: SyncEvent) -> String? {
        switch event {
        case .started(let mode, let datasets):
            return "\(time()) \(mode == .backfill ? "Backfill" : "Sync") of \(datasets.count) datasets"
        case .datasetStarted(let dataset):
            return "\(time()) \(dataset.title)…"
        case .progress(let dataset, let detail):
            return "\(time())   \(dataset.rawValue): \(detail)"
        case .datasetFinished(let dataset, let records, let requests):
            let result = dataset.isRawOnly ? "kept as raw JSON" : "\(records) records"
            return "\(time())   \(dataset.rawValue) done: \(result), \(requests) requests"
        case .datasetFailed(let dataset, let message):
            return "\(time())   \(dataset.rawValue) FAILED: \(message)"
        case .datasetSkipped(let dataset, let reason):
            return "\(time())   \(dataset.rawValue) skipped: \(reason)"
        case .warning(let dataset, let message):
            return "\(time())   \(dataset.rawValue) warning: \(message)"
        case .finished:
            return nil
        }
    }

    static func summary(_ report: SyncReport) -> [String] {
        let seconds = Int(report.finishedAt.timeIntervalSince(report.startedAt))
        var lines = ["\(report.mode == .backfill ? "Backfill" : "Sync") finished in \(seconds / 60)m \(seconds % 60)s: \(report.requests) requests, \(report.records) records."]
        lines += report.failures.sorted { $0.key.rawValue < $1.key.rawValue }.map { "  \($0.key.rawValue): \($0.value)" }
        if let restore = report.restore, let line = ConnectText.restoreSummary(restore) {
            lines.append(line)
        }
        lines += report.sourceErrors.sorted { $0.key.rawValue < $1.key.rawValue }.map { "\($0.key.title) stopped: \($0.value)" }
        let skipped = report.skipped.filter { report.aborted == nil || $0.key.source != .personalAPI }
        for reason in Set(skipped.values).sorted() {
            let names = skipped.filter { $0.value == reason }.keys.map(\.rawValue).sorted().joined(separator: ", ")
            lines.append("Skipped \(names): \(reason)")
        }
        if let aborted = report.aborted {
            lines.append("Stopped early: \(aborted)")
        }
        return lines
    }
}

public enum ConnectText {
    static func date(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }

    public static func summary(_ state: ConnectWebState) -> String {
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

    public static func paceLines(state: ConnectWebState?, settings: Settings, progress: RestoreProgress?, now: Date = Date()) -> [String] {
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

    public static func restoreSummary(_ summary: RestoreSummary) -> String? {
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

    public static func lines(_ state: ConnectWebState, showAccount: Bool) -> [String] {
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
