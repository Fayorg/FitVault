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

struct AppIcon: View {
    static let standardSize: CGFloat = 32

    let application: URL?
    var size = Self.standardSize

    var body: some View {
        Group {
            if let application, FileManager.default.fileExists(atPath: application.path) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: application.path))
                    .resizable()
                    .interpolation(.high)
            } else {
                RoundedRectangle(cornerRadius: size * 0.19, style: .continuous)
                    .fill(Color.secondary.opacity(0.14))
                    .overlay {
                        Image(systemName: "apple.terminal")
                            .font(.system(size: size * 0.375, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    .padding(size * 0.09)
            }
        }
        .frame(width: size, height: size)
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

struct SheetTitle: View {
    let title: String
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.title3.weight(.semibold))
            Text(text)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct ExpandingRow<Content: View>: View {
    let title: String
    var value: String?
    @ViewBuilder var content: Content
    @State private var isExpanded = false

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            Group {
                content
            }
            .padding(.leading, 14)
        } label: {
            LabeledContent(title, value: value ?? "")
                .padding(.bottom, isExpanded ? 6 : 0)
                .contentShape(Rectangle())
                .onTapGesture {
                    withAnimation {
                        isExpanded.toggle()
                    }
                }
        }
    }
}

struct ExplanationRow: View {
    let symbol: String
    let title: String
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: symbol)
                .foregroundStyle(.secondary)
                .frame(width: 18)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(text)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

struct ChoiceRow: View {
    let title: String
    let text: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: isSelected ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                    Text(text)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

struct SettingsNote: View {
    static let documentation = "https://github.com/Fayorg/FitVault/blob/master/docs/"

    let text: String
    var style: AnyShapeStyle = AnyShapeStyle(.secondary)
    var page: String?

    init(_ text: String, style: some ShapeStyle = .secondary, page: String? = nil) {
        self.text = text
        self.style = AnyShapeStyle(style)
        self.page = page
    }

    var content: AttributedString {
        var content = AttributedString(text)
        if let page {
            var link = AttributedString("Learn more")
            link.link = URL(string: "\(Self.documentation)\(page).md")
            content += " " + link
        }
        return content
    }

    var body: some View {
        Text(content)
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
