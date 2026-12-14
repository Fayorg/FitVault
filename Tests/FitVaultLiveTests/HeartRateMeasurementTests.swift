import Foundation
import Testing
@testable import FitVaultLive

@Suite("Heart rate measurement")
struct HeartRateMeasurementTests {
    @Test("8-bit value with sensor contact and no RR intervals")
    func eightBit() throws {
        let measurement = try #require(HeartRateMeasurement(Data([0x06, 72])))
        #expect(measurement == HeartRateMeasurement(beatsPerMinute: 72, sensorContact: true))
        #expect(measurement.isUsable)
    }

    @Test("16-bit value")
    func sixteenBit() throws {
        let measurement = try #require(HeartRateMeasurement(Data([0x01, 0x2C, 0x01])))
        #expect(measurement.beatsPerMinute == 300)
        #expect(measurement.sensorContact == nil)
    }

    @Test("Contact supported but not detected")
    func noContact() throws {
        let measurement = try #require(HeartRateMeasurement(Data([0x04, 65])))
        #expect(measurement.sensorContact == false)
        #expect(!measurement.isUsable)
    }

    @Test("Zero beats per minute is not usable")
    func zero() throws {
        let measurement = try #require(HeartRateMeasurement(Data([0x00, 0])))
        #expect(!measurement.isUsable)
    }

    @Test("Energy expended and RR intervals")
    func energyAndIntervals() throws {
        let measurement = try #require(HeartRateMeasurement(Data([0x18, 60, 0x10, 0x00, 0x00, 0x04, 0x00, 0x02])))
        #expect(measurement.beatsPerMinute == 60)
        #expect(measurement.energyExpended == 16)
        #expect(measurement.rrIntervals == [1.0, 0.5])
    }

    @Test("RR intervals without energy, ignoring a trailing odd byte")
    func intervalsOnly() throws {
        let measurement = try #require(HeartRateMeasurement(Data([0x10, 80, 0x00, 0x03, 0x7F])))
        #expect(measurement.energyExpended == nil)
        #expect(measurement.rrIntervals == [0.75])
    }

    @Test("Truncated values are rejected")
    func truncated() {
        #expect(HeartRateMeasurement(Data()) == nil)
        #expect(HeartRateMeasurement(Data([0x00])) == nil)
        #expect(HeartRateMeasurement(Data([0x01, 0x48])) == nil)
        #expect(HeartRateMeasurement(Data([0x08, 70, 0x01])) == nil)
    }
}
