import FitVaultCore
import SwiftUI

struct SleepStagesView: View {
    let segments: [SleepSegment]

    static let rows: [SleepStage] = [.awake, .rem, .light, .deep]

    var total: Int {
        segments.reduce(0) { $0 + $1.seconds }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Canvas { context, size in
                draw(in: &context, size: size)
            }
            .frame(height: 30)
            HStack(spacing: 8) {
                Text(Self.clock(segments.first?.startLocal))
                Spacer(minLength: 4)
                ForEach(Self.rows.reversed(), id: \.self) { stage in
                    HStack(spacing: 3) {
                        Circle()
                            .fill(Self.color(stage))
                            .frame(width: 6, height: 6)
                        Text(Self.name(stage))
                    }
                }
                Spacer(minLength: 4)
                Text(Self.clock(segments.last?.endLocal))
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
        .help(summary)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Sleep stages from \(Self.clock(segments.first?.startLocal)) to \(Self.clock(segments.last?.endLocal)). \(summary)")
    }

    func draw(in context: inout GraphicsContext, size: CGSize) {
        guard total > 0 else {
            return
        }
        let rowHeight = size.height / CGFloat(Self.rows.count)
        let scale = size.width / CGFloat(total)
        var x: CGFloat = 0
        for segment in segments {
            let width = max(CGFloat(segment.seconds) * scale, 1)
            let row = Self.rows.firstIndex(of: segment.stage) ?? Self.rows.firstIndex(of: .light) ?? 0
            let rect = CGRect(x: x, y: CGFloat(row) * rowHeight + 1, width: width, height: rowHeight - 2)
            context.fill(Path(roundedRect: rect, cornerRadius: 1.5), with: .color(Self.color(segment.stage)))
            x += CGFloat(segment.seconds) * scale
        }
    }

    var summary: String {
        let summary = SleepTimeline.summary(segments)
        return Self.rows.reversed().compactMap { stage -> String? in
            guard let seconds = summary.seconds[stage] else {
                return nil
            }
            return "\(Self.name(stage)) \(Self.duration(seconds))"
        }.joined(separator: " · ")
    }

    static func name(_ stage: SleepStage) -> String {
        switch stage {
        case .deep: return "Deep"
        case .light: return "Light"
        case .rem: return "REM"
        case .awake: return "Awake"
        case .unknown: return "Unknown"
        }
    }

    static func color(_ stage: SleepStage) -> Color {
        switch stage {
        case .deep: return .indigo
        case .light: return .blue
        case .rem: return .purple
        case .awake: return .pink
        case .unknown: return .gray
        }
    }

    static func clock(_ local: String?) -> String {
        guard let local, local.count >= 16 else {
            return ""
        }
        return String(local.dropFirst(11).prefix(5))
    }

    static func duration(_ seconds: Int) -> String {
        let minutes = Int((Double(seconds) / 60).rounded())
        return minutes >= 60 ? "\(minutes / 60) h \(minutes % 60) min" : "\(minutes) min"
    }
}
