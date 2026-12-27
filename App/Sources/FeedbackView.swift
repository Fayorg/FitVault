import AppKit
import SwiftUI
import Swingback

struct FeedbackView: View {
    static let patience: Duration = .seconds(15)

    @Environment(Feedback.self) private var feedback
    @Environment(\.openURL) private var openURL
    @State private var attempt = 0
    @State private var isSlow = false
    @State private var copied = false

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                SwingbackWidget()
                    .id(attempt)
                if isSlow, !feedback.isReady {
                    unreachable
                }
            }
            Divider()
            footer
        }
        .frame(minWidth: 420, idealWidth: 480, minHeight: 540, idealHeight: 720)
        .task(id: attempt) {
            feedback.startLoading()
            isSlow = false
            try? await Task.sleep(for: Self.patience)
            isSlow = !Task.isCancelled
        }
        .bringToFront()
    }

    var unreachable: some View {
        ContentUnavailableView {
            Label("Can't open the feedback board", systemImage: "wifi.exclamationmark")
        } description: {
            Text("Check your internet connection and try again.")
        } actions: {
            Button("Try again") {
                attempt += 1
            }
            .buttonStyle(.borderedProminent)
            if let portal = feedback.portal {
                Button("Open in browser") {
                    openURL(portal)
                }
            }
        }
        .background(.background)
    }

    var footer: some View {
        HStack(spacing: 12) {
            Text("Posts are public. Leave out your Garmin key and health data.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button(copied ? "Copied" : "Copy version") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(Feedback.versionInfo, forType: .string)
                copied = true
            }
            .controlSize(.small)
            .help("Copies \"\(Feedback.versionInfo)\" to paste into a bug report")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}
