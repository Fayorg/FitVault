import BackupStores
import Foundation

public protocol BackupConnecting: Sendable {
    func open(_ place: BackupPlace, automatic: Bool) async throws -> any BackupStore
}

public struct BackupConnector: BackupConnecting {
    let paths: Paths
    let secrets: any SecretStore

    public init(paths: Paths, secrets: any SecretStore = KeychainSecretStore()) {
        self.paths = paths
        self.secrets = secrets
    }

    static let meteredMessage = "Waiting for a network without a data limit."
    static let localNetworkMessage = "macOS doesn't let FitVault use the local network. Turn FitVault on in System Settings › Privacy & Security › Local Network."

    public static var iCloudDrive: URL {
        URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true).appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
    }

    public static var hasICloudDrive: Bool {
        FileManager.default.fileExists(atPath: iCloudDrive.path)
    }

    static func mountFolder(_ place: BackupPlace) -> URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
        return caches.appendingPathComponent("\(Paths.bundleIdentifier)/mounts/\(place.id)", isDirectory: true)
    }

    public func open(_ place: BackupPlace, automatic: Bool) async throws -> any BackupStore {
        if automatic, let networks = place.networks {
            let current = Set(CurrentNetwork.routers().map(\.fingerprint))
            guard networks.contains(where: { current.contains($0.id) }) else {
                throw BackupStoreError.unreachable("Not on a network you chose for this place.")
            }
        }
        let metered = automatic && place.kind.usesNetwork ? await CurrentNetwork.metered() : false
        if metered, !place.kind.isNearby {
            throw BackupStoreError.unreachable(Self.meteredMessage)
        }
        switch place.kind {
        case .thisMac:
            try FileManager.default.createDirectory(at: paths.backups, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            return FolderStore(root: paths.backups)
        case .folder:
            guard let path = place.path, !path.isEmpty else {
                throw BackupStoreError.refused("Choose a folder for this place.")
            }
            return FolderStore(root: URL(fileURLWithPath: path, isDirectory: true))
        case .iCloudDrive:
            guard Self.hasICloudDrive else {
                throw BackupStoreError.refused("iCloud Drive is off on this Mac. Turn it on in System Settings.")
            }
            return FolderStore(root: Self.iCloudDrive)
        case .smb:
            return try await openSMB(place, metered: metered)
        case .sftp:
            return try await openSFTP(place, metered: metered)
        case .s3:
            guard let bucket = place.bucket, !bucket.isEmpty, let key = place.user, !key.isEmpty else {
                throw BackupStoreError.refused("Fill in the bucket and the key.")
            }
            let provider = place.provider ?? .other
            guard let endpoint = provider.endpoint(region: place.region ?? "") ?? place.address, !endpoint.isEmpty else {
                throw BackupStoreError.refused("Fill in the storage address.")
            }
            return try S3Store(
                endpoint: endpoint,
                region: provider.signingRegion(place.region ?? ""),
                bucket: bucket,
                prefix: place.path ?? "",
                accessKey: key,
                secretKey: try secret(place)
            )
        case .webdav:
            return try WebDAVStore(address: place.address ?? "", folder: place.path ?? "", user: place.user ?? "", password: try secret(place))
        case .googleDrive:
            return GoogleDriveStore(session: OAuthSession(provider: AppRegistrations.google, account: place.secretAccount, secrets: secrets))
        case .oneDrive:
            return OneDriveStore(session: OAuthSession(provider: AppRegistrations.microsoft, account: place.secretAccount, secrets: secrets))
        case .dropbox:
            return DropboxStore(session: OAuthSession(provider: AppRegistrations.dropbox, account: place.secretAccount, secrets: secrets))
        }
    }

    func secret(_ place: BackupPlace) throws -> String {
        guard let secret = try secrets.read(place.secretAccount), !secret.isEmpty else {
            throw BackupStoreError.signIn("The password for \(place.name) is missing. Enter it again.")
        }
        return secret
    }

    static func addresses(_ place: BackupPlace) -> [String] {
        [place.address, place.secondAddress].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    func firstReachable<Address: Sendable>(_ addresses: [Address], metered: Bool, host: @Sendable (Address) -> (String, Int)) async throws -> Address {
        guard let first = addresses.first else {
            throw BackupStoreError.refused("Enter an address.")
        }
        let targets = addresses.map(host)
        let checks = await withTaskGroup(of: (Int, HostCheck).self) { group in
            for (index, target) in targets.enumerated() {
                group.addTask { (index, await HostProbe.check(host: target.0, port: target.1)) }
            }
            var results = [HostCheck](repeating: .unreachable, count: targets.count)
            for await (index, check) in group {
                results[index] = check
            }
            return results
        }
        for (index, check) in checks.enumerated() {
            if case .reachable(let local) = check, local || !metered {
                return addresses[index]
            }
        }
        if checks.contains(.reachable(local: false)) {
            throw BackupStoreError.unreachable(Self.meteredMessage)
        }
        if checks.contains(.notAllowed) {
            throw BackupStoreError.refused(Self.localNetworkMessage)
        }
        throw BackupStoreError.unreachable("\(host(first).0) can't be reached right now.")
    }

    private func openSMB(_ place: BackupPlace, metered: Bool) async throws -> any BackupStore {
        var addresses: [SMBAddress] = []
        for text in Self.addresses(place) {
            var address = try SMBAddress(text, share: addresses.first?.share)
            if let first = addresses.first, address.folder.isEmpty, address.share == first.share {
                address.folder = first.folder
            }
            addresses.append(address)
        }
        let address = try await firstReachable(addresses, metered: metered) { ($0.host, $0.port ?? 445) }
        let user = place.user ?? ""
        return try await SMBShare.open(address, user: user, password: user.isEmpty ? "" : try secret(place), mountFolder: Self.mountFolder(place))
    }

    private func openSFTP(_ place: BackupPlace, metered: Bool) async throws -> any BackupStore {
        let servers = try Self.servers(place)
        let server = try await firstReachable(servers, metered: metered) { ($0.host, $0.port) }
        return try SFTPStore(server: server, folder: place.path ?? "", secret: try secrets.read(place.secretAccount))
    }

    static func servers(_ place: BackupPlace) throws -> [SSHServer] {
        try addresses(place).map { text in
            let (host, port) = try hostAndPort(text)
            return SSHServer(host: host, port: port ?? place.port ?? 22, user: place.user ?? "", keyFile: place.keyFile, hostKeys: place.hostKeys ?? [])
        }
    }

    static func hostAndPort(_ text: String) throws -> (String, Int?) {
        var text = text
        if let range = text.range(of: "://") {
            guard ["sftp", "ssh"].contains(text[..<range.lowerBound].lowercased()) else {
                throw BackupStoreError.refused("Use an address like nas.local or sftp://nas.local.")
            }
            text = String(text[range.upperBound...])
        }
        text = String(text.prefix { $0 != "/" })
        if let at = text.lastIndex(of: "@") {
            text = String(text[text.index(after: at)...])
        }
        if text.filter({ $0 == ":" }).count == 1, let colon = text.firstIndex(of: ":") {
            guard let port = Int(text[text.index(after: colon)...]), (1...65535).contains(port) else {
                throw BackupStoreError.refused("\"\(text)\" isn't a valid address.")
            }
            return (String(text[..<colon]), port)
        }
        return (text, nil)
    }
}
