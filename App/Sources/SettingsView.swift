import SwiftUI

enum SettingsPane: String, CaseIterable, Identifiable {
    case general
    case account
    case data
    case watch
    case security
    case backups
    case aiApps = "ai-apps"

    static let garmin: [SettingsPane] = [.account, .data, .watch]
    static let fitVault: [SettingsPane] = [.security, .backups, .aiApps]

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return "General"
        case .account: return "Account"
        case .data: return "Data"
        case .watch: return "Watch"
        case .security: return "Security"
        case .backups: return "Backups"
        case .aiApps: return "AI apps"
        }
    }

    var symbol: String {
        switch self {
        case .general: return "gearshape.fill"
        case .account: return "person.fill"
        case .data: return "internaldrive.fill"
        case .watch: return "heart.fill"
        case .security: return "lock.fill"
        case .backups: return "clock.arrow.circlepath"
        case .aiApps: return "sparkles"
        }
    }

    var color: Color {
        switch self {
        case .general: return .gray
        case .account: return .indigo
        case .data: return .blue
        case .watch: return .pink
        case .security: return .teal
        case .backups: return .green
        case .aiApps: return .purple
        }
    }
}

struct SettingsView: View {
    static let paneKey = "settingsTab"

    @Environment(AppModel.self) private var model
    @AppStorage(SettingsView.paneKey) private var pane: SettingsPane = .general

    var selection: Binding<SettingsPane?> {
        Binding(get: { pane }, set: { pane = $0 ?? pane })
    }

    var body: some View {
        NavigationSplitView {
            List(selection: selection) {
                row(.general)
                Section("Garmin") {
                    ForEach(SettingsPane.garmin, content: row)
                }
                Section("FitVault") {
                    ForEach(SettingsPane.fitVault, content: row)
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(200)
            .toolbar(removing: .sidebarToggle)
        } detail: {
            detail
                .formStyle(.grouped)
                .padding(.top, 1)
                .navigationTitle(pane.title)
        }
        .toolbarBackground(.hidden, for: .windowToolbar)
        .frame(width: 740, height: 640)
        .background(SettingsWindowStyle())
        .bringToFront()
    }

    func row(_ pane: SettingsPane) -> some View {
        Label {
            Text(pane.title)
        } icon: {
            IconTile(symbol: pane.symbol, color: pane.color)
        }
        .tag(pane)
    }

    @ViewBuilder
    var detail: some View {
        switch pane {
        case .general: GeneralSettings()
        case _ where model.isLocked: LockedView()
        case .account: AccountSettings()
        case .data: DataSettings()
        case .watch: WatchSettings()
        case .security: SecuritySettings()
        case .backups: BackupSettings()
        case .aiApps: AIAppsSettings()
        }
    }
}
