import Foundation

enum CommandLineTool {
    static var linkURL: URL {
        URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".local/bin/fitvault")
    }

    static func installedTarget() -> String? {
        try? FileManager.default.destinationOfSymbolicLink(atPath: linkURL.path)
    }

    static func install(pointingTo executable: String) throws {
        let manager = FileManager.default
        try manager.createDirectory(at: linkURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if (try? manager.attributesOfItem(atPath: linkURL.path)) != nil {
            try manager.removeItem(at: linkURL)
        }
        try manager.createSymbolicLink(atPath: linkURL.path, withDestinationPath: executable)
    }
}
