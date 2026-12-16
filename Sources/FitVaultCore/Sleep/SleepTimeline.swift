import Foundation
import GRDB

public enum SleepStage: String, Sendable, CaseIterable {
    case deep
    case light
    case rem
    case awake
    case unknown
}

public struct SleepSegment: Sendable, Equatable {
    public let stage: SleepStage
    public let startLocal: String
    public let endLocal: String
    public let seconds: Int

    public init(stage: SleepStage, startLocal: String, endLocal: String, seconds: Int) {
        self.stage = stage
        self.startLocal = startLocal
        self.endLocal = endLocal
        self.seconds = seconds
    }
}

public struct SleepTimelineSummary: Sendable, Equatable {
    public var seconds: [SleepStage: Int] = [:]
    public var firstDeepAfterSeconds: Int?
    public var firstREMAfterSeconds: Int?
    public var awakePeriods = 0
    public var longestAwakeSeconds = 0
    public var deepPeriods = 0
    public var remPeriods = 0
    public var stageChanges = 0
    public var longestSleepSeconds = 0

    public init() {}
}

public enum SleepTimeline {
    public static func segments(_ db: Database, night: String) throws -> [SleepSegment] {
        guard try db.tableExists("sleep_stage") else {
            return []
        }
        return try Row.fetchAll(
            db,
            sql: "SELECT stage, start_local, end_local, duration_s FROM sleep_stage WHERE date = ? ORDER BY start_gmt",
            arguments: [night]
        ).map { row in
            SleepSegment(
                stage: SleepStage(rawValue: row["stage"] ?? "") ?? .unknown,
                startLocal: row["start_local"],
                endLocal: row["end_local"],
                seconds: row["duration_s"] ?? 0
            )
        }
    }

    public static func merged(_ segments: [SleepSegment]) -> [SleepSegment] {
        var result: [SleepSegment] = []
        for segment in segments {
            if let last = result.last, last.stage == segment.stage, last.endLocal == segment.startLocal {
                result[result.count - 1] = SleepSegment(stage: last.stage, startLocal: last.startLocal, endLocal: segment.endLocal, seconds: last.seconds + segment.seconds)
            } else {
                result.append(segment)
            }
        }
        return result
    }

    public static func summary(_ segments: [SleepSegment]) -> SleepTimelineSummary {
        let segments = merged(segments)
        var summary = SleepTimelineSummary()
        var elapsed = 0
        var asleepRun = 0
        for segment in segments {
            summary.seconds[segment.stage, default: 0] += segment.seconds
            switch segment.stage {
            case .deep:
                summary.deepPeriods += 1
                summary.firstDeepAfterSeconds = summary.firstDeepAfterSeconds ?? elapsed
            case .rem:
                summary.remPeriods += 1
                summary.firstREMAfterSeconds = summary.firstREMAfterSeconds ?? elapsed
            case .awake:
                summary.awakePeriods += 1
                summary.longestAwakeSeconds = max(summary.longestAwakeSeconds, segment.seconds)
            case .light, .unknown:
                break
            }
            if segment.stage == .awake {
                asleepRun = 0
            } else {
                asleepRun += segment.seconds
                summary.longestSleepSeconds = max(summary.longestSleepSeconds, asleepRun)
            }
            elapsed += segment.seconds
        }
        summary.stageChanges = max(segments.count - 1, 0)
        return summary
    }
}
