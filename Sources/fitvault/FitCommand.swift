import ArgumentParser
import FitVaultCore
import Foundation
import GarminFIT
import GarminPersonalAPI

struct FitCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "fit",
        abstract: "Decode an activity's original FIT file, as the AI sees it."
    )

    @OptionGroup var options: VaultOptions

    @Argument(help: "Activity id.")
    var id: Int?

    @Option(name: .customLong("section"), help: "Only these sections: \(ActivityFITOptions.Section.allCases.map(\.rawValue).joined(separator: ", ")).")
    var sections: [String] = []

    @Option(name: .customLong("max-points"), help: "Time-series points, 0 to leave the series out.")
    var maxPoints = ActivityFITOptions.defaultPoints

    @Option(name: .customLong("from"), help: "Start of the time-series window, in seconds since the start.")
    var from: Double?

    @Option(name: .customLong("to"), help: "End of the time-series window, in seconds since the start.")
    var to: Double?

    @Option(name: .customLong("field"), help: "Only these time-series fields, e.g. heart_rate.")
    var fields: [String] = []

    @Flag(name: .customLong("gps"), help: "Include GPS positions.")
    var gps = false

    @Flag(name: .customLong("messages"), help: "Print every decoded message instead of the report.")
    var messages = false

    @Flag(name: .customLong("check-all"), help: "Decode every stored activity file and print only counts.")
    var checkAll = false

    func validate() throws {
        if !checkAll, id == nil {
            throw ValidationError("Give an activity id, or --check-all.")
        }
        for name in sections where ActivityFITOptions.Section(rawValue: name) == nil {
            throw ValidationError("Unknown section '\(name)'.")
        }
    }

    func run() async throws {
        let vault = options.vault
        let reader = try vault.openReadOnlyDatabase()
        let loader = ActivityFITLoader(reader: reader, activities: vault.paths.activities) {
            (try? vault.loadSettings()) ?? Settings()
        }
        if checkAll {
            try await check(loader)
            return
        }
        let loaded: LoadedActivityFIT
        do {
            loaded = try await loader.load(id: id ?? 0)
        } catch let error as ActivityFITError {
            Console.error(error.description)
            throw ExitCode.failure
        }
        let output: JSONValue
        if messages {
            output = ActivityFITReport.messages(loaded, includeLocation: gps)
        } else {
            let chosen = Set(sections.compactMap(ActivityFITOptions.Section.init(rawValue:)))
            let report = ActivityFITOptions(
                sections: chosen.isEmpty ? Set(ActivityFITOptions.Section.allCases) : chosen,
                maxPoints: maxPoints,
                from: from,
                to: to,
                fields: fields,
                includeLocation: gps,
                byteBudget: .max
            )
            output = ActivityFITReport.build(loaded, options: report)
        }
        print(String(decoding: try output.data(prettyPrinted: true), as: UTF8.self))
    }

    func check(_ loader: ActivityFITLoader) async throws {
        let ids = try await loader.storedActivityIDs()
        var decoded = 0
        var checksum = 0
        var incomplete = 0
        var failures: [String: Int] = [:]
        var counts: [String: Int] = [:]
        let started = Date()
        for id in ids {
            do {
                let loaded = try await loader.load(id: id)
                decoded += 1
                if !loaded.file.checksumValid {
                    checksum += 1
                }
                if !loaded.file.isComplete {
                    incomplete += 1
                }
                for message in loaded.file.messages {
                    counts[message.name ?? "undocumented \(message.number)", default: 0] += 1
                }
            } catch let error as ActivityFITError {
                failures[Self.kind(error), default: 0] += 1
            }
        }
        print("Files: \(ids.count), decoded: \(decoded), checksum mismatch: \(checksum), incomplete: \(incomplete), failed: \(failures.values.reduce(0, +))")
        for (kind, count) in failures.sorted(by: { $0.key < $1.key }) {
            print("  \(kind): \(count)")
        }
        print(String(format: "Time: %.2f s", Date().timeIntervalSince(started)))
        print("")
        for (name, count) in counts.sorted(by: { $0.value > $1.value }) {
            print(name.padding(toLength: 28, withPad: " ", startingAt: 0) + "\(count)")
        }
    }

    static func kind(_ error: ActivityFITError) -> String {
        switch error {
        case .unknownActivity: return "unknown activity"
        case .noOriginalFile: return "no original file"
        case .downloadsOff: return "downloads off"
        case .notDownloaded: return "not downloaded"
        case .missingOnDisk: return "missing on disk"
        case .unreadable: return "unreadable"
        }
    }
}
