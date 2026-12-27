import AppleArchive
import BackupStores
import CommonCrypto
import CryptoKit
import Foundation
import System

public struct BackupKeyHeader: Codable, Sendable, Hashable {
    public struct PassphraseLock: Codable, Sendable, Hashable {
        public var method: String
        public var iterations: Int
        public var salt: Data
        public var wrapped: Data
    }

    public static let method = "pbkdf2-hmac-sha256+aes-kw"
    static let iterations = 2_000_000
    static let allowedIterations = 1000...50_000_000

    public var format: Int
    public var keyID: String
    public var passphrase: PassphraseLock
    public var wordsOnly: Bool?

    public var hasPassword: Bool {
        wordsOnly != true
    }

    public func unlock(passphrase text: String) throws -> BackupKey {
        guard hasPassword else {
            throw BackupError.wordsOnly
        }
        guard format == 1, passphrase.method == Self.method, Self.allowedIterations.contains(passphrase.iterations) else {
            throw BackupError.newerVersion(nil)
        }
        let wrapping = try Self.wrappingKey(text, salt: passphrase.salt, iterations: passphrase.iterations)
        guard let unwrapped = try? AES.KeyWrap.unwrap(passphrase.wrapped, using: wrapping),
              let key = BackupKey(secret: unwrapped.withUnsafeBytes { Data($0) }), key.id == keyID
        else {
            throw BackupError.wrongPassphrase
        }
        return key
    }

    static func wrappingKey(_ passphrase: String, salt: Data, iterations: Int) throws -> SymmetricKey {
        let password = Array(passphrase.precomposedStringWithCanonicalMapping.utf8).map { Int8(bitPattern: $0) }
        var output = [UInt8](repeating: 0, count: 32)
        let status = CCKeyDerivationPBKDF(
            CCPBKDFAlgorithm(kCCPBKDF2),
            password,
            password.count,
            [UInt8](salt),
            salt.count,
            CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
            UInt32(iterations),
            &output,
            output.count
        )
        guard status == kCCSuccess else {
            throw BackupError.damaged("the passphrase settings can't be read")
        }
        return SymmetricKey(data: output)
    }

    var stamp: String {
        String(FileDigest.hex(SHA256.hash(data: passphrase.salt + passphrase.wrapped)).prefix(16))
    }
}

public struct BackupKey: Sendable, Hashable {
    public static let secretLength = 16

    public let secret: Data

    public init?(secret: Data) {
        guard secret.count == Self.secretLength else {
            return nil
        }
        self.secret = secret
    }

    public init(words: [String]) throws {
        secret = try RecoveryWords.decode(words)
    }

    public static func random() -> BackupKey {
        var generator = SystemRandomNumberGenerator()
        return BackupKey(secret: Data((0..<secretLength).map { _ in UInt8.random(in: .min ... .max, using: &generator) }))!
    }

    public var words: [String] {
        RecoveryWords.encode(secret)
    }

    func derived(_ purpose: String, length: Int) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: secret), salt: Data(), info: Data(purpose.utf8), outputByteCount: length)
    }

    var vaultKey: SymmetricKey {
        derived("fitvault backup key v1", length: 32)
    }

    public var vaultKeyHex: String {
        vaultKey.withUnsafeBytes { FileDigest.hex($0) }
    }

    public var id: String {
        derived("fitvault key id v1", length: 8).withUnsafeBytes { FileDigest.hex($0) }
    }

    func scrambledName(_ text: String) -> String {
        let key = derived("fitvault file names v1", length: 32)
        return String(FileDigest.hex(HMAC<SHA256>.authenticationCode(for: Data(text.utf8), using: key)).prefix(32))
    }

    public func locked(with passphrase: String) throws -> BackupKeyHeader {
        try locked(with: passphrase, iterations: BackupKeyHeader.iterations)
    }

    func locked(with passphrase: String, iterations: Int) throws -> BackupKeyHeader {
        guard passphrase.count >= BackupError.minimumPassphrase else {
            throw BackupError.passphraseTooShort
        }
        var generator = SystemRandomNumberGenerator()
        let salt = Data((0..<32).map { _ in UInt8.random(in: .min ... .max, using: &generator) })
        let wrapping = try BackupKeyHeader.wrappingKey(passphrase, salt: salt, iterations: iterations)
        let wrapped = try AES.KeyWrap.wrap(SymmetricKey(data: secret), using: wrapping)
        return BackupKeyHeader(format: 1, keyID: id, passphrase: .init(method: BackupKeyHeader.method, iterations: iterations, salt: salt, wrapped: wrapped))
    }
}

extension BackupKey {
    func header(for password: LockPassword, iterations: Int) throws -> BackupKeyHeader {
        switch password {
        case .password(let text):
            return try locked(with: text, iterations: iterations)
        case .pin:
            let unused = BackupKeyHeader.PassphraseLock(method: BackupKeyHeader.method, iterations: iterations, salt: SymmetricKey(size: .bits256).data, wrapped: SymmetricKey(size: .init(bitCount: (Self.secretLength + 8) * 8)).data)
            return BackupKeyHeader(format: 1, keyID: id, passphrase: unused, wordsOnly: true)
        }
    }
}

enum BackupCrypto {
    static let magic = Data("AEA1".utf8)

    static func isEncrypted(_ file: URL) throws -> Bool {
        try start(of: file, count: magic.count) == magic
    }

    static func start(of file: URL, count: Int) throws -> Data {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        return try handle.read(upToCount: count) ?? Data()
    }

    static func encrypt(_ file: URL, to target: URL, key: BackupKey, header: BackupKeyHeader) throws {
        let source = try reading(file)
        defer { try? source.close() }
        try encrypt(to: target, key: key, header: header) { stream in
            _ = try ArchiveByteStream.process(readingFrom: source, writingTo: stream)
        }
    }

    static func encrypt(_ data: Data, to target: URL, key: BackupKey, header: BackupKeyHeader) throws {
        try encrypt(to: target, key: key, header: header) { try write(data, to: $0) }
    }

    static func write(_ data: Data, to stream: ArchiveByteStream) throws {
        try data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let count = try stream.write(from: UnsafeRawBufferPointer(rebasing: bytes[offset...]))
                guard count > 0 else {
                    throw CocoaError(.fileWriteUnknown)
                }
                offset += count
            }
        }
    }

    static func encrypt(to target: URL, key: BackupKey, header: BackupKeyHeader, contents: (ArchiveByteStream) throws -> Void) throws {
        guard header.keyID == key.id else {
            throw BackupError.keyMissing
        }
        let context = ArchiveEncryptionContext(profile: .hkdf_sha256_aesctr_hmac__symmetric__none, compressionAlgorithm: .none)
        try context.setSymmetricKey(key.vaultKey)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        context.authData = try encoder.encode(header)
        guard let sink = ArchiveByteStream.fileStream(path: FilePath(target.path), mode: .writeOnly, options: [.create, .truncate], permissions: FilePermissions(rawValue: 0o600)),
              let stream = ArchiveByteStream.encryptionStream(writingTo: sink, encryptionContext: context)
        else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: target.path])
        }
        try contents(stream)
        try stream.close()
        try sink.close()
    }

    static func decrypt(_ file: URL, key: BackupKey) throws -> Data {
        let source = try reading(file)
        defer { try? source.close() }
        guard let context = ArchiveEncryptionContext(from: source) else {
            throw BackupError.damaged("it can't be read")
        }
        do {
            try context.setSymmetricKey(key.vaultKey)
            guard let stream = ArchiveByteStream.decryptionStream(readingFrom: source, encryptionContext: context) else {
                throw BackupError.damaged("it was changed or cut off")
            }
            defer { try? stream.close() }
            var result = Data()
            var chunk = [UInt8](repeating: 0, count: 1 << 20)
            while true {
                let count = try chunk.withUnsafeMutableBytes { try stream.read(into: $0) }
                guard count > 0 else {
                    return result
                }
                result.append(contentsOf: chunk[0..<count])
            }
        } catch {
            throw BackupError.damaged("it was changed or cut off")
        }
    }

    static func header(of file: URL) throws -> BackupKeyHeader {
        let source = try reading(file)
        defer { try? source.close() }
        guard let context = ArchiveEncryptionContext(from: source) else {
            throw BackupError.damaged("it can't be read")
        }
        return try header(of: context)
    }

    static func header(of context: ArchiveEncryptionContext) throws -> BackupKeyHeader {
        guard let data = context.authData, let header = try? JSONDecoder().decode(BackupKeyHeader.self, from: data) else {
            throw BackupError.notABackup
        }
        return header
    }

    static func decrypt(_ file: URL, to target: URL, key: BackupKey) throws {
        let source = try reading(file)
        defer { try? source.close() }
        guard let context = ArchiveEncryptionContext(from: source) else {
            throw BackupError.damaged("it can't be read")
        }
        do {
            try context.setSymmetricKey(key.vaultKey)
            guard let stream = ArchiveByteStream.decryptionStream(readingFrom: source, encryptionContext: context),
                  let sink = ArchiveByteStream.fileStream(path: FilePath(target.path), mode: .writeOnly, options: [.create, .truncate], permissions: FilePermissions(rawValue: 0o600))
            else {
                throw BackupError.damaged("it was changed or cut off")
            }
            _ = try ArchiveByteStream.process(readingFrom: stream, writingTo: sink)
            try stream.close()
            try sink.close()
        } catch {
            try? FileManager.default.removeItem(at: target)
            throw BackupError.damaged("it was changed or cut off")
        }
    }

    private static func reading(_ file: URL) throws -> ArchiveByteStream {
        guard let stream = ArchiveByteStream.fileStream(path: FilePath(file.path), mode: .readOnly, options: [], permissions: FilePermissions(rawValue: 0o600)) else {
            throw CocoaError(.fileReadUnknown, userInfo: [NSFilePathErrorKey: file.path])
        }
        return stream
    }
}

public struct KeychainSecretStore: SecretStore {
    public init() {}

    public func read(_ account: String) throws -> String? {
        try Keychain.read(account: account)
    }

    public func write(_ value: String, account: String, label: String) throws {
        try Keychain.write(value, account: account, label: label)
    }

    public func delete(_ account: String) throws {
        try Keychain.delete(account: account)
    }

    public func accounts(_ prefix: String) throws -> [String] {
        try Keychain.accounts(prefix: prefix)
    }
}

public struct BackupKeyring: Sendable {
    public static let prefix = "backup-"

    let secrets: any SecretStore

    public init(secrets: any SecretStore) {
        self.secrets = secrets
    }

    static func account(_ keyID: String) -> String {
        "\(prefix)key-\(keyID)"
    }

    public func key(_ keyID: String) throws -> BackupKey? {
        guard let text = try secrets.read(Self.account(keyID)), let data = Data(base64Encoded: text), let key = BackupKey(secret: data), key.id == keyID else {
            return nil
        }
        return key
    }

    static func text(_ key: BackupKey) -> String {
        key.secret.base64EncodedString()
    }

    public func save(_ key: BackupKey) throws {
        try secrets.write(Self.text(key), account: Self.account(key.id), label: "FitVault backup encryption key")
    }
}
