import BackupStores
import CryptoKit
import Foundation
import LocalAuthentication
import Security

public struct PresenceLock: Codable, Sendable, Hashable {
    public var key: Data
    public var ephemeral: Data
    public var wrapped: Data
}

public protocol PresenceGuard: Sendable {
    var isAvailable: Bool { get }
    func wrap(_ key: VaultKey) throws -> PresenceLock
    func unwrap(_ lock: PresenceLock, reason: String) async throws -> VaultKey
}

enum PresenceWrapping {
    static let purpose = Data("fitvault vault lock v1".utf8)

    static func wrap(_ key: VaultKey, for publicKey: P256.KeyAgreement.PublicKey, blob: Data) throws -> PresenceLock {
        let ephemeral = P256.KeyAgreement.PrivateKey()
        let wrapping = wrappingKey(try ephemeral.sharedSecretFromKeyAgreement(with: publicKey), ephemeral: ephemeral.publicKey)
        return PresenceLock(key: blob, ephemeral: ephemeral.publicKey.x963Representation, wrapped: try AES.KeyWrap.wrap(key.secret, using: wrapping))
    }

    static func unwrap(_ lock: PresenceLock, agree: (P256.KeyAgreement.PublicKey) throws -> SharedSecret) throws -> VaultKey {
        let ephemeral = try P256.KeyAgreement.PublicKey(x963Representation: lock.ephemeral)
        let wrapping = wrappingKey(try agree(ephemeral), ephemeral: ephemeral)
        return VaultKey(try AES.KeyWrap.unwrap(lock.wrapped, using: wrapping))
    }

    private static func wrappingKey(_ shared: SharedSecret, ephemeral: P256.KeyAgreement.PublicKey) -> SymmetricKey {
        shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: ephemeral.x963Representation, sharedInfo: purpose, outputByteCount: 32)
    }
}

public struct SecureEnclaveGuard: PresenceGuard {
    public init() {}

    public var isAvailable: Bool {
        SecureEnclave.isAvailable && LAContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
    }

    public func wrap(_ key: VaultKey) throws -> PresenceLock {
        guard isAvailable, let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, [.privateKeyUsage, .biometryCurrentSet], nil) else {
            throw VaultLockError.noTouchID
        }
        let enclave = try SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: access)
        return try PresenceWrapping.wrap(key, for: enclave.publicKey, blob: enclave.dataRepresentation)
    }

    public func unwrap(_ lock: PresenceLock, reason: String) async throws -> VaultKey {
        try await Task.detached(priority: .userInitiated) {
            let context = LAContext()
            context.localizedReason = reason
            context.localizedFallbackTitle = ""
            defer { context.invalidate() }
            let enclave: SecureEnclave.P256.KeyAgreement.PrivateKey
            do {
                enclave = try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: lock.key, authenticationContext: context)
            } catch {
                throw VaultLockError.touchIDChanged
            }
            do {
                return try PresenceWrapping.unwrap(lock) { try enclave.sharedSecretFromKeyAgreement(with: $0) }
            } catch {
                throw Self.isCancelled(error) ? VaultLockError.cancelled : VaultLockError.touchIDChanged
            }
        }.value
    }

    static func isCancelled(_ error: any Error) -> Bool {
        var next: NSError? = error as NSError
        while let current = next {
            if current.domain == LAErrorDomain {
                return true
            }
            if current.domain == NSOSStatusErrorDomain, [errSecUserCanceled, errSecAuthFailed, errSecInteractionNotAllowed].contains(OSStatus(current.code)) {
                return true
            }
            next = current.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return false
    }
}

public struct VaultLockFile: Codable, Sendable, Hashable {
    static let currentFormat = 1

    public struct Recovery: Codable, Sendable, Hashable {
        public var header: BackupKeyHeader
        public var wrapped: Data
    }

    public var format: Int
    public var keyID: String
    public var presence: PresenceLock?
    public var pin: PINLock?
    public var recovery: Recovery

    init(key: VaultKey, presence: PresenceLock?, pin: PINLock?, backupKey: BackupKey, header: BackupKeyHeader) throws {
        format = Self.currentFormat
        keyID = key.id
        self.presence = presence
        self.pin = pin
        recovery = try Self.recovery(key, backupKey: backupKey, header: header)
    }

    var method: LockMethod {
        LockMethod(kind: pin.map { .pin(digits: $0.digits) } ?? .password, touchID: presence != nil)
    }

    static func recovery(_ key: VaultKey, backupKey: BackupKey, header: BackupKeyHeader) throws -> Recovery {
        guard backupKey.id == header.keyID else {
            throw BackupError.keyMissing
        }
        return Recovery(header: header, wrapped: try AES.KeyWrap.wrap(key.secret, using: wrappingKey(backupKey)))
    }

    private static func wrappingKey(_ backupKey: BackupKey) -> SymmetricKey {
        backupKey.derived("fitvault vault lock v1", length: 32)
    }

    static func load(from url: URL) throws -> VaultLockFile {
        let data = try Data(contentsOf: url)
        struct Version: Decodable {
            var format: Int
        }
        if let version = try? JSONDecoder().decode(Version.self, from: data), version.format > currentFormat {
            throw VaultLockError.newerVersion
        }
        do {
            return try JSONDecoder().decode(VaultLockFile.self, from: data)
        } catch {
            throw VaultLockError.damaged("\(url.lastPathComponent) can't be read")
        }
    }

    func save(to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try PrivateFile.write(encoder.encode(self), to: url)
    }

    func checked(_ key: VaultKey) throws -> VaultKey {
        guard key.id == keyID else {
            throw VaultLockError.damaged("the key doesn't belong to this vault")
        }
        return key
    }

    func open(_ way: VaultUnlock, keychain: any SecretStore, using guards: LockGuards) async throws -> VaultKey {
        if case .touchID(let reason) = way {
            guard let presence else {
                throw VaultLockError.noTouchID
            }
            return try checked(await guards.presence.unwrap(presence, reason: reason))
        }
        return try await Task.detached(priority: .userInitiated) {
            try checked(key(way, keychain: keychain, using: guards))
        }.value
    }

    private func key(_ way: VaultUnlock, keychain: any SecretStore, using guards: LockGuards) throws -> VaultKey {
        let backupKey: BackupKey
        switch way {
        case .touchID:
            throw VaultLockError.noTouchID
        case .password(let text):
            if let pin {
                return try pin.open(text, keychain: keychain, using: guards.pin)
            }
            do {
                backupKey = try recovery.header.unlock(passphrase: text)
            } catch BackupError.wrongPassphrase, BackupError.wordsOnly {
                throw VaultLockError.wrongPassword
            }
        case .words(let words):
            backupKey = try BackupKey(words: words)
            guard backupKey.id == recovery.header.keyID else {
                throw VaultLockError.wrongWords
            }
        }
        guard let secret = try? AES.KeyWrap.unwrap(recovery.wrapped, using: Self.wrappingKey(backupKey)) else {
            throw VaultLockError.damaged("the recovery key doesn't open it")
        }
        return VaultKey(secret)
    }
}
