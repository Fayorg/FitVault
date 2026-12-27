import Foundation
import Observation
import Swingback
import WebKit

@MainActor
@Observable
final class Feedback {
    static let windowID = "feedback"

    let portal: URL?
    private(set) var isReady = false

    init(portal: URL? = AppLinks.feedback) {
        self.portal = portal
        guard let portal else {
            return
        }
        Swingback.configure(portal: portal, token: { nil }) { [weak self] event in
            if case .ready = event {
                self?.isReady = true
            }
        }
    }

    func startLoading() {
        isReady = false
    }

    static var versionInfo: String {
        let system = ProcessInfo.processInfo.operatingSystemVersion
        return "FitVault \(Updater.version), macOS \(system.majorVersion).\(system.minorVersion).\(system.patchVersion)"
    }

    static func removeWebData() async {
        await WKWebsiteDataStore.default().removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
    }
}
