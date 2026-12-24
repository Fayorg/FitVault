import Foundation
import Testing
@testable import FitVaultLive

@Suite("Watch events")
struct WatchEventTests {
    @Test("Events survive a round trip through a single JSON line", arguments: [
        WatchEvent.status(.waiting),
        .status(.connected),
        .status(.sampling),
        .status(.holding),
        .status(.pausing),
        .sensor(id: UUID(uuidString: "7A1C2E44-5B0D-4F3A-9E61-0C8D2B7F1A93")!, name: "Test Watch"),
        .heartRate(64),
        .heartRate(nil),
        .reading(WatchReading(.bodyBattery, 75)),
        .pairing(.refused),
        .source(.broadcast),
        .source(.pairing),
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
