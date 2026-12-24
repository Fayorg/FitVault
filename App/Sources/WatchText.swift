import FitVaultLive
import Foundation

@MainActor
enum WatchText {
    static func every(_ seconds: Int) -> String {
        guard seconds != 60 else {
            return "Every minute"
        }
        return "Every \(Duration.seconds(seconds).formatted(.units(allowed: [.minutes, .seconds], width: .wide)))"
    }

    static func shortEvery(_ seconds: Int) -> String {
        seconds.isMultiple(of: 60) ? "Every \(seconds / 60) min" : "Every \(seconds) s"
    }

    static func pace(_ watch: WatchConnection) -> String {
        if watch.isLive {
            return "Live"
        }
        switch watch.schedule {
        case .checkIn(let every):
            return shortEvery(every)
        case .stayConnected:
            return "Back in a moment"
        }
    }

    static func name(_ source: WatchSource) -> String {
        switch source {
        case .pairing: "Pairing"
        case .broadcast: "Heart rate broadcast"
        }
    }

    static func symbol(_ source: WatchSource) -> String {
        switch source {
        case .pairing: "link"
        case .broadcast: "dot.radiowaves.left.and.right"
        }
    }

    static func detail(_ source: WatchSource, watch: WatchConnection, isPaired: Bool) -> String? {
        switch source {
        case .pairing:
            watch.status == .connected ? "Live as long as the watch broadcasts, even next to your phone." : nil
        case .broadcast:
            isPaired ? "Heart rate only, until the pairing answers." : "Heart rate only."
        }
    }

    static func status(_ watch: WatchConnection) -> String {
        let heartRate = watch.heartRate.map { " · \($0) bpm" } ?? ""
        switch watch.status {
        case .connected, .holding:
            return "Live" + heartRate
        case .pausing:
            return "Letting your phone connect" + heartRate
        case .sampling:
            return pace(watch) + heartRate
        case .connecting:
            return "Connecting…"
        default:
            return watch.pairing == .paired ? "Out of reach, or connected to your phone" : "Waiting for the heart rate broadcast"
        }
    }
}
