import Foundation

public enum MultiLink {
    public static let serviceUUID = "6A4E2800-667B-11E3-949A-0800200C9A66"
    public static let notifyUUID = "6A4E2810-667B-11E3-949A-0800200C9A66"
    public static let writeUUID = "6A4E2820-667B-11E3-949A-0800200C9A66"
    public static let client: UInt64 = 2

    public enum Service: UInt16, CaseIterable, Sendable {
        case heartRate = 6
        case steps = 7
        case calories = 8
        case floors = 9
        case stress = 13
        case bodyBattery = 20
        case respiration = 21
    }

    public enum Message: Equatable, Sendable {
        case registered(Service, handle: UInt8)
        case refused(service: UInt16, status: UInt8)
        case closed(handle: UInt8)
        case data(handle: UInt8, payload: [UInt8])
        case ignored

        public init(_ data: Data, client: UInt64 = MultiLink.client) {
            let bytes = [UInt8](data)
            guard let first = bytes.first else {
                self = .ignored
                return
            }
            guard first == 0 else {
                self = .data(handle: first, payload: Array(bytes.dropFirst()))
                return
            }
            guard bytes.count >= 13, MultiLink.uint64(bytes, at: 2) == client else {
                self = .ignored
                return
            }
            let service = UInt16(bytes[10]) | UInt16(bytes[11]) << 8
            switch bytes[1] {
            case 0x01:
                let status = bytes[12]
                if status == 0, bytes.count >= 14, bytes[13] != 0, let known = Service(rawValue: service) {
                    self = .registered(known, handle: bytes[13])
                } else {
                    self = .refused(service: service, status: status)
                }
            case 0x03:
                self = .closed(handle: bytes[12])
            default:
                self = .ignored
            }
        }
    }

    public static func register(_ service: Service, client: UInt64 = client) -> Data {
        control(type: 0x00, service: service, client: client, trailer: 0x00)
    }

    public static func close(_ service: Service, handle: UInt8, client: UInt64 = client) -> Data {
        control(type: 0x02, service: service, client: client, trailer: handle)
    }

    public static func readings(_ service: Service, payload: [UInt8]) -> [WatchReading] {
        var readings: [WatchReading] = []
        func add(_ metric: WatchMetric, _ value: Int?, in range: ClosedRange<Int>) {
            if let value, range.contains(value) {
                readings.append(WatchReading(metric, value))
            }
        }
        switch service {
        case .heartRate:
            add(.heartRate, byte(payload, 1), in: 1...254)
            add(.restingHeartRate, byte(payload, 2), in: 1...254)
        case .steps:
            add(.steps, int32(payload, 0), in: 0...1_000_000)
            add(.stepGoal, int32(payload, 4), in: 1...1_000_000)
        case .calories:
            add(.calories, int32(payload, 0), in: 0...100_000)
            add(.activeCalories, int32(payload, 4), in: 0...100_000)
        case .floors:
            add(.floorsClimbed, uint16(payload, 0), in: 0...10_000)
        case .stress:
            add(.stress, uint16(payload, 0), in: 0...100)
        case .bodyBattery:
            add(.bodyBattery, byte(payload, 0), in: 0...100)
        case .respiration:
            add(.respiration, byte(payload, 0).map { Int(Int8(truncatingIfNeeded: $0)) }, in: 1...100)
        }
        return readings
    }

    private static func control(type: UInt8, service: Service, client: UInt64, trailer: UInt8) -> Data {
        var data = Data([0x00, type])
        withUnsafeBytes(of: client.littleEndian) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: service.rawValue.littleEndian) { data.append(contentsOf: $0) }
        data.append(trailer)
        return data
    }

    private static func byte(_ bytes: [UInt8], _ index: Int) -> Int? {
        bytes.indices.contains(index) ? Int(bytes[index]) : nil
    }

    private static func uint16(_ bytes: [UInt8], _ index: Int) -> Int? {
        guard bytes.count >= index + 2 else {
            return nil
        }
        return Int(bytes[index]) | Int(bytes[index + 1]) << 8
    }

    private static func int32(_ bytes: [UInt8], _ index: Int) -> Int? {
        guard bytes.count >= index + 4 else {
            return nil
        }
        let raw = (0..<4).reduce(UInt32(0)) { $0 | UInt32(bytes[index + $1]) << (8 * UInt32($1)) }
        return Int(Int32(bitPattern: raw))
    }

    private static func uint64(_ bytes: [UInt8], at index: Int) -> UInt64 {
        (0..<8).reduce(UInt64(0)) { $0 | UInt64(bytes[index + $1]) << (8 * UInt64($1)) }
    }
}
