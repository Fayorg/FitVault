import BackupStores
import Foundation

public struct StoredBackup: Sendable, Hashable, Identifiable {
    public let placeID: String
    public let home: String
    public let name: String
    public let mac: String?
    public let date: Date
    public let bytes: Int64
    public let isEncrypted: Bool
    public let isOldFormat: Bool

    public var id: String {
        "\(placeID)/\(path)"
    }

    public var path: String {
        StorePath.join(home, name)
    }
}

struct MacMarker: Codable {
    var mac: String
    var vault: String
}

struct PlaceMarker: Codable {
    var format: Int
    var id: String
}

struct KeyFile: Codable {
    var keys: [BackupKeyHeader]
}

struct PlaceContents: Sendable {
    let store: any BackupStore
    let place: BackupPlace
    let timeZone: TimeZone

    static let filesFolder = "files"
    static let oldFilesFolder = "activities"
    static let keysName = "keys.json"
    static let macName = "mac.json"

    var files: String {
        StorePath.join(place.home, Self.filesFolder)
    }

    func json<Value: Decodable>(_ type: Value.Type, at path: String) async throws -> Value? {
        guard let data = try await store.read(path) else {
            return nil
        }
        return try? JSONDecoder().decode(type, from: data)
    }

    func write(_ value: some Encodable, to path: String) async throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try await store.write(encoder.encode(value), to: path)
    }

    func backups(in home: String, mac: String?, items: [StoredItem]) -> [StoredBackup] {
        items.compactMap { item in
            guard !item.isFolder else {
                return nil
            }
            if let (date, encrypted) = BackupName.parse(item.name) {
                return StoredBackup(placeID: place.id, home: home, name: item.name, mac: mac, date: date, bytes: item.bytes, isEncrypted: encrypted, isOldFormat: false)
            }
            if let date = BackupName.parseOld(item.name, timeZone: timeZone) {
                return StoredBackup(placeID: place.id, home: home, name: item.name, mac: mac, date: date, bytes: item.bytes, isEncrypted: false, isOldFormat: true)
            }
            return nil
        }
    }

    func own() async throws -> (backups: [StoredBackup], leftovers: [String]) {
        let items = try await store.list(place.home)
        var backups = backups(in: place.home, mac: nil, items: items)
        if place.kind == .folder {
            backups += self.backups(in: "", mac: nil, items: try await store.list("")).filter(\.isOldFormat)
        }
        let old = Date().addingTimeInterval(-86400)
        let leftovers = items.filter { $0.name.hasSuffix(StorePath.partialSuffix) && ($0.modified ?? .distantPast) < old && $0.modified != nil }.map { StorePath.join(place.home, $0.name) }
        return (backups.sorted { $0.date > $1.date }, leftovers)
    }

    func everything() async throws -> [StoredBackup] {
        var result: [StoredBackup] = []
        if place.kind == .thisMac || place.mac != nil {
            result = try await own().backups
        } else if place.kind == .folder {
            result = backups(in: "", mac: nil, items: try await store.list(""))
        }
        guard place.kind != .thisMac else {
            return result
        }
        for folder in try await store.list(place.rootFolder) where folder.isFolder && folder.name != place.mac {
            let home = StorePath.join(place.rootFolder, folder.name)
            result += backups(in: home, mac: folder.name, items: try await store.list(home))
        }
        return result.sorted { $0.date > $1.date }
    }

    func keyHeaders(home: String) async throws -> [BackupKeyHeader] {
        try await json(KeyFile.self, at: StorePath.join(home, Self.keysName))?.keys ?? []
    }

    func checkMarker() async throws {
        guard let path = place.markerPath, let expected = place.marker else {
            return
        }
        guard let found = try await json(PlaceMarker.self, at: path) else {
            throw BackupStoreError.serverChanged("FitVault's folder isn't in \(place.name) any more. If that's expected, set the place up again.")
        }
        guard found.id == expected else {
            throw BackupStoreError.serverChanged("\(place.name) isn't the place you added, so FitVault didn't write to it. If you replaced it, set the place up again.")
        }
    }

    func prepared(vaultID: String, mac: String) async throws -> BackupPlace {
        var place = place
        guard let markerPath = place.markerPath else {
            return place
        }
        if place.root == nil {
            place.root = place.rootFolder
        }
        if let found = try await json(PlaceMarker.self, at: markerPath) {
            place.marker = found.id
        } else {
            let marker = PlaceMarker(format: 1, id: UUID().uuidString.lowercased())
            try await write(marker, to: markerPath)
            place.marker = marker.id
        }
        let wanted = place.mac ?? mac
        for number in 1...50 {
            let name = number == 1 ? wanted : "\(wanted) \(number)"
            let path = StorePath.join(place.rootFolder, name, Self.macName)
            if let owner = try await json(MacMarker.self, at: path) {
                guard owner.vault == vaultID else {
                    continue
                }
            } else {
                let existing = try await store.list(StorePath.join(place.rootFolder, name))
                guard existing.isEmpty else {
                    continue
                }
                try await write(MacMarker(mac: name, vault: vaultID), to: path)
            }
            place.mac = name
            return place
        }
        throw BackupStoreError.failed("FitVault couldn't make its folder in \(place.name).")
    }
}
