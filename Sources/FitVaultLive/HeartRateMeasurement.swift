import Foundation

public struct HeartRateMeasurement: Equatable, Sendable {
    public var beatsPerMinute: Int
    public var sensorContact: Bool?
    public var energyExpended: Int?
    public var rrIntervals: [Double]

    public init(beatsPerMinute: Int, sensorContact: Bool? = nil, energyExpended: Int? = nil, rrIntervals: [Double] = []) {
        self.beatsPerMinute = beatsPerMinute
        self.sensorContact = sensorContact
        self.energyExpended = energyExpended
        self.rrIntervals = rrIntervals
    }

    public init?(_ data: Data) {
        let bytes = [UInt8](data)
        guard let flags = bytes.first else {
            return nil
        }
        var index = 1

        func uint16() -> Int? {
            guard index + 1 < bytes.count else {
                return nil
            }
            defer { index += 2 }
            return Int(bytes[index]) | Int(bytes[index + 1]) << 8
        }

        if flags & 0x01 == 0 {
            guard index < bytes.count else {
                return nil
            }
            beatsPerMinute = Int(bytes[index])
            index += 1
        } else {
            guard let value = uint16() else {
                return nil
            }
            beatsPerMinute = value
        }

        sensorContact = flags & 0x04 == 0 ? nil : flags & 0x02 != 0

        if flags & 0x08 != 0 {
            guard let value = uint16() else {
                return nil
            }
            energyExpended = value
        } else {
            energyExpended = nil
        }

        var intervals: [Double] = []
        if flags & 0x10 != 0 {
            while let value = uint16() {
                intervals.append(Double(value) / 1024)
            }
        }
        rrIntervals = intervals
    }

    public var isUsable: Bool {
        beatsPerMinute > 0 && sensorContact != false
    }
}
