import SwiftUI

struct AppLocationSection: View {
    var body: some View {
        if AppLocation.canMove {
            Section("Location") {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("FitVault isn't in the Applications folder")
                            .fontWeight(.semibold)
                        Text("It's running from \(AppLocation.locationDescription). Claude, the fitvault command and updates need it to stay in one place.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
                HStack {
                    Spacer()
                    Button("Move to Applications") {
                        AppLocation.moveAndRelaunch()
                    }
                }
            }
        }
    }
}

struct UninstallSection: View {
    @Environment(AppModel.self) private var model
    @State private var working = false

    var body: some View {
        Section {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Uninstall FitVault")
                    Text("Removes the app, its login item, its AI app connections and the fitvault command. Your data stays unless you choose to remove it too.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button("Uninstall…") {
                    working = true
                    Task {
                        await Uninstaller.confirmAndRun(model: model)
                        working = false
                    }
                }
                .disabled(model.syncing || working)
            }
            if model.syncing {
                Text("Available when the current sync finishes.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
