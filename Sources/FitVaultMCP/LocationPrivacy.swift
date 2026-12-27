import Foundation
import GarminPersonalAPI

enum LocationPrivacy {
    static func withoutCoordinates(_ text: String) -> String? {
        guard isCoordinate(text) else {
            return text
        }
        return (try? JSONValue(data: Data(text.utf8)).withoutCoordinates.data()).map { String(decoding: $0, as: UTF8.self) }
    }

    static func isCoordinate(_ name: String) -> Bool {
        ["latitude", "longitude"].contains { name.range(of: $0, options: .caseInsensitive) != nil }
    }
}

private extension JSONValue {
    var withoutCoordinates: JSONValue {
        switch self {
        case .object(let object):
            return .object(object.filter { !LocationPrivacy.isCoordinate($0.key) }.mapValues(\.withoutCoordinates))
        case .array(let items):
            return .array(items.map(\.withoutCoordinates))
        default:
            return self
        }
    }
}
