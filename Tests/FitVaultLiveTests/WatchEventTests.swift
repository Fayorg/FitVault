import Foundation
import Testing
@testable import FitVaultLive

@Suite("Watch events")
struct WatchEventTests {
    @Test("Events survive a round trip through a single JSON line", arguments: [
        WatchEvent.status(.waiting),
        .status(.connected),
        .sensor(id: UUID(uuidString: "4D6EC6FB-07CC-9E61-BD59-195E282CA847")!, name: "Test Watch"),
        .heartRate(64),
        .heartRate(nil),
    ])
    func roundTrip(event: WatchEvent) throws {
        let line = try event.line()
        #expect(!line.contains("\n"))
        #expect(try WatchEvent(line: line) == event)
    }

    @Test("Malformed lines are rejected")
    func malformed() {
        #expect(throws: (any Error).self) {
            try WatchEvent(line: "not json")
        }
    }
}
