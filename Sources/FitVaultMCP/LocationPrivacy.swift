import Foundation
import GarminPersonalAPI

enum LocationPrivacy {
    static let columns: [String: Set<String>] = ["activity": ["name"]]
    static let fields = ["latitude", "longitude", "activityname", "parentname", "locationname", "tripname"].map { Array($0.utf8) }

    static func withoutPlaces(_ text: String) -> String? {
        guard namesPlace(text) else {
            return text
        }
        return (try? JSONValue(data: Data(text.utf8)).withoutPlaces.data()).map { String(decoding: $0, as: UTF8.self) }
    }

    static func namesPlace(_ text: String) -> Bool {
        let lowercase: UInt8 = 0x20
        return text.utf8.map { $0 | lowercase }.withUnsafeBytes { bytes in
            guard let start = bytes.baseAddress else {
                return false
            }
            return fields.contains { memmem(start, bytes.count, $0, $0.count) != nil }
        }
    }
}

private extension JSONValue {
    var withoutPlaces: JSONValue {
        switch self {
        case .object(let object):
            return .object(object.filter { !LocationPrivacy.namesPlace($0.key) }.mapValues(\.withoutPlaces))
        case .array(let items):
            return .array(items.map(\.withoutPlaces))
        default:
            return self
        }
    }
}
