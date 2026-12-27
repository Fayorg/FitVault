import BackupStores
import Foundation

public struct BackupPlaces: Sendable {
    public let vault: Vault
    let secrets: any SecretStore
    let connect: @Sendable (any SecretStore) -> any BackupConnecting
    let mac: String

    public init(vault: Vault, secrets: (any SecretStore)? = nil) {
        self.init(vault: vault, secrets: secrets ?? vault.secrets, mac: MacName.current()) { BackupConnector(paths: vault.paths, secrets: $0) }
    }

    init(vault: Vault, secrets: any SecretStore, mac: String, connect: @escaping @Sendable (any SecretStore) -> any BackupConnecting) {
        self.vault = vault
        self.secrets = secrets
        self.mac = mac
        self.connect = connect
    }

    func vaultID() throws -> String {
        if let id = try vault.loadSettings().vaultID {
            return id
        }
        let id = UUID().uuidString.lowercased()
        try vault.updateSettings { $0.vaultID = id }
        return id
    }

    public func test(_ place: BackupPlace, secret: String?) async throws -> BackupPlace {
        var place = place
        if place.kind == .sftp, (place.hostKeys ?? []).isEmpty {
            place.hostKeys = try await scan(place)
        }
        do {
            try await writeTestFile(place, secret: secret)
            return place
        } catch {
            guard let user = place.user, place.kind == .webdav, let address = place.address, !address.contains("/remote.php/"),
                  let nextcloud = try? WebDAVStore.nextcloudAddress(address, user: user)
            else {
                throw error
            }
            place.address = nextcloud
            do {
                try await writeTestFile(place, secret: secret)
                return place
            } catch {}
            throw error
        }
    }

    private func writeTestFile(_ place: BackupPlace, secret: String?) async throws {
        let store = try await open(place, secret: secret)
        do {
            let name = ".test-\(UUID().uuidString.prefix(8).lowercased())"
            let path = StorePath.join(place.rootFolder, name)
            let data = Data("FitVault test \(UUID().uuidString)".utf8)
            try await store.write(data, to: path)
            guard try await store.read(path) == data else {
                throw BackupStoreError.failed("\(place.name) gave back something else than what FitVault wrote.")
            }
            try await store.delete(path)
            await store.close()
        } catch {
            await store.close()
            throw error
        }
    }

    private func open(_ place: BackupPlace, secret: String?) async throws -> any BackupStore {
        guard let secret else {
            return try await connect(secrets).open(place, automatic: false)
        }
        return try await connect(MemorySecretStore([place.secretAccount: secret])).open(place, automatic: false)
    }

    private func scan(_ place: BackupPlace) async throws -> [String] {
        let servers = try BackupConnector.servers(place)
        var failure: any Error = BackupStoreError.refused("Enter an address.")
        for server in servers {
            switch await HostProbe.check(host: server.host, port: server.port) {
            case .reachable:
                do {
                    return try await SSHServer.scanKeys(host: server.host, port: server.port)
                } catch {
                    failure = error
                }
            case .notAllowed:
                failure = BackupStoreError.refused(BackupConnector.localNetworkMessage)
            case .unreachable:
                failure = BackupStoreError.unreachable("\(server.host) can't be reached right now.")
            }
        }
        throw failure
    }

    @discardableResult
    public func save(_ place: BackupPlace, secret: String?, startsOver: Bool = false) async throws -> BackupPlace {
        var tested = try await test(place, secret: secret)
        if startsOver {
            tested.marker = nil
        }
        let id = try vaultID()
        let store = try await open(tested, secret: secret)
        do {
            let contents = PlaceContents(store: store, place: tested, timeZone: .current)
            if tested.marker == nil {
                tested = try await contents.prepared(vaultID: id, mac: mac)
            } else {
                try await contents.checkMarker()
            }
            await store.close()
        } catch {
            await store.close()
            throw error
        }
        if let secret {
            try secrets.write(secret, account: tested.secretAccount, label: "FitVault backups to \(tested.name)")
        }
        if tested.addedAt == nil {
            tested.addedAt = Date()
        }
        let saved = tested
        try vault.updateSettings { $0.setBackupPlace(saved) }
        try BackupState.update(vault.paths) {
            $0[saved.id].problem = nil
            $0[saved.id].notified = nil
        }
        return saved
    }

    public static func isServerChanged(_ error: any Error) -> Bool {
        if case BackupStoreError.serverChanged = error {
            return true
        }
        return false
    }

    public func suggestedSecondAddress(_ place: BackupPlace) async -> String? {
        guard place.kind.isNearby, (place.secondAddress ?? "").isEmpty, let address = place.address else {
            return nil
        }
        let host = place.kind == .smb ? try? SMBAddress(address).host : try? BackupConnector.hostAndPort(address).0
        guard let host, host.lowercased().hasSuffix(".local") else {
            return nil
        }
        return await HostProbe.ipv4(of: host)
    }

    public func signIn(_ kind: BackupPlace.Kind, open: @Sendable (URL) async throws -> Void) async throws -> String {
        guard let provider = kind.provider else {
            throw BackupStoreError.refused("\(kind.title) has no browser sign-in.")
        }
        return try await OAuthSignIn(provider: provider).run(open: open).encoded
    }

    public func remove(_ id: String) throws {
        guard let place = try vault.loadSettings().backupPlace(id), place.kind != .thisMac else {
            return
        }
        try vault.updateSettings { $0.removeBackupPlace(id) }
        try secrets.delete(place.secretAccount)
        try BackupState.update(vault.paths) { $0.places[id] = nil }
    }

    public func backups(in place: BackupPlace) async throws -> [StoredBackup] {
        let store = try await connect(secrets).open(place, automatic: false)
        do {
            let backups = try await PlaceContents(store: store, place: place, timeZone: .current).everything()
            await store.close()
            return backups
        } catch {
            await store.close()
            throw error
        }
    }

    public func find(_ text: String) throws -> BackupPlace {
        let places = try vault.loadSettings().backupPlaces
        let matches = places.filter { $0.id == text || $0.name.localizedCaseInsensitiveCompare(text) == .orderedSame }
        guard let place = matches.first else {
            throw BackupError.unknownPlace(text)
        }
        return place
    }

    public func acceptSmallerVault() throws {
        try BackupState.update(vault.paths) { state in
            for id in state.places.keys {
                state[id].heldBack = nil
                state[id].counts = nil
            }
        }
    }
}

public struct BackupEncryption: Sendable {
    public let vault: Vault
    let secrets: any SecretStore
    let guards: LockGuards
    let iterations: Int

    public init(vault: Vault, secrets: (any SecretStore)? = nil, guards: LockGuards = LockGuards()) {
        self.init(vault: vault, secrets: secrets ?? vault.secrets, guards: guards, iterations: BackupKeyHeader.iterations)
    }

    init(vault: Vault, secrets: any SecretStore, guards: LockGuards = LockGuards(), iterations: Int) {
        self.vault = vault
        self.secrets = secrets
        self.guards = guards
        self.iterations = iterations
    }

    public func turnOn(_ key: BackupKey, password: LockPassword) throws {
        if case .pin = password, !vault.lock.isOn {
            throw VaultLockError.pinNeedsLock
        }
        let header = try key.header(for: password, iterations: iterations)
        try BackupKeyring(secrets: secrets).save(key)
        try vault.lock.setPassword(password, backupKey: key, header: header, using: guards)
        try vault.updateSettings { $0.setBackupEncryption(header) }
    }

    public func currentKey() throws -> BackupKey {
        guard let header = try vault.loadSettings().backupEncryption else {
            throw BackupError.encryptionNotSetUp
        }
        guard let key = try BackupKeyring(secrets: secrets).key(header.keyID) else {
            throw BackupError.keyMissing
        }
        return key
    }

    public func change(_ password: LockPassword) throws {
        try turnOn(currentKey(), password: password)
    }

    public func recover(_ unlock: BackupUnlock) throws {
        guard let header = try vault.loadSettings().backupEncryption else {
            throw BackupError.encryptionNotSetUp
        }
        guard let key = try unlock.key(for: header, keyring: BackupKeyring(secrets: secrets)) else {
            throw BackupError.keyMissing
        }
        try BackupKeyring(secrets: secrets).save(key)
    }
}

public enum BackupUnlock: Sendable {
    case keychain
    case passphrase(String)
    case words([String])

    func key(for header: BackupKeyHeader, others: [BackupKeyHeader] = [], keyring: BackupKeyring) throws -> BackupKey? {
        switch self {
        case .keychain:
            return try keyring.key(header.keyID)
        case .passphrase(let passphrase):
            let headers = ([header] + others.filter { $0.keyID == header.keyID && $0 != header }).filter(\.hasPassword)
            guard !headers.isEmpty else {
                throw BackupError.wordsOnly
            }
            for candidate in headers {
                do {
                    return try candidate.unlock(passphrase: passphrase)
                } catch BackupError.wrongPassphrase {
                    continue
                }
            }
            throw BackupError.wrongPassphrase
        case .words(let words):
            let key = try BackupKey(words: words)
            guard key.id == header.keyID else {
                throw BackupError.wrongWords
            }
            return key
        }
    }
}
