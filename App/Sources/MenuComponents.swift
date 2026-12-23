import AppKit
import SwiftUI

struct MenuCard<Content: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    var tint: Color?
    @ViewBuilder var content: Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        content
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background {
                shape.fill(Color.white.opacity(colorScheme == .dark ? 0.08 : 0.62))
                if let tint {
                    shape.fill(tint.opacity(0.14))
                }
            }
            .overlay {
                shape.strokeBorder(Color.primary.opacity(contrast == .increased ? 0.4 : 0.07), lineWidth: contrast == .increased ? 1 : 0.5)
            }
    }
}

struct MetricLabel: View {
    let title: String
    let symbol: String
    let tint: Color
    var trailing: String?

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: symbol)
                .imageScale(.small)
                .accessibilityHidden(true)
            Text(title)
            if let trailing {
                Spacer(minLength: 4)
                Text(trailing)
                    .font(.system(size: 11))
                    .foregroundStyle(Color.secondary)
            }
        }
        .font(.system(size: 12, weight: .semibold))
        .foregroundStyle(tint)
        .lineLimit(1)
    }
}

struct MetricValue: View {
    let parts: [(value: String, unit: String?)]
    var size: CGFloat = 20

    init(_ value: String, unit: String? = nil, size: CGFloat = 20) {
        parts = [(value, unit)]
        self.size = size
    }

    init(duration minutes: Int, size: CGFloat = 20) {
        parts = minutes >= 60 ? [("\(minutes / 60)", "h"), ("\(minutes % 60)", "min")] : [("\(minutes)", "min")]
        self.size = size
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            ForEach(parts.indices, id: \.self) { index in
                HStack(alignment: .firstTextBaseline, spacing: 2) {
                    Text(parts[index].value)
                        .font(.system(size: size, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                    if let unit = parts[index].unit {
                        Text(unit)
                            .font(.system(size: max(size * 0.5, 11), weight: .medium, design: .rounded))
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.7)
    }
}

struct ScoreRing: View {
    let score: Int
    let tint: Color

    var body: some View {
        ZStack {
            Circle()
                .stroke(Color.primary.opacity(0.1), lineWidth: 4.5)
            Circle()
                .trim(from: 0, to: min(max(Double(score) / 100, 0), 1))
                .stroke(tint, style: StrokeStyle(lineWidth: 4.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Text("\(score)")
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .monospacedDigit()
        }
        .frame(width: 36, height: 36)
        .padding(2)
        .help("Sleep score")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Sleep score \(score)")
    }
}

struct MenuNotice<Action: View>: View {
    let title: String?
    let text: String
    let symbol: String
    var tint: Color?
    @ViewBuilder var action: Action

    var body: some View {
        MenuCard(tint: tint) {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(tint ?? Color.secondary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    if let title {
                        Text(title)
                            .fontWeight(.semibold)
                    }
                    Text(text)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.system(size: 12))
                .frame(maxWidth: .infinity, alignment: .leading)
                action
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .controlSize(.small)
            }
        }
    }
}

struct CircleButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        HoverSurface(pressed: configuration.isPressed, resting: 0.07, shape: Circle()) {
            configuration.label
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 28, height: 28)
        }
    }
}

struct QuickActionStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        HoverSurface(pressed: configuration.isPressed, resting: 0, shape: RoundedRectangle(cornerRadius: 10, style: .continuous)) {
            configuration.label
                .frame(maxWidth: .infinity)
                .frame(height: 48)
        }
    }
}

struct HoverSurface<Surface: Shape, Content: View>: View {
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    let pressed: Bool
    let resting: Double
    let shape: Surface
    @ViewBuilder var content: Content

    var fill: Double {
        guard isEnabled else {
            return resting
        }
        return pressed ? 0.18 : (hovering ? 0.11 : resting)
    }

    var body: some View {
        content
            .background(shape.fill(Color.primary.opacity(fill)))
            .contentShape(shape)
            .opacity(isEnabled ? 1 : 0.4)
            .onHover { hovering = $0 }
    }
}

struct QuickAction: View {
    let title: String
    let symbol: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 5) {
                Image(systemName: symbol)
                    .font(.system(size: 15))
                    .frame(height: 18)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.system(size: 11))
                    .lineLimit(1)
            }
        }
        .buttonStyle(QuickActionStyle())
    }
}

struct PopupWindowFitter: NSViewRepresentable {
    let height: CGFloat

    func makeNSView(context: Context) -> NSView {
        NSView()
    }

    func updateNSView(_ view: NSView, context: Context) {
        guard height > 0 else {
            return
        }
        let height = height
        DispatchQueue.main.async { [weak view] in
            guard let window = view?.window, window.frame.height - height > 0.5 else {
                return
            }
            var frame = window.frame
            frame.origin.y = frame.maxY - height
            frame.size.height = height
            window.setFrame(frame, display: true)
        }
    }
}
