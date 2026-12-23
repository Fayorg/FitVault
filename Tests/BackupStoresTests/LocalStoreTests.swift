import Foundation
import Testing
@testable import BackupStores

@Suite("Folder, SFTP and WebDAV places")
struct LocalStoreTests {
    @Test("A folder keeps the store contract")
    func folder() async throws {
        let scratch = try Scratch()
        defer { scratch.remove() }
        try await checkContract(FolderStore(root: scratch.url))
    }

    @Test("A missing disk is unreachable and is never created")
    func missingFolder() async throws {
        let scratch = try Scratch()
        defer { scratch.remove() }
        let root = scratch.url.appendingPathComponent("Unplugged")
        let store = FolderStore(root: root)
        let file = try scratch.file("a", Data("a".utf8))
        await #expect(throws: BackupStoreError.unreachable("\(root.path) isn't available. Is the disk connected?")) {
            try await store.upload(file, to: "FitVault/a")
        }
        #expect(!FileManager.default.fileExists(atPath: root.path))
    }

    @Test("Nothing is written to the empty folder left behind by a lost share")
    func lostShare() async throws {
        let scratch = try Scratch()
        defer { scratch.remove() }
        let share = scratch.url.appendingPathComponent("Share")
        try FileManager.default.createDirectory(at: share, withIntermediateDirectories: true)
        let store = FolderStore(root: share, share: share)
        await #expect(throws: BackupStoreError.unreachable("The connection to the backup folder was lost.")) {
            try await store.write(Data("a".utf8), to: "FitVault/a")
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: share.path).isEmpty)
    }

    @Test("A failed connection to a NAS leaves nothing behind")
    func failedMount() throws {
        let scratch = try Scratch()
        defer { scratch.remove() }
        let mounts = scratch.url.appendingPathComponent("mounts")
        #expect(throws: BackupStoreError.signIn("No")) {
            _ = try MountLease(mounts.appendingPathComponent("nas")) { throw BackupStoreError.signIn("No") }
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: mounts.path).isEmpty)
    }

    @Test("A folder that can't be written to is refused")
    func readOnlyFolder() async throws {
        let scratch = try Scratch()
        defer { scratch.remove() }
        let root = scratch.url.appendingPathComponent("Locked")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o500])
        do {
            try await FolderStore(root: root).write(Data("a".utf8), to: "FitVault/a")
            Issue.record("The write should fail")
        } catch BackupStoreError.refused {
        }
    }

    @Test("SFTP keeps the store contract with a key that has a passphrase", .enabled(if: LocalSSHServer.isAvailable), .timeLimit(.minutes(2)))
    func sftp() async throws {
        let passphrase = "two words \"$HOME\""
        let server = try LocalSSHServer(passphrase: passphrase)
        defer { server.stop() }
        let keys = try await SSHServer.scanKeys(host: "127.0.0.1", port: server.port)
        #expect(keys.contains { $0.hasPrefix("ssh-ed25519 ") })
        #expect(SSHServer.fingerprint(keys[0])?.hasPrefix("SHA256:") == true)
        let store = try SFTPStore(server: server.server(hostKeys: keys), folder: server.folder + "/Back ups/deep", secret: passphrase)
        try await checkContract(store, size: 100_000)
        #expect(!FileManager.default.fileExists(atPath: store.session.path))
    }

    @Test("SFTP refuses a wrong passphrase and a server with another key", .enabled(if: LocalSSHServer.isAvailable), .timeLimit(.minutes(2)))
    func sftpRefusals() async throws {
        let server = try LocalSSHServer(passphrase: "right one")
        defer { server.stop() }
        let keys = try await SSHServer.scanKeys(host: "127.0.0.1", port: server.port)
        let wrong = try SFTPStore(server: server.server(hostKeys: keys), folder: server.folder, secret: "wrong one")
        do {
            _ = try await wrong.list("")
            Issue.record("The sign-in should fail")
        } catch BackupStoreError.signIn {
        }
        await wrong.close()
        let other = try String(contentsOf: server.scratch.url.appendingPathComponent("client.pub"), encoding: .utf8).split(separator: " ").prefix(2).joined(separator: " ")
        let impostor = try SFTPStore(server: server.server(hostKeys: [other]), folder: server.folder, secret: "right one")
        do {
            _ = try await impostor.list("")
            Issue.record("The other server should be refused")
        } catch BackupStoreError.serverChanged {
        }
        await impostor.close()
        await #expect(throws: BackupStoreError.self) {
            _ = try await SSHServer.scanKeys(host: "-oProxyCommand=touch")
        }
        #expect(throws: BackupStoreError.self) {
            _ = try SFTPStore(server: SSHServer(host: "-oProxyCommand=x", user: "a", hostKeys: keys))
        }
    }

    @Test("WebDAV keeps the store contract", .enabled(if: LocalWebDAVServer.isAvailable), .timeLimit(.minutes(2)))
    func webDAV() async throws {
        let server = try await LocalWebDAVServer(user: "fitvault", password: "pass:word é")
        defer { server.stop() }
        let store = try WebDAVStore(address: server.address, folder: "Back ups/deep", user: "fitvault", password: "pass:word é")
        try await checkContract(store)
        let wrong = try WebDAVStore(address: server.address, user: "fitvault", password: "nope")
        await #expect(throws: BackupStoreError.signIn("The user name or password wasn't accepted.")) {
            _ = try await wrong.list("")
        }
    }

    @Test("Nextcloud addresses point at the user's files")
    func nextcloud() throws {
        #expect(try WebDAVStore.nextcloudAddress("cloud.example.com", user: "a b") == "https://cloud.example.com/remote.php/dav/files/a%20b")
        #expect(try WebDAVStore.nextcloudAddress("https://example.com:8443/nextcloud/", user: "x") == "https://example.com:8443/nextcloud/remote.php/dav/files/x")
    }

    @Test("Readable connections are only allowed on the local network")
    func plainAddresses() throws {
        for host in ["nas", "nas.local", "192.168.1.20", "10.0.0.4", "172.20.1.1", "100.100.4.2", "localhost", "[fd12::1]"] {
            #expect(try LocalAddress.checked("http://\(host)/dav").scheme == "http")
        }
        for host in ["example.com", "8.8.8.8", "172.32.0.1", "192.168.1.20.example.com"] {
            #expect(throws: BackupStoreError.self) {
                _ = try LocalAddress.checked("http://\(host)/dav")
            }
        }
        #expect(try LocalAddress.checked("example.com").scheme == "https")
        #expect(throws: BackupStoreError.self) {
            _ = try LocalAddress.checked("ftp://example.com")
        }
    }

    @Test("Shares are mounted where macOS allows it: outside the Library, without symlinks")
    func mountRoot() {
        let path = SMBShare.mountRoot.path
        #expect(!path.contains("/Library/"))
        #expect(realpath(path, nil).map { String(cString: $0) } == path)
        #expect(SMBShare.error(EPERM, address: SMBAddress.sample) != .signIn("nas.local didn't accept the user name or password."))
        #expect(SMBShare.error(EAUTH, address: SMBAddress.sample) == .signIn("nas.local didn't accept the user name or password."))
    }

    @Test("SMB addresses are read in the usual spellings")
    func smbAddresses() throws {
        let plain = try SMBAddress("smb://nas.local/backups/deep folder")
        #expect(plain.host == "nas.local")
        #expect(plain.share == "backups")
        #expect(plain.folder == "deep folder")
        #expect(plain.port == nil)
        #expect(try SMBAddress("\\\\NAS\\Back ups") == SMBAddress("NAS/Back%20ups"))
        let port = try SMBAddress("smb://user@10.0.0.2:4450/data")
        #expect(port.host == "10.0.0.2")
        #expect(port.port == 4450)
        #expect(try SMBAddress("192.168.1.20", share: "backups").share == "backups")
        #expect(port.url?.absoluteString == "smb://10.0.0.2:4450/data")
        for text in ["", "smb://nas.local", "https://nas.local/x", "-x/y", "nas/../x"] {
            #expect(throws: BackupStoreError.self) {
                _ = try SMBAddress(text)
            }
        }
        #expect(SMBShare.matches("//fitvault@NAS.local/Backups", address: plain))
        #expect(!SMBShare.matches("//fitvault@nas.local/media", address: plain))
    }

    @Test("A closed port is unreachable, an open one is found")
    func probes() async throws {
        let (descriptor, port) = try FreePort.listen()
        #expect(await HostProbe.check(host: "127.0.0.1", port: port) == .reachable(local: true))
        close(descriptor)
        #expect(await HostProbe.check(host: "127.0.0.1", port: port) == .unreachable)
        #expect(await HostProbe.ipv4(of: "localhost") == "127.0.0.1")
    }
}

extension SMBAddress {
    static var sample: SMBAddress {
        try! SMBAddress("smb://nas.local/backups")
    }
}
