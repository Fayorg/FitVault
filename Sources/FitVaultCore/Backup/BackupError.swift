import Foundation

public enum BackupError: Error, LocalizedError, Sendable, Hashable {
    case integrityCheckFailed(String)
    case busy
    case encryptionNotSetUp
    case keyMissing
    case wrongPassphrase
    case wordsOnly
    case wrongWords
    case passphraseTooShort
    case locked(BackupKeyHeader)
    case damaged(String)
    case notABackup
    case newerVersion(String?)
    case syncRunning
    case nothingToUndo
    case unknownPlace(String)
    case notPrepared(String)

    public static let minimumPassphrase = 12

    public var errorDescription: String? {
        switch self {
        case .integrityCheckFailed(let message):
            return "The backup failed its integrity check: \(message)"
        case .busy:
            return "Another backup or restore is running. Try again when it's done."
        case .encryptionNotSetUp:
            return "Turn on encryption first."
        case .keyMissing:
            return "This Mac no longer has the key for encrypted backups. Enter your password or recovery words in Settings › Backups."
        case .wrongPassphrase:
            return "That password doesn't open this backup."
        case .wordsOnly:
            return "This backup opens only with your 12 recovery words."
        case .wrongWords:
            return "These recovery words belong to other backups."
        case .passphraseTooShort:
            return "Use at least \(Self.minimumPassphrase) characters."
        case .locked:
            return "This backup is encrypted. Enter its password or recovery words."
        case .damaged(let detail):
            return "This backup is damaged and can't be used: \(detail)"
        case .notABackup:
            return "This file isn't a FitVault backup."
        case .newerVersion(let version):
            return "This backup was made by a newer FitVault\(version.map { " (\($0))" } ?? ""). Update FitVault first."
        case .syncRunning:
            return "A sync is running. Try again when it's done."
        case .nothingToUndo:
            return "There's no restore to undo."
        case .unknownPlace(let name):
            return "There's no backup place called \"\(name)\"."
        case .notPrepared(let message):
            return message
        }
    }
}
