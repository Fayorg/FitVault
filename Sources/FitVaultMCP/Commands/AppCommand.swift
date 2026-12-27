import FitVaultCore
import Foundation
import GarminPersonalAPI

public enum AppCommand: Codable, Sendable, Hashable {
    public struct Sync: Codable, Sendable, Hashable {
        public var backfill = true
        public var datasets: Set<Dataset>?
        public var downloadsFiles = true
        public var refreshesReference = false

        public init(backfill: Bool = true, datasets: Set<Dataset>? = nil, downloadsFiles: Bool = true, refreshesReference: Bool = false) {
            self.backfill = backfill
            self.datasets = datasets
            self.downloadsFiles = downloadsFiles
            self.refreshesReference = refreshesReference
        }
    }

    public struct Export: Codable, Sendable, Hashable {
        public var format: ExportFormat
        public var from: CalendarDate?
        public var to: CalendarDate?
        public var destination: URL?

        public init(format: ExportFormat, from: CalendarDate? = nil, to: CalendarDate? = nil, destination: URL? = nil) {
            self.format = format
            self.from = from
            self.to = to
            self.destination = destination
        }
    }

    public struct Fit: Codable, Sendable, Hashable {
        public var id: Int
        public var sections: Set<ActivityFITOptions.Section>
        public var maxPoints: Int
        public var from: Double?
        public var to: Double?
        public var fields: [String]
        public var includesLocation: Bool
        public var showsMessages: Bool

        public init(
            id: Int,
            sections: Set<ActivityFITOptions.Section> = [],
            maxPoints: Int = ActivityFITOptions.defaultPoints,
            from: Double? = nil,
            to: Double? = nil,
            fields: [String] = [],
            includesLocation: Bool = false,
            showsMessages: Bool = false
        ) {
            self.id = id
            self.sections = sections
            self.maxPoints = maxPoints
            self.from = from
            self.to = to
            self.fields = fields
            self.includesLocation = includesLocation
            self.showsMessages = showsMessages
        }
    }

    case status
    case sync(Sync)
    case backUp(places: [String])
    case backups(place: String)
    case backupPlaces
    case export(Export)
    case fit(Fit)
}

public enum CommandOutput: Codable, Sendable, Hashable {
    case line(String)
    case progress(String)
    case problem(String)
    case exported(URL, bytes: Int64, items: Int)
    case finished(Int32)
}

public struct CommandError: Error, LocalizedError, Equatable {
    public let errorDescription: String?

    public init(_ message: String) {
        errorDescription = message
    }
}
