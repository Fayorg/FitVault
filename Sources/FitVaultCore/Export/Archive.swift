import Foundation

enum Archive {
    static func zip(directory: URL, to destination: URL, keepParent: Bool = true) throws {
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-c", "-k", "--norsrc", "--noextattr", "--noacl"] + (keepParent ? ["--keepParent"] : []) + [directory.path, destination.path]
        let errors = Pipe()
        process.standardError = errors
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let message = String(data: errors.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            throw ExportError.archiveFailed(message.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    static func entries(_ archive: URL) throws -> [String] {
        let listing = archive.deletingLastPathComponent().appendingPathComponent("entries-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: listing) }
        try unzip(["-Z1", archive.path], output: listing)
        return try String(contentsOf: listing, encoding: .utf8).split(separator: "\n").map(String.init)
    }

    static func extract(_ name: String, from archive: URL, to target: URL) throws {
        try unzip(["-p", archive.path, name], output: target)
    }

    static func extractFolder(_ name: String, from archive: URL, to target: URL) throws {
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        try unzip(["-qq", "-j", "-o", archive.path, name + "/*", "-d", target.path], output: nil)
        let keys: Set<URLResourceKey> = [.isRegularFileKey]
        for item in try FileManager.default.contentsOfDirectory(at: target, includingPropertiesForKeys: Array(keys)) {
            if try item.resourceValues(forKeys: keys).isRegularFile != true {
                try FileManager.default.removeItem(at: item)
            }
        }
    }

    private static func unzip(_ arguments: [String], output: URL?) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        var handle: FileHandle?
        if let output {
            FileManager.default.createFile(atPath: output.path, contents: nil, attributes: [.posixPermissions: 0o600])
            handle = try FileHandle(forWritingTo: output)
        }
        process.standardOutput = handle ?? FileHandle.nullDevice
        defer { try? handle?.close() }
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw BackupError.damaged("its contents can't be unpacked")
        }
    }

    static func temporaryDirectory(named name: String) throws -> URL {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent("fitvault-\(UUID().uuidString)", isDirectory: true)
        let directory = parent.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    static func cleanUp(_ directory: URL) {
        try? FileManager.default.removeItem(at: directory.deletingLastPathComponent())
    }
}

enum CSV {
    static func field(_ text: String) -> String {
        guard text.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" || $0 == "\r" }) else {
            return text
        }
        return "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    static func line(_ values: [String]) -> String {
        values.map(field).joined(separator: ",") + "\r\n"
    }
}
