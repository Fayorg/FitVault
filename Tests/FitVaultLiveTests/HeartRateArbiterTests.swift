import Foundation
import Testing
@testable import FitVaultLive

@Suite("Heart rate from two sources")
struct HeartRateArbiterTests {
    enum Input {
        case paired(Int)
        case broadcast(Int?)
    }

    static func verdicts(_ inputs: [(second: Double, input: Input)]) -> [HeartRateArbiter.Verdict] {
        var arbiter = HeartRateArbiter()
        var verdicts: [HeartRateArbiter.Verdict] = []
        for (second, input) in inputs {
            let now = Date(timeIntervalSinceReferenceDate: 800_000_000 + second)
            switch input {
            case .paired(let value): arbiter.receivePaired(value, at: now)
            case .broadcast(let value): verdicts.append(arbiter.receiveBroadcast(value, at: now))
            }
        }
        return verdicts
    }

    @Test("Without a pairing, the broadcast counts")
    func broadcastOnly() {
        #expect(Self.verdicts([(0, .broadcast(64)), (1, .broadcast(nil))]) == [.use, .use])
    }

    @Test("The pairing takes over from the broadcast")
    func pairingWins() {
        #expect(Self.verdicts([(0, .broadcast(64)), (0, .paired(65)), (1, .broadcast(64)), (15, .broadcast(nil))]) == [.use, .ignore, .ignore])
    }

    @Test("A steady heart rate stays fresh and doesn't look like a silent pairing")
    func steady() {
        let steady = (1...120).map { (second: Double($0), input: Input.broadcast(58)) }
        let verdicts = Self.verdicts([(0, .paired(58))] + steady + [(121, .broadcast(59))])
        #expect(verdicts == Array(repeating: .confirmsPairing, count: 120) + [.ignore])
    }

    @Test("The broadcast comes back when the pairing goes silent, until it speaks again")
    func fallback() {
        let verdicts = Self.verdicts([
            (0, .paired(58)), (15, .broadcast(70)), (16, .broadcast(70)), (17, .broadcast(71)),
            (18, .paired(72)), (19, .broadcast(71)),
        ])
        #expect(verdicts == [.ignore, .use, .use, .ignore])
    }
}
