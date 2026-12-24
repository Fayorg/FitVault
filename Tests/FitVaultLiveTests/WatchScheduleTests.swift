import Foundation
import Testing
@testable import FitVaultLive

@Suite("Watch schedule")
struct WatchScheduleTests {
    static let identifier = UUID(uuidString: "7A1C2E44-5B0D-4F3A-9E61-0C8D2B7F1A93")!

    @Test("Options survive the trip through the helper's arguments", arguments: [
        WatchOptions(),
        WatchOptions(name: "Test Watch"),
        WatchOptions(identifier: identifier, name: "Test Watch", pairing: true),
        WatchOptions(identifier: identifier, name: "Test Watch", pairing: true, schedule: .checkIn(every: 300)),
        WatchOptions(identifier: identifier, pairing: true, schedule: .stayConnected(pauseEvery: 300)),
        WatchOptions(identifier: identifier, pairing: true, schedule: .stayConnected(pauseEvery: nil)),
    ])
    func roundTrip(options: WatchOptions) {
        #expect(WatchOptions(arguments: options.arguments) == options)
    }

    @Test("Without a schedule, the helper checks in every 30 seconds")
    func standard() {
        #expect(WatchOptions(arguments: ["--pair"])?.schedule == .checkIn(every: 30))
    }

    @Test("Arguments that make no sense are rejected", arguments: [
        ["--unknown"],
        ["--id", "not-an-id"],
        ["--name"],
        ["--check-every"],
        ["--check-every", "soon"],
        ["--check-every", "1"],
        ["--stay-connected", "--pause-every", "5"],
        ["--stay-connected", "--check-every", "30"],
        ["--pause-every", "300"],
    ])
    func rejected(arguments: [String]) {
        #expect(WatchOptions(arguments: arguments) == nil)
    }

    @Test("Checking in keeps its pace however long a connection takes", arguments: WatchSchedule.Ending.allCases)
    func checkInPace(ending: WatchSchedule.Ending) {
        let schedule = WatchSchedule.checkIn(every: 15)
        #expect(schedule.secondsUntilNext(after: ending, elapsed: 4) == 11)
        #expect(schedule.secondsUntilNext(after: ending, elapsed: 40) == 1)
    }

    @Test("Staying connected always leaves the phone a gap", arguments: WatchSchedule.Ending.allCases, [nil, 60, 1800])
    func phoneGap(ending: WatchSchedule.Ending, pause: Int?) {
        let schedule = WatchSchedule.stayConnected(pauseEvery: pause)
        #expect(schedule.secondsUntilNext(after: ending, elapsed: 0) >= 30)
        #expect(schedule.secondsUntilNext(after: ending, elapsed: 3600) >= 30)
    }

    @Test("Only staying connected with an interval pauses")
    func pauses() {
        #expect(WatchSchedule.stayConnected(pauseEvery: 300).pauseInterval == 300)
        #expect(WatchSchedule.stayConnected(pauseEvery: nil).pauseInterval == nil)
        #expect(WatchSchedule.checkIn(every: 300).pauseInterval == nil)
    }

    @Test("Readings outlast the gap until the next ones", arguments: [15, 30, 60, 900])
    func readingsLast(every: Int) {
        #expect(WatchSchedule.checkIn(every: every).readingsLast > Double(every + 10))
        #expect(WatchSchedule.checkIn(every: 30).readingsLast == 90)
        #expect(WatchSchedule.stayConnected(pauseEvery: every).readingsLast > Double(WatchSchedule.pauseLength + 10))
    }
}
