import FitVaultCore
import SwiftUI

struct AIPrivacySection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Section {
            Toggle(isOn: Binding(
                get: { model.settings.shareLocationWithAI },
                set: { value in model.update { $0.shareLocationWithAI = value } }
            )) {
                Text("Share GPS locations with AI apps")
                Text("When off, AI apps never get the coordinates of your activities. Town names stay visible.")
            }
        } header: {
            Text("Privacy")
        }
    }
}
