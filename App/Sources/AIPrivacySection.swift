import FitVaultCore
import SwiftUI

struct AIPrivacySection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Section("Privacy") {
            Toggle("Share GPS locations with AI apps", isOn: Binding(
                get: { model.settings.shareLocationWithAI },
                set: { value in model.update { $0.shareLocationWithAI = value } }
            ))
            Text("When off, FitVault never gives AI apps the coordinates of your activities, including the start and end points in Garmin's raw data. Town names stay visible. Exports and backups are not affected.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
