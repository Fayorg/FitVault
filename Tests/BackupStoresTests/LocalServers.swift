import CryptoKit
import Darwin
import Foundation
@testable import BackupStores

enum FreePort {
    static func listen() throws -> (descriptor: Int32, port: Int) {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(descriptor, $0, length) }
        }
        guard bound == 0, Darwin.listen(descriptor, 16) == 0 else {
            throw POSIXError(.EADDRINUSE)
        }
        withUnsafeMutablePointer(to: &address) {
            _ = $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(descriptor, $0, &length) }
        }
        return (descriptor, Int(UInt16(bigEndian: address.sin_port)))
    }

    static func next() throws -> Int {
        let (descriptor, port) = try listen()
        close(descriptor)
        return port
    }
}

@discardableResult
func runTool(_ tool: String, _ arguments: [String]) throws -> Int32 {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: tool)
    process.arguments = arguments
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    process.waitUntilExit()
    return process.terminationStatus
}

final class LocalSSHServer: @unchecked Sendable {
    static let isAvailable = ["/usr/sbin/sshd", "/usr/bin/sftp", "/usr/bin/ssh-keygen"].allSatisfy(FileManager.default.isExecutableFile(atPath:))

    let scratch: Scratch
    let port: Int
    private let descriptor: Int32

    init(passphrase: String = "") throws {
        scratch = try Scratch()
        (descriptor, port) = try FreePort.listen()
        let root = scratch.url.path
        try runTool("/usr/bin/ssh-keygen", ["-q", "-t", "ed25519", "-N", "", "-f", root + "/host"])
        try runTool("/usr/bin/ssh-keygen", ["-q", "-t", "ed25519", "-N", passphrase, "-f", root + "/client"])
        try FileManager.default.createDirectory(atPath: root + "/data", withIntermediateDirectories: true)
        try """
        HostKey \(root)/host
        AuthorizedKeysFile \(root)/client.pub
        StrictModes no
        UsePAM no
        PasswordAuthentication no
        Subsystem sftp internal-sftp

        """.write(toFile: root + "/config", atomically: true, encoding: .utf8)
        let descriptor = descriptor
        Thread.detachNewThread {
            while true {
                let client = accept(descriptor, nil, nil)
                guard client >= 0 else {
                    return
                }
                let handle = FileHandle(fileDescriptor: client, closeOnDealloc: true)
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/sbin/sshd")
                process.arguments = ["-i", "-f", root + "/config"]
                process.standardInput = handle
                process.standardOutput = handle
                process.standardError = FileHandle.nullDevice
                try? process.run()
                try? handle.close()
            }
        }
    }

    var folder: String {
        scratch.url.path + "/data"
    }

    func server(hostKeys: [String]) -> SSHServer {
        SSHServer(host: "127.0.0.1", port: port, user: NSUserName(), keyFile: scratch.url.path + "/client", hostKeys: hostKeys)
    }

    func stop() {
        shutdown(descriptor, SHUT_RDWR)
        close(descriptor)
        scratch.remove()
    }
}

final class LocalWebDAVServer {
    static let isAvailable = FileManager.default.isExecutableFile(atPath: "/usr/sbin/httpd") && FileManager.default.fileExists(atPath: "/usr/libexec/apache2/mod_dav_fs.so")

    let scratch: Scratch
    let port: Int
    private let process = Process()

    init(user: String, password: String) async throws {
        scratch = try Scratch()
        port = try FreePort.next()
        let root = scratch.url.resolvingSymlinksInPath().path
        try FileManager.default.createDirectory(atPath: root + "/data", withIntermediateDirectories: true)
        let hash = Data(Insecure.SHA1.hash(data: Data(password.utf8))).base64EncodedString()
        try "\(user):{SHA}\(hash)\n".write(toFile: root + "/users", atomically: true, encoding: .utf8)
        let modules = ["mpm_prefork", "unixd", "authn_core", "authn_file", "authz_core", "authz_user", "auth_basic", "dav", "dav_fs"]
        try """
        ServerRoot "\(root)"
        ServerName 127.0.0.1
        Listen 127.0.0.1:\(port)
        \(modules.map { "LoadModule \($0)_module /usr/libexec/apache2/mod_\($0).so" }.joined(separator: "\n"))
        PidFile "\(root)/pid"
        ErrorLog "\(root)/errors"
        DavLockDB "\(root)/locks"
        DocumentRoot "\(root)/data"
        <Directory "\(root)/data">
        Dav On
        AuthType Basic
        AuthName "FitVault"
        AuthUserFile "\(root)/users"
        Require valid-user
        </Directory>

        """.write(toFile: root + "/config", atomically: true, encoding: .utf8)
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/httpd")
        process.arguments = ["-DFOREGROUND", "-f", root + "/config"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        for _ in 0..<50 {
            if await HostProbe.check(host: "127.0.0.1", port: port, timeout: 1) == .reachable(local: true) {
                return
            }
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    var address: String {
        "http://127.0.0.1:\(port)"
    }

    func stop() {
        process.terminate()
        process.waitUntilExit()
        scratch.remove()
    }
}
