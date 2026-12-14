import Foundation
import Observation
import Sparkle

@MainActor
@Observable
final class Updater {
    private let controller: SPUStandardUpdaterController
    private let delegate = UpdaterDriverDelegate()
    var updateAvailable = false

    init() {
        controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: nil, userDriverDelegate: delegate)
        delegate.onScheduledUpdate = { [weak self] in
            self?.updateAvailable = true
        }
        if Updater.isConfigured {
            controller.startUpdater()
        }
    }

    static var isConfigured: Bool {
        let key = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String ?? ""
        return !key.isEmpty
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
        updateAvailable = false
        controller.checkForUpdates(nil)
    }

    static var version: String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        return "\(short) (\(build))"
    }
}

@MainActor
final class UpdaterDriverDelegate: NSObject, @preconcurrency SPUStandardUserDriverDelegate {
    var onScheduledUpdate: (() -> Void)?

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
        onScheduledUpdate?()
    }
}
