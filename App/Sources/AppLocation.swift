import AppKit
import Darwin

@MainActor
enum AppLocation {
    static let dontAskKey = "dontOfferMoveToApplications"
    static let appName = "FitVault.app"

    enum MoveError: LocalizedError {
        case stillRunning(URL)

        var errorDescription: String? {
            switch self {
            case .stillRunning(let url):
                return "The copy in \(AppLocation.display(url.deletingLastPathComponent())) is still running. Quit it and try again."
            }
        }
    }

    static var bundleURL: URL {
        Bundle.main.bundleURL.standardizedFileURL
    }

    static var originalURL: URL {
        translocatedOriginal(of: bundleURL) ?? bundleURL
    }

    nonisolated static var applicationFolders: [URL] {
        [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true).appendingPathComponent("Applications", isDirectory: true),
        ]
    }

    static var canMove: Bool {
        Updater.isConfigured && !isInApplications(bundleURL)
    }

    static var locationDescription: String {
        let original = originalURL
        if isReadOnly(original) {
            return "a disk image"
        }
        let folder = original.deletingLastPathComponent()
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        if let downloads, folder.resolvingSymlinksInPath().path == downloads.resolvingSymlinksInPath().path {
            return "your Downloads folder"
        }
        return display(folder)
    }

    nonisolated static func isInApplications(_ url: URL) -> Bool {
        let path = url.resolvingSymlinksInPath().path
        return applicationFolders.contains { path.hasPrefix($0.resolvingSymlinksInPath().path + "/") }
    }

    static func contains(_ path: String) -> Bool {
        let target = URL(fileURLWithPath: path).standardizedFileURL.path
        return [bundleURL, originalURL].contains { target.hasPrefix($0.path + "/") }
    }

    nonisolated static func isReadOnly(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.volumeIsReadOnlyKey]))?.volumeIsReadOnly ?? false
    }

    nonisolated static func display(_ url: URL) -> String {
        (url.path as NSString).abbreviatingWithTildeInPath
    }

    static func offerMoveAtLaunch() -> Bool {
        guard canMove, !UserDefaults.standard.bool(forKey: dontAskKey) else {
            return false
        }
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Move FitVault to the Applications folder?"
        alert.informativeText = "FitVault is running from \(locationDescription). Claude, the fitvault command and updates need it to stay in one place."
        alert.addButton(withTitle: "Move to Applications")
        alert.addButton(withTitle: "Not Now")
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "Don't ask again"
        let response = alert.runModal()
        if alert.suppressionButton?.state == .on {
            UserDefaults.standard.set(true, forKey: dontAskKey)
        }
        guard response == .alertFirstButtonReturn else {
            return false
        }
        return moveAndRelaunch()
    }

    @discardableResult
    static func moveAndRelaunch() -> Bool {
        do {
            let ejectVolume = diskImageVolume()
            let destination = try install()
            try relaunch(destination, ejecting: ejectVolume)
            NSApp.terminate(nil)
            return true
        } catch {
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "FitVault couldn't be moved"
            alert.informativeText = "\(error.localizedDescription)\n\nYou can drag FitVault to the Applications folder in the Finder instead."
            alert.runModal()
            return false
        }
    }

    static func install() throws -> URL {
        let manager = FileManager.default
        let original = originalURL
        if isInApplications(original) {
            removeQuarantine(from: original)
            return original
        }
        let destination = try destinationFolder().appendingPathComponent(appName, isDirectory: true)
        if manager.fileExists(atPath: destination.path) {
            try quitInstances(at: destination)
            try manager.trashItem(at: destination, resultingItemURL: nil)
        }
        try manager.copyItem(at: bundleURL, to: destination)
        removeQuarantine(from: destination)
        if !isReadOnly(original) {
            try? manager.trashItem(at: original, resultingItemURL: nil)
        }
        return destination
    }

    static func destinationFolder() throws -> URL {
        let manager = FileManager.default
        let writable = applicationFolders.filter { manager.isWritableFile(atPath: $0.path) }
        if let existing = writable.first(where: { manager.fileExists(atPath: $0.appendingPathComponent(appName).path) }) {
            return existing
        }
        if let system = writable.first {
            return system
        }
        let user = applicationFolders[1]
        try manager.createDirectory(at: user, withIntermediateDirectories: true)
        return user
    }

    static func quitInstances(at destination: URL) throws {
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
            .filter { $0 != NSRunningApplication.current && $0.bundleURL?.standardizedFileURL == destination.standardizedFileURL }
        others.forEach { $0.terminate() }
        let deadline = Date().addingTimeInterval(10)
        while others.contains(where: { !$0.isTerminated }), Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        if others.contains(where: { !$0.isTerminated }) {
            throw MoveError.stillRunning(destination)
        }
    }

    static func removeQuarantine(from bundle: URL) {
        var items = [bundle]
        if let enumerator = FileManager.default.enumerator(at: bundle, includingPropertiesForKeys: nil) {
            for case let url as URL in enumerator {
                items.append(url)
            }
        }
        for url in items {
            url.withUnsafeFileSystemRepresentation { path in
                if let path {
                    _ = removexattr(path, "com.apple.quarantine", XATTR_NOFOLLOW)
                }
            }
        }
    }

    static func diskImageVolume() -> URL? {
        let original = originalURL
        guard isReadOnly(original),
              let volume = (try? original.resourceValues(forKeys: [.volumeURLKey]))?.volume,
              volume.path.hasPrefix("/Volumes/")
        else {
            return nil
        }
        return volume
    }

    static func relaunch(_ app: URL, ejecting volume: URL?) throws {
        let script = """
        pid="$1"; volume="$2"; shift 2
        while /bin/kill -0 "$pid" 2>/dev/null; do /bin/sleep 0.2; done
        if [ -n "$volume" ]; then /usr/bin/hdiutil detach "$volume" -quiet || /usr/bin/hdiutil detach "$volume" -quiet -force || true; fi
        /usr/bin/open "$@"
        """
        var openArguments: [String] = []
        if let home = ProcessInfo.processInfo.environment["FITVAULT_HOME"], !home.isEmpty {
            openArguments += ["--env", "FITVAULT_HOME=\(home)"]
        }
        openArguments.append(app.path)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script, "sh", String(ProcessInfo.processInfo.processIdentifier), volume?.path ?? ""] + openArguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
    }

    private typealias IsTranslocatedFunction = @convention(c) (CFURL, UnsafeMutablePointer<Bool>, UnsafeMutablePointer<Unmanaged<CFError>?>?) -> DarwinBoolean
    private typealias OriginalPathFunction = @convention(c) (CFURL, UnsafeMutablePointer<Unmanaged<CFError>?>?) -> Unmanaged<CFURL>?

    static func translocatedOriginal(of url: URL) -> URL? {
        guard let handle = dlopen("/System/Library/Frameworks/Security.framework/Security", RTLD_LAZY) else {
            return nil
        }
        defer { dlclose(handle) }
        guard let isSymbol = dlsym(handle, "SecTranslocateIsTranslocatedURL"),
              let originalSymbol = dlsym(handle, "SecTranslocateCreateOriginalPathForURL")
        else {
            return nil
        }
        let isTranslocated = unsafeBitCast(isSymbol, to: IsTranslocatedFunction.self)
        var translocated = false
        guard isTranslocated(url as CFURL, &translocated, nil).boolValue, translocated else {
            return nil
        }
        let originalPath = unsafeBitCast(originalSymbol, to: OriginalPathFunction.self)
        guard let original = originalPath(url as CFURL, nil)?.takeRetainedValue() else {
            return nil
        }
        return (original as URL).standardizedFileURL
    }
}
