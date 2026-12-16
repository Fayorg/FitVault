import FitVaultCore
import SwiftUI

struct SleepStagesView: View {
    let segments: [SleepSegment]

    static let rows: [SleepStage] = [.awake, .rem, .light, .deep]
    static let rowHeight: CGFloat = 30
    static let axisHeight: CGFloat = 16
    static let labelColumn: CGFloat = 44
    static let ring: CGFloat = 1.5
    static let filletRadius: CGFloat = 3
    static let minimumWidth: CGFloat = 2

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

    var body: some View {
        Canvas { context, size in
            draw(in: &context, size: size)
        }
        .frame(height: Self.rowHeight * CGFloat(Self.rows.count) + Self.axisHeight)
        .help(summary)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Sleep stages from \(Self.clock(segments.first?.startLocal)) to \(Self.clock(segments.last?.endLocal)). \(summary)")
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

        let axisY = chartHeight + 2
        let start = context.resolve(Text(Self.clock(segments.first?.startLocal)).font(.caption2).foregroundStyle(.secondary))
        let end = context.resolve(Text(Self.clock(segments.last?.endLocal)).font(.caption2).foregroundStyle(.secondary))
        context.draw(start, at: CGPoint(x: plot.minX, y: axisY), anchor: .topLeading)
        context.draw(end, at: CGPoint(x: plot.maxX, y: axisY), anchor: .topTrailing)
        let freeFrom = plot.minX + start.measure(in: size).width + 6
        let freeTo = plot.maxX - end.measure(in: size).width - 6

        for tick in Self.ticks(from: first, to: last, pointsPerHour: plot.width / CGFloat(span / 3600)) {
            let position = x(tick)
            let label = context.resolve(Text(Self.hourFormatter.string(from: tick)).font(.caption2).foregroundStyle(.secondary))
            let width = label.measure(in: size).width
            if position - width / 2 >= freeFrom, position + width / 2 <= freeTo {
                context.draw(label, at: CGPoint(x: position, y: axisY), anchor: .top)
            }
        }

        let height = Self.rowHeight * 0.56
        let rects = blocks.map { block -> CGRect in
            var minX = x(block.start)
            var maxX = x(block.end)
            if maxX - minX < Self.minimumWidth {
                let middle = (minX + maxX) / 2
                minX = middle - Self.minimumWidth / 2
                maxX = middle + Self.minimumWidth / 2
            }
            return CGRect(x: minX, y: midY(block.stage) - height / 2, width: maxX - minX, height: height)
        }
        let outers = rects.map { $0.insetBy(dx: -Self.ring, dy: -Self.ring) }

        var halo = context
        halo.opacity = 0.5
        halo.drawLayer { layer in
            var fillets: [(Path, Color)] = []
            for index in blocks.indices.dropFirst() {
                let previous = index - 1
                guard rects[previous].midY != rects[index].midY else {
                    continue
                }
                let down = rects[index].midY > rects[previous].midY
                let position = x(blocks[index].start)
                let fromEdge = down ? outers[previous].maxY : outers[previous].minY
                let toEdge = down ? outers[index].minY : outers[index].maxY
                let column = CGRect(
                    x: position - Self.ring,
                    y: min(rects[previous].midY, rects[index].midY),
                    width: Self.ring * 2,
                    height: abs(rects[index].midY - rects[previous].midY)
                )
                layer.fill(
                    Path(column),
                    with: .linearGradient(
                        Gradient(colors: [Self.fill(blocks[previous].stage), Self.fill(blocks[index].stage)]),
                        startPoint: CGPoint(x: position, y: fromEdge),
                        endPoint: CGPoint(x: position, y: toEdge)
                    )
                )
                let fromRoom = position - Self.ring - outers[previous].minX - Self.radius(rects[previous]) - Self.ring
                fillets.append((
                    Self.fillet(corner: CGPoint(x: position - Self.ring, y: fromEdge), towardX: -1, towardY: down ? 1 : -1, radius: min(Self.filletRadius, fromRoom)),
                    Self.fill(blocks[previous].stage)
                ))
                let toRoom = outers[index].maxX - Self.radius(rects[index]) - Self.ring - position - Self.ring
                fillets.append((
                    Self.fillet(corner: CGPoint(x: position + Self.ring, y: toEdge), towardX: 1, towardY: down ? -1 : 1, radius: min(Self.filletRadius, toRoom)),
                    Self.fill(blocks[index].stage)
                ))
            }
            for index in blocks.indices {
                layer.fill(
                    Path(roundedRect: outers[index], cornerRadius: Self.radius(rects[index]) + Self.ring),
                    with: .color(Self.fill(blocks[index].stage))
                )
            }
            for (path, color) in fillets {
                layer.fill(path, with: .color(color))
            }
        }

        for (block, rect) in zip(blocks, rects) {
            context.fill(Path(roundedRect: rect, cornerRadius: Self.radius(rect)), with: .color(Self.fill(block.stage)))
        }
    }

    static func radius(_ rect: CGRect) -> CGFloat {
        min(3, rect.width / 2, rect.height / 2)
    }

    static func fillet(corner: CGPoint, towardX: CGFloat, towardY: CGFloat, radius: CGFloat) -> Path {
        var path = Path()
        guard radius > 0 else {
            return path
        }
        let bend = radius * 0.448
        path.move(to: CGPoint(x: corner.x + towardX * radius, y: corner.y - towardY))
        path.addLine(to: CGPoint(x: corner.x, y: corner.y - towardY))
        path.addLine(to: CGPoint(x: corner.x, y: corner.y + towardY * radius))
        path.addCurve(
            to: CGPoint(x: corner.x + towardX * radius, y: corner.y),
            control1: CGPoint(x: corner.x, y: corner.y + towardY * bend),
            control2: CGPoint(x: corner.x + towardX * bend, y: corner.y)
        )
        path.closeSubpath()
        return path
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
        case .deep: return Color(red: 0.365, green: 0.361, blue: 0.871)
        case .light: return Color(red: 0.247, green: 0.557, blue: 0.969)
        case .rem: return Color(red: 0.427, green: 0.816, blue: 0.976)
        case .awake: return Color(red: 0.929, green: 0.447, blue: 0.341)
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
