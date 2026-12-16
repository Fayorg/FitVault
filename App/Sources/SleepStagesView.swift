import FitVaultCore
import SwiftUI

struct SleepStagesView: View {
    let segments: [SleepSegment]

    static let rows: [SleepStage] = [.awake, .rem, .light, .deep]
    static let rowHeight: CGFloat = 30
    static let axisHeight: CGFloat = 16
    static let labelColumn: CGFloat = 44

    struct Block {
        let stage: SleepStage
        let start: Date
        let end: Date
    }

    var blocks: [Block] {
        SleepTimeline.merged(segments).compactMap { segment in
            guard let start = Self.parser.date(from: String(segment.startLocal.prefix(19))),
                  let end = Self.parser.date(from: String(segment.endLocal.prefix(19))),
                  end > start else {
                return nil
            }
            return Block(stage: segment.stage, start: start, end: end)
        }
    }

    var inBedSeconds: Int {
        guard let first = blocks.first?.start, let last = blocks.last?.end else {
            return 0
        }
        return Int(last.timeIntervalSince(first))
    }

    var asleepSeconds: Int {
        segments.filter { $0.stage != .awake }.reduce(0) { $0 + $1.seconds }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .lastTextBaseline, spacing: 18) {
                stat("In bed", seconds: inBedSeconds)
                stat("Asleep", seconds: asleepSeconds)
                Spacer(minLength: 0)
                Text("\(Self.clock(segments.first?.startLocal))–\(Self.clock(segments.last?.endLocal))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            Canvas { context, size in
                draw(in: &context, size: size)
            }
            .frame(height: Self.rowHeight * CGFloat(Self.rows.count) + Self.axisHeight)
        }
        .help(summary)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Sleep stages from \(Self.clock(segments.first?.startLocal)) to \(Self.clock(segments.last?.endLocal)). \(summary)")
    }

    func stat(_ title: String, seconds: Int) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title.uppercased())
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(Self.duration(seconds))
                .font(.callout.weight(.semibold))
                .monospacedDigit()
        }
    }

    func draw(in context: inout GraphicsContext, size: CGSize) {
        let blocks = blocks
        guard let first = blocks.first?.start, let last = blocks.last?.end, last > first else {
            return
        }
        let chartHeight = Self.rowHeight * CGFloat(Self.rows.count)
        let plot = CGRect(x: Self.labelColumn, y: 0, width: max(size.width - Self.labelColumn - 4, 1), height: chartHeight)
        let span = last.timeIntervalSince(first)
        let x = { (date: Date) -> CGFloat in plot.minX + CGFloat(date.timeIntervalSince(first) / span) * plot.width }
        let grid = Color.primary.opacity(0.16)

        for index in 0...Self.rows.count {
            var line = Path()
            let y = CGFloat(index) * Self.rowHeight
            line.move(to: CGPoint(x: 0, y: y))
            line.addLine(to: CGPoint(x: size.width, y: y))
            context.stroke(line, with: .color(grid), lineWidth: 0.5)
        }
        for (index, stage) in Self.rows.enumerated() {
            let label = Text(Self.name(stage)).font(.caption2).foregroundStyle(.secondary)
            context.draw(label, at: CGPoint(x: 2, y: CGFloat(index) * Self.rowHeight + Self.rowHeight / 2), anchor: .leading)
        }

        for tick in Self.ticks(from: first, to: last, pointsPerHour: plot.width / CGFloat(span / 3600)) {
            let position = x(tick)
            var line = Path()
            line.move(to: CGPoint(x: position, y: 0))
            line.addLine(to: CGPoint(x: position, y: chartHeight))
            context.stroke(line, with: .color(grid), style: StrokeStyle(lineWidth: 0.5, dash: [2, 2]))
            let label = context.resolve(Text(Self.hourFormatter.string(from: tick)).font(.caption2).foregroundStyle(.secondary))
            if position + 3 + label.measure(in: size).width <= size.width {
                context.draw(label, at: CGPoint(x: position + 3, y: chartHeight + 2), anchor: .topLeading)
            }
        }

        for (previous, next) in zip(blocks, blocks.dropFirst()) {
            let position = x(next.start)
            let from = midY(previous.stage)
            let to = midY(next.stage)
            guard from != to else {
                continue
            }
            let column = CGRect(x: position - 1.5, y: min(from, to), width: 3, height: abs(to - from))
            context.fill(
                Path(roundedRect: column, cornerRadius: 1.5),
                with: .linearGradient(
                    Gradient(colors: [Self.fill(previous.stage).opacity(0.6), Self.fill(next.stage).opacity(0.6)]),
                    startPoint: CGPoint(x: position, y: from),
                    endPoint: CGPoint(x: position, y: to)
                )
            )
        }

        let height = Self.rowHeight * 0.56
        for block in blocks {
            var minX = x(block.start)
            var maxX = x(block.end)
            if maxX - minX < 3.5 {
                let middle = (minX + maxX) / 2
                minX = middle - 1.75
                maxX = middle + 1.75
            }
            let rect = CGRect(x: minX, y: midY(block.stage) - height / 2, width: maxX - minX, height: height)
            let shape = Path(roundedRect: rect, cornerRadius: min(4, rect.width / 2))
            context.fill(shape, with: .color(Self.fill(block.stage)))
            context.stroke(shape, with: .color(Self.edge(block.stage)), lineWidth: 1.2)
        }
    }

    func midY(_ stage: SleepStage) -> CGFloat {
        let row = Self.rows.firstIndex(of: stage) ?? Self.rows.firstIndex(of: .light) ?? 0
        return CGFloat(row) * Self.rowHeight + Self.rowHeight / 2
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

    static func ticks(from first: Date, to last: Date, pointsPerHour: CGFloat) -> [Date] {
        let step = pointsPerHour >= 42 ? 1 : (pointsPerHour >= 21 ? 2 : 3)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        guard var hour = calendar.dateInterval(of: .hour, for: first)?.end else {
            return []
        }
        var ticks: [Date] = []
        while hour < last {
            if calendar.component(.hour, from: hour) % step == 0 {
                ticks.append(hour)
            }
            hour = hour.addingTimeInterval(3600)
        }
        return ticks
    }

    static let parser: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return formatter
    }()

    static let hourFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.timeZone = TimeZone(identifier: "UTC")
        let template = DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: .current) ?? "HH"
        formatter.dateFormat = template.contains("a") ? template : "HH:mm"
        return formatter
    }()

    static func name(_ stage: SleepStage) -> String {
        switch stage {
        case .deep: return "Deep"
        case .light: return "Light"
        case .rem: return "REM"
        case .awake: return "Awake"
        case .unknown: return "Unknown"
        }
    }

    static func fill(_ stage: SleepStage) -> Color {
        switch stage {
        case .deep: return Color(red: 0.37, green: 0.36, blue: 0.88)
        case .light: return Color(red: 0.23, green: 0.55, blue: 0.98)
        case .rem: return Color(red: 0.42, green: 0.82, blue: 0.99)
        case .awake: return Color(red: 0.98, green: 0.45, blue: 0.36)
        case .unknown: return .gray
        }
    }

    static func edge(_ stage: SleepStage) -> Color {
        switch stage {
        case .deep: return Color(red: 0.22, green: 0.21, blue: 0.58)
        case .light: return Color(red: 0.11, green: 0.33, blue: 0.68)
        case .rem: return Color(red: 0.19, green: 0.53, blue: 0.74)
        case .awake: return Color(red: 0.72, green: 0.26, blue: 0.19)
        case .unknown: return Color(white: 0.35)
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
