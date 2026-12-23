import Foundation
import Observation
import Sparkle

@MainActor
@Observable
final class Updater {
    static let betaKey = "betaUpdates"
    static let betaCheckInterval: TimeInterval = 3600

    private let controller: SPUStandardUpdaterController
    private let delegate = UpdaterDelegate()
    private let driverDelegate = UpdaterDriverDelegate()
    private(set) var availableVersion: String?
    private(set) var betaUpdates = UserDefaults.standard.bool(forKey: Updater.betaKey)

    init() {
        controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: delegate, userDriverDelegate: driverDelegate)
        delegate.usesBetaFeed = betaUpdates
        delegate.onUpdateFound = { [weak self] version in
            self?.availableVersion = version
        }
        delegate.onNoUpdate = { [weak self] in
            self?.availableVersion = nil
        }
        driverDelegate.onScheduledUpdate = { [weak self] version in
            self?.availableVersion = version
        }
        if Updater.isConfigured {
            controller.startUpdater()
        }
    }

    static var isConfigured: Bool {
        !(info("SUPublicEDKey") ?? "").isEmpty
    }

    static var betaFeed: String? {
        info("FitVaultBetaFeedURL")
    }

    static var regularCheckInterval: TimeInterval {
        (Bundle.main.object(forInfoDictionaryKey: "SUScheduledCheckInterval") as? NSNumber)?.doubleValue ?? 86400
    }

    static var isBeta: Bool {
        (info("CFBundleShortVersionString") ?? "").contains("-beta.")
    }

    static var version: String {
        let short = info("CFBundleShortVersionString") ?? "?"
        return isBeta ? short : "\(short) (\(info("CFBundleVersion") ?? "?"))"
    }

    private static func info(_ key: String) -> String? {
        Bundle.main.object(forInfoDictionaryKey: key) as? String
    }

    var updateAvailable: Bool {
        availableVersion != nil
    }

    var automaticallyChecks: Bool {
        get { controller.updater.automaticallyChecksForUpdates }
        set { controller.updater.automaticallyChecksForUpdates = newValue }
    }

    var canCheck: Bool {
        Updater.isConfigured && controller.updater.canCheckForUpdates
    }

    var lastCheck: Date? {
        controller.updater.lastUpdateCheckDate
    }

    func checkForUpdates() {
        availableVersion = nil
        controller.checkForUpdates(nil)
    }

    func setBetaUpdates(_ enabled: Bool) {
        guard enabled != betaUpdates else {
            return
        }
        betaUpdates = enabled
        UserDefaults.standard.set(enabled, forKey: Updater.betaKey)
        delegate.usesBetaFeed = enabled
        if !controller.updater.sessionInProgress {
            availableVersion = nil
        }
        controller.updater.updateCheckInterval = enabled ? Updater.betaCheckInterval : Updater.regularCheckInterval
        controller.updater.resetUpdateCycle()
    }
}

@MainActor
final class UpdaterDelegate: NSObject, SPUUpdaterDelegate {
    var usesBetaFeed = false
    var onUpdateFound: ((String) -> Void)?
    var onNoUpdate: (() -> Void)?

    func feedURLString(for updater: SPUUpdater) -> String? {
        usesBetaFeed ? Updater.betaFeed : nil
    }

    func updater(_ updater: SPUUpdater, shouldProceedWithUpdate updateItem: SUAppcastItem, updateCheck: SPUUpdateCheck) throws {
        guard usesBetaFeed, updateCheck == .updatesInBackground, !updater.automaticallyDownloadsUpdates else {
            return
        }
        onUpdateFound?(updateItem.displayVersionString)
        throw NSError(
            domain: SUSparkleErrorDomain,
            code: Int(SUError.noUpdateError.rawValue),
            userInfo: [NSLocalizedDescriptionKey: "FitVault \(updateItem.displayVersionString) waits for the Update button."]
        )
    }

    func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem, immediateInstallationBlock immediateInstallHandler: @escaping () -> Void) -> Bool {
        if usesBetaFeed {
            onUpdateFound?(item.displayVersionString)
        }
        return false
    }

    func updaterDidNotFindUpdate(_ updater: SPUUpdater, error: any Error) {
        onNoUpdate?()
    }
}

@MainActor
final class UpdaterDriverDelegate: NSObject, @preconcurrency SPUStandardUserDriverDelegate {
    var onScheduledUpdate: ((String) -> Void)?

    var supportsGentleScheduledUpdateReminders: Bool {
        true
    }

    func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool) -> Bool {
        immediateFocus
    }

    func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState) {
        guard !state.userInitiated else {
            return
        }
        onScheduledUpdate?(update.displayVersionString)
    }
}
