import AppKit
import FitVaultCore
import ServiceManagement

@MainActor
enum Uninstaller {
    static let linkedTools = ["fitvault", "fitvault-mcp"]

    static func run(model: AppModel, removingData: Bool) async {
        var steps: [String] = []
        steps += removeLoginItem()
        steps += await disconnectAIApps(model: model)
        steps += removeLinkedTools()
        if removingData {
            steps += removeData(model: model)
        }
        steps += trashApp()
        if !steps.isEmpty {
            let done = NSAlert()
            done.messageText = "FitVault is uninstalled"
            done.informativeText = "A few things are left for you:\n\n" + steps.map { "• \($0)" }.joined(separator: "\n")
            done.addButton(withTitle: "Quit")
            NSApp.activate(ignoringOtherApps: true)
            done.runModal()
        }
        NSApp.terminate(nil)
    }

    static func removeLoginItem() -> [String] {
        guard SMAppService.mainApp.status == .enabled else {
            return []
        }
        do {
            try SMAppService.mainApp.unregister()
            return []
        } catch {
            return ["Remove FitVault from System Settings > General > Login Items."]
        }
    }

    static func disconnectAIApps(model: AppModel) async -> [String] {
        guard let server = model.mcpExecutablePath else {
            return []
        }
        let connector = Connector(server: server, environment: AIAppsSettings.environment)
        var steps: [String] = []
        for app in AIApp.all where app != .other {
            switch await connector.state(of: app) {
            case .connected:
                break
            case .otherCommand(let command) where AppLocation.contains(command):
                break
            default:
                continue
            }
            do {
                _ = try await connector.disconnect(app)
            } catch {
                steps.append("\(app.name): \(error.localizedDescription)")
            }
        }
        return steps
    }

    static func removeLinkedTools() -> [String] {
        let manager = FileManager.default
        let folder = CommandLineTool.linkURL.deletingLastPathComponent()
        var steps: [String] = []
        for name in linkedTools {
            let link = folder.appendingPathComponent(name)
            guard let target = try? manager.destinationOfSymbolicLink(atPath: link.path), AppLocation.contains(target) else {
                continue
            }
            do {
                try manager.removeItem(at: link)
            } catch {
                steps.append("Delete \(AppLocation.display(link)).")
            }
        }
        return steps
    }

    static func separateBackups(model: AppModel) -> URL? {
        let paths = model.vault.paths
        let backups = BackupManager.folder(for: model.settings, paths: paths).standardizedFileURL
        guard !backups.path.hasPrefix(paths.root.standardizedFileURL.path + "/"), FileManager.default.fileExists(atPath: backups.path) else {
            return nil
        }
        return backups
    }

    static func removeData(model: AppModel) -> [String] {
        let manager = FileManager.default
        let paths = model.vault.paths
        var steps: [String] = []
        let backups = separateBackups(model: model)
        if manager.fileExists(atPath: paths.root.path) {
            do {
                try manager.trashItem(at: paths.root, resultingItemURL: nil)
            } catch {
                steps.append("Delete \(AppLocation.display(paths.root)).")
            }
        }
        for account in [Keychain.apiKeyAccount, KeychainConnectWebSessionStore.account] {
            do {
                try Keychain.delete(account: account)
            } catch {
                steps.append("Delete the \"\(Keychain.service)\" item \(account) in Keychain Access.")
            }
        }
        if let backups {
            steps.append("Your backups in \(AppLocation.display(backups)) were kept. Delete them if you don't need them.")
        }
        if let identifier = Bundle.main.bundleIdentifier {
            UserDefaults.standard.removePersistentDomain(forName: identifier)
        }
        return steps
    }

    static func trashApp() -> [String] {
        let app = AppLocation.originalURL
        if AppLocation.isReadOnly(app) {
            return ["Eject the FitVault disk image and delete it."]
        }
        do {
            try FileManager.default.trashItem(at: app, resultingItemURL: nil)
            return []
        } catch {
            return ["Move \(AppLocation.display(app)) to the Trash."]
        }
    }
}
