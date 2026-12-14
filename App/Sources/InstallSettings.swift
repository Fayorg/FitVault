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
