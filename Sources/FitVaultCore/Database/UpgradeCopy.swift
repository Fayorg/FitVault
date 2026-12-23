import Foundation
import GRDB

public enum UpgradeError: Error, LocalizedError {
    case copyFailed(String)

    public var errorDescription: String? {
        switch self {
        case .copyFailed(let message):
            return "FitVault needs to upgrade the vault but couldn't save a copy of it first, so nothing was changed: \(message)"
        }
    }
}

enum UpgradeCopy {
    static let folderName = "before-upgrade"
    static let prefix = "fitvault-"
    static let suffix = ".sqlite"
    static let kept = 3

    static func folder(for database: URL) -> URL {
        database.deletingLastPathComponent().appendingPathComponent(folderName, isDirectory: true)
    }

    @discardableResult
    static func saveIfNeeded(
        _ database: any DatabaseWriter,
        at url: URL,
        migrator: DatabaseMigrator = Migrations.migrator,
        now: Date = Date()
    ) throws -> URL? {
        let needsUpgrade = try database.read { db in
            try !migrator.appliedIdentifiers(db).isEmpty && !migrator.hasCompletedMigrations(db)
        }
        guard needsUpgrade else {
            return nil
        }
        do {
            return try save(database, in: folder(for: url), now: now)
        } catch {
            throw UpgradeError.copyFailed(error.localizedDescription)
        }
    }

    private static func save(_ database: any DatabaseWriter, in folder: URL, now: Date) throws -> URL {
        let manager = FileManager.default
        try manager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let name = prefix + stamp(now) + suffix
        let copy = folder.appendingPathComponent(name)
        let partial = folder.appendingPathComponent(".\(name).\(UUID().uuidString).partial")
        do {
            try database.vacuum(into: partial.path)
            try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: partial.path)
            try manager.moveItem(at: partial, to: copy)
        } catch {
            try? manager.removeItem(at: partial)
            throw error
        }
        for old in copies(in: folder).dropFirst(kept) {
            try? manager.removeItem(at: old)
        }
        return copy
    }

    static func copies(in folder: URL) -> [URL] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files
            .filter { $0.lastPathComponent.hasPrefix(prefix) && $0.lastPathComponent.hasSuffix(suffix) }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    private static func stamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMdd-HHmmss-SSS"
        return formatter.string(from: date)
    }
}
