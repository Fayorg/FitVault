import AppKit
import SwiftUI

struct IconTile: View {
    let symbol: String
    let color: Color
    var size: CGFloat = 20

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
            .fill(color.gradient)
            .frame(width: size, height: size)
            .overlay {
                Image(systemName: symbol)
                    .font(.system(size: size * 0.54, weight: .medium))
                    .foregroundStyle(.white)
            }
            .accessibilityHidden(true)
    }
}

struct PaneHeader<Control: View>: View {
    let pane: SettingsPane
    let title: String
    let text: String
    @ViewBuilder var control: Control

    var body: some View {
        Section {
            HStack(spacing: 12) {
                IconTile(symbol: pane.symbol, color: pane.color, size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.headline)
                    Text(text)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                control
            }
            .padding(.vertical, 4)
        }
    }
}

struct SettingsRow<Leading: View, Control: View>: View {
    let title: String
    var detail: String?
    var detailStyle: AnyShapeStyle = AnyShapeStyle(.secondary)
    @ViewBuilder var leading: Leading
    @ViewBuilder var control: Control

    var body: some View {
        HStack(spacing: 10) {
            leading
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(detailStyle)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            control
        }
    }
}

extension SettingsRow where Leading == EmptyView {
    init(title: String, detail: String? = nil, detailStyle: AnyShapeStyle = AnyShapeStyle(.secondary), @ViewBuilder control: () -> Control) {
        self.init(title: title, detail: detail, detailStyle: detailStyle, leading: { EmptyView() }, control: control)
    }
}

struct SettingsNote: View {
    let text: String
    var style: AnyShapeStyle = AnyShapeStyle(.secondary)

    init(_ text: String, style: some ShapeStyle = .secondary) {
        self.text = text
        self.style = AnyShapeStyle(style)
    }

    var body: some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(style)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct SettingsWindowStyle: NSViewRepresentable {
    final class Probe: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            DispatchQueue.main.async { [weak self] in
                guard let window = self?.window else {
                    return
                }
                window.styleMask.insert(.fullSizeContentView)
                window.toolbarStyle = .unified
                if window.toolbar == nil {
                    window.toolbar = NSToolbar()
                }
            }
        }
    }

    func makeNSView(context: Context) -> Probe {
        Probe()
    }

    func updateNSView(_ view: Probe, context: Context) {}
}
