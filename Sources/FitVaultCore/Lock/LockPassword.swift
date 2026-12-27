import BackupStores
import CryptoKit
import Foundation
import Security

public enum LockPassword: Sendable, Hashable {
    case password(String)
    case pin(String)

    public static let pinLength = 4...6

    public static func isPIN(_ text: String) -> Bool {
        pinLength.contains(text.count) && text.allSatisfy { $0.isASCII && $0.isNumber }
    }
}

public enum VaultUnlock: Sendable, Hashable {
    case touchID(String)
    case password(String)
    case words([String])
}

public struct LockMethod: Sendable, Hashable {
    public enum Kind: Sendable, Hashable {
        case password
        case pin(digits: Int)
    }

    public var kind: Kind
    public var touchID: Bool

    public init(kind: Kind, touchID: Bool) {
        self.kind = kind
        self.touchID = touchID
    }
}

public struct LockGuards: Sendable {
    public var presence: any PresenceGuard
    public var pin: any PINGuard

    public init(presence: any PresenceGuard = SecureEnclaveGuard(), pin: any PINGuard = SecureEnclavePINGuard()) {
        self.presence = presence
        self.pin = pin
    }
}

public protocol PINGuard: Sendable {
    typealias Agreement = (P256.KeyAgreement.PublicKey) throws -> SharedSecret

    var isAvailable: Bool { get }
    func makeKey() throws -> Data
    func agreement(_ key: Data) throws -> Agreement
}

public struct SecureEnclavePINGuard: PINGuard {
    public init() {}

    public var isAvailable: Bool {
        SecureEnclave.isAvailable
    }

    public func makeKey() throws -> Data {
        guard isAvailable, let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, [.privateKeyUsage], nil) else {
            throw VaultLockError.pinUnavailable
        }
        return try SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: access).dataRepresentation
    }

    public func agreement(_ key: Data) throws -> Agreement {
        let enclave = try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: key)
        return { try enclave.sharedSecretFromKeyAgreement(with: $0) }
    }
}

public struct PINLock: Codable, Sendable, Hashable {
    public static let prefix = "lock-pin-"
    static let purpose = Data("fitvault vault pin v1".utf8)
    static let iterations = 100_000
    static let rounds = 256

    public var digits: Int
    var salt: Data
    var iterations: Int
    var rounds: Int
    var key: Data
    var wrapped: Data

    var account: String {
        Self.prefix + FileDigest.hex(salt.prefix(8))
    }

    static func make(_ pin: String, for key: VaultKey, keychain: any SecretStore, using guardian: any PINGuard) throws -> PINLock {
        guard LockPassword.isPIN(pin) else {
            throw VaultLockError.badPIN
        }
        guard guardian.isAvailable else {
            throw VaultLockError.pinUnavailable
        }
        var lock = PINLock(digits: pin.count, salt: SymmetricKey(size: .bits256).data, iterations: iterations, rounds: rounds, key: try guardian.makeKey(), wrapped: Data())
        let secret = SymmetricKey(size: .bits256).data
        lock.wrapped = try AES.KeyWrap.wrap(key.secret, using: lock.wrappingKey(pin, secret: secret, agree: guardian.agreement(lock.key)))
        try keychain.write(secret.base64EncodedString(), account: lock.account, label: "FitVault PIN")
        do {
            guard try keychain.read(lock.account) == secret.base64EncodedString(), try lock.open(pin, keychain: keychain, using: guardian) == key else {
                throw VaultLockError.pinUnavailable
            }
        } catch {
            lock.discard(keychain)
            throw error
        }
        return lock
    }

    func open(_ pin: String, keychain: any SecretStore, using guardian: any PINGuard) throws -> VaultKey {
        guard let secret = (try? keychain.read(account)).flatMap({ Data(base64Encoded: $0) }), let agree = try? guardian.agreement(key) else {
            throw VaultLockError.pinUnavailable
        }
        let wrapping: SymmetricKey
        do {
            wrapping = try wrappingKey(pin, secret: secret, agree: agree)
        } catch {
            throw VaultLockError.pinUnavailable
        }
        guard let opened = try? AES.KeyWrap.unwrap(wrapped, using: wrapping) else {
            throw VaultLockError.wrongPIN
        }
        return VaultKey(opened)
    }

    func discard(_ keychain: any SecretStore) {
        try? keychain.delete(account)
    }

    private func wrappingKey(_ pin: String, secret: Data, agree: PINGuard.Agreement) throws -> SymmetricKey {
        let stretched = try BackupKeyHeader.wrappingKey(pin, salt: salt, iterations: iterations)
        var state = HKDF<SHA256>.deriveKey(inputKeyMaterial: stretched, salt: secret, info: Self.purpose, outputByteCount: 32)
        for _ in 0..<rounds {
            state = try agree(Self.point(state.data)).hkdfDerivedSymmetricKey(using: SHA256.self, salt: state.data, sharedInfo: Self.purpose, outputByteCount: 32)
        }
        return state
    }

    static func point(_ seed: Data) throws -> P256.KeyAgreement.PublicKey {
        for counter in UInt8.min...UInt8.max {
            let candidate = Data([2]) + Data(SHA256.hash(data: purpose + seed + [counter]))
            if let point = try? P256.KeyAgreement.PublicKey(compressedRepresentation: candidate) {
                return point
            }
        }
        throw VaultLockError.pinUnavailable
    }
}

extension SymmetricKey {
    var data: Data {
        withUnsafeBytes { Data($0) }
    }
}
