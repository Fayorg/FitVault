import BackupStores
import CryptoKit
import Foundation

public enum VaultLockError: Error, LocalizedError, Sendable, Hashable {
    case locked
    case cancelled
    case noTouchID
    case touchIDChanged
    case wrongPassword
    case wrongPIN
    case wrongWords
    case badPIN
    case pinUnavailable
    case pinNeedsLock
    case tooManyTries(seconds: Int)
    case damaged(String)
    case newerVersion
    case alreadyOn
    case busy
    case notTheSame(String)

    public var errorDescription: String? {
        switch self {
        case .locked:
            return "FitVault is locked. Unlock it from its menu bar icon first."
        case .cancelled:
            return "Unlocking was cancelled."
        case .noTouchID:
            return "Touch ID isn't available on this Mac right now."
        case .touchIDChanged:
            return "Touch ID was changed on this Mac. Unlock FitVault another way once, then Touch ID works again."
        case .wrongPassword:
            return "That's not the right password."
        case .wrongPIN:
            return "That's not the right PIN."
        case .wrongWords:
            return "These recovery words belong to another vault."
        case .badPIN:
            return "Use 4 to 6 digits."
        case .pinUnavailable:
            return "This Mac can't check your PIN. Use your recovery words, then choose a new one."
        case .pinNeedsLock:
            return "A PIN only works when FitVault is locked with it. Choose a password instead."
        case .tooManyTries(let seconds):
            return "Too many wrong tries. Try again in \(seconds < 60 ? "\(seconds) seconds" : "\((seconds + 59) / 60) min")."
        case .damaged(let detail):
            return "FitVault can't read the locked data: \(detail)"
        case .newerVersion:
            return "Your data was locked by a newer FitVault. Update FitVault first."
        case .alreadyOn:
            return "FitVault already has a lock."
        case .busy:
            return "FitVault is busy with a sync or backup. Try again when it's done."
        case .notTheSame(let detail):
            return "The new copy of your vault isn't the same as the old one, so nothing was changed: \(detail)"
        }
    }
}

public struct VaultKey: Sendable, Equatable {
    static let length = 32

    let secret: SymmetricKey

    init(_ secret: SymmetricKey) {
        self.secret = secret
    }

    static func random() -> VaultKey {
        VaultKey(SymmetricKey(size: .bits256))
    }

    func derived(_ purpose: String, length: Int = VaultKey.length) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: secret, salt: Data(), info: Data(purpose.utf8), outputByteCount: length)
    }

    var id: String {
        derived("fitvault vault key id v1", length: 8).withUnsafeBytes { FileDigest.hex($0) }
    }

    var databasePassphrase: String {
        "x'" + derived("fitvault database v1").withUnsafeBytes { FileDigest.hex($0) } + "'"
    }
}

enum Sealed {
    static let magic = Data("FVSEAL1\n".utf8)
    static let overhead = Int64(magic.count + 12 + 16)

    static func isSealed(_ data: Data) -> Bool {
        data.prefix(magic.count) == magic
    }

    static func seal(_ data: Data, name: String, key: VaultKey) throws -> Data {
        let box = try AES.GCM.seal(data, using: key.derived("fitvault files v1"), authenticating: Data(name.utf8))
        guard let combined = box.combined else {
            throw VaultLockError.damaged(name)
        }
        return magic + combined
    }

    static func open(_ data: Data, name: String, key: VaultKey) throws -> Data {
        guard isSealed(data) else {
            throw VaultLockError.damaged("\(name) isn't encrypted")
        }
        do {
            let box = try AES.GCM.SealedBox(combined: data.dropFirst(magic.count))
            return try AES.GCM.open(box, using: key.derived("fitvault files v1"), authenticating: Data(name.utf8))
        } catch {
            throw VaultLockError.damaged("\(name) was changed or cut off")
        }
    }

    static func write(_ data: Data, to url: URL, name: String, key: VaultKey) throws {
        try PrivateFile.write(seal(data, name: name, key: key), to: url)
    }

    static func read(_ url: URL, name: String, key: VaultKey) throws -> Data {
        try open(Data(contentsOf: url), name: name, key: key)
    }
}

enum PrivateFile {
    static func write(_ data: Data, to url: URL) throws {
        let manager = FileManager.default
        try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try data.write(to: url, options: .atomic)
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
