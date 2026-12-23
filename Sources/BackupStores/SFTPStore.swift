import CryptoKit
import Foundation

public struct SSHServer: Sendable, Hashable {
    public var host: String
    public var port: Int
    public var user: String
    public var keyFile: String?
    public var hostKeys: [String]

    public init(host: String, port: Int = 22, user: String, keyFile: String? = nil, hostKeys: [String] = []) {
        self.host = host
        self.port = port
        self.user = user
        self.keyFile = keyFile
        self.hostKeys = hostKeys
    }

    static func isValid(host: String) -> Bool {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789.-_:%")
        return !host.isEmpty && !host.hasPrefix("-") && host.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    public static func scanKeys(host: String, port: Int = 22) async throws -> [String] {
        guard isValid(host: host) else {
            throw BackupStoreError.refused("\"\(host)\" isn't a valid address.")
        }
        let result = try await CommandRunner.run("/usr/bin/ssh-keyscan", ["-T", "5", "-p", "\(port)", "-t", "ed25519,ecdsa,rsa", host], timeout: 20)
        let keys = result.output.split(separator: "\n").compactMap { line -> String? in
            let parts = line.split(separator: " ")
            guard parts.count >= 3, !line.hasPrefix("#") else {
                return nil
            }
            return "\(parts[1]) \(parts[2])"
        }
        guard !keys.isEmpty else {
            throw BackupStoreError.unreachable("\(host) doesn't answer as an SSH server.")
        }
        return keys
    }

    public static func fingerprint(_ key: String) -> String? {
        guard let encoded = key.split(separator: " ").last, let data = Data(base64Encoded: String(encoded)) else {
            return nil
        }
        return "SHA256:" + Data(SHA256.hash(data: data)).base64EncodedString().replacingOccurrences(of: "=", with: "")
    }
}

public struct SFTPStore: BackupStore {
    let server: SSHServer
    let root: String
    let secret: String?
    let session: URL

    static let alias = "fitvault-place"

    public init(server: SSHServer, folder: String = "", secret: String? = nil) throws {
        guard SSHServer.isValid(host: server.host), !server.user.isEmpty, !server.user.hasPrefix("-"), !server.user.contains(where: { $0.isWhitespace || $0 == "\"" }) else {
            throw BackupStoreError.refused("The SFTP address or user name isn't valid.")
        }
        guard !server.hostKeys.isEmpty else {
            throw BackupStoreError.serverChanged("FitVault doesn't know this server yet. Test the place again.")
        }
        let parts = try StorePath.checked(folder)
        guard !parts.contains(where: { $0.contains(where: { "*?[]\"\\".contains($0) }) }) else {
            throw BackupStoreError.refused("The folder name can't contain * ? [ ] \" or \\.")
        }
        self.server = server
        self.secret = secret
        root = (folder.hasPrefix("/") ? "/" : "") + parts.joined(separator: "/")
        session = URL(fileURLWithPath: "/tmp/fitvault-\(UUID().uuidString.prefix(12))", isDirectory: true)
    }

    func remote(_ path: String) throws -> String {
        let parts = try StorePath.checked(path)
        let joined = parts.joined(separator: "/")
        guard !joined.contains(where: { "*?[]\"\\".contains($0) }) else {
            throw BackupStoreError.failed("\"\(path)\" isn't a valid path.")
        }
        if root.isEmpty {
            return joined.isEmpty ? "." : "./" + joined
        }
        return joined.isEmpty ? root : (root.hasSuffix("/") ? root : root + "/") + joined
    }

    func prepareSession() throws {
        let manager = FileManager.default
        guard !manager.fileExists(atPath: session.path) else {
            return
        }
        try manager.createDirectory(at: session, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let known = server.hostKeys.map { "\(Self.alias) \($0)\n" }.joined()
        try Data(known.utf8).write(to: session.appendingPathComponent("known"))
        let helper = session.appendingPathComponent("ask")
        try Data("#!/bin/sh\nprintf '%s\\n' \"$FITVAULT_SECRET\"\n".utf8).write(to: helper)
        try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
    }

    var options: [String] {
        var options = [
            "-F", "none",
            "-oHostKeyAlias=\(Self.alias)",
            "-oUserKnownHostsFile=\(session.path)/known",
            "-oGlobalKnownHostsFile=/dev/null",
            "-oStrictHostKeyChecking=yes",
            "-oUpdateHostKeys=no",
            "-oUser=\(server.user)",
            "-oConnectTimeout=10",
            "-oServerAliveInterval=15",
            "-oServerAliveCountMax=3",
            "-oNumberOfPasswordPrompts=1",
            "-oForwardAgent=no",
            "-oClearAllForwardings=yes",
            "-oControlMaster=auto",
            "-oControlPath=\(session.path)/c",
            "-oControlPersist=60",
        ]
        if let keyFile = server.keyFile, !keyFile.isEmpty {
            options += ["-i", (keyFile as NSString).expandingTildeInPath, "-oIdentitiesOnly=yes", "-oPreferredAuthentications=publickey"]
        } else if let secret, !secret.isEmpty {
            options += ["-oPubkeyAuthentication=no", "-oPreferredAuthentications=password,keyboard-interactive"]
        } else {
            options += ["-oPreferredAuthentications=publickey"]
        }
        return options
    }

    var environment: [String: String] {
        guard let secret, !secret.isEmpty else {
            return ["SSH_ASKPASS_REQUIRE": "never"]
        }
        return ["FITVAULT_SECRET": secret, "SSH_ASKPASS": "\(session.path)/ask", "SSH_ASKPASS_REQUIRE": "force"]
    }

    var destination: String {
        server.host.contains(":") ? "[\(server.host)]" : server.host
    }

    func batch(_ commands: [String]) async throws -> CommandResult {
        try prepareSession()
        let batchMode = (secret ?? "").isEmpty ? "yes" : "no"
        return try await CommandRunner.run(
            "/usr/bin/sftp",
            options + ["-oLogLevel=ERROR", "-oBatchMode=\(batchMode)", "-P", "\(server.port)", "-b", "-", destination],
            input: commands.joined(separator: "\n") + "\n",
            environment: environment
        )
    }

    static func quote(_ path: String) -> String {
        "\"" + path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    static func quoteLocal(_ path: String) -> String {
        var result = ""
        for character in path {
            if "*?[]\\\"".contains(character) {
                result.append("\\")
            }
            result.append(character)
        }
        return "\"" + result + "\""
    }

    func check(_ result: CommandResult, path: String) throws {
        guard result.status != 0 else {
            return
        }
        let errors = result.errors
        let lowered = errors.lowercased()
        if lowered.contains("host key verification failed") || lowered.contains("identification has changed") || lowered.contains("host key is known") {
            throw BackupStoreError.serverChanged("\(server.host) isn't the server you added. Its key is different. If you replaced the server, test the place again.")
        }
        if result.status == 255 {
            if lowered.contains("permission denied") || lowered.contains("too many authentication failures") {
                throw BackupStoreError.signIn("\(server.host) didn't accept the user name, password or key.")
            }
            if lowered.contains("unprotected private key") || lowered.contains("invalid format") || lowered.contains("no such identity") {
                throw BackupStoreError.signIn("The SSH key file can't be used.")
            }
            throw BackupStoreError.unreachable("\(server.host) can't be reached right now.")
        }
        if lowered.contains("no such file") || lowered.contains("not found") {
            throw BackupStoreError.notFound(path)
        }
        if lowered.contains("permission denied") {
            throw BackupStoreError.refused("This user isn't allowed to write there.")
        }
        if lowered.contains("no space left") || lowered.contains("quota") {
            throw BackupStoreError.full("There's no space left on \(server.host).")
        }
        if lowered.contains("connection closed") || lowered.contains("connection lost") || lowered.contains("broken pipe") {
            throw BackupStoreError.unreachable("The connection to \(server.host) was lost.")
        }
        let line = errors.split(separator: "\n").last.map(String.init) ?? "error \(result.status)"
        throw BackupStoreError.failed("\(server.host) answered: \(line)")
    }

    static func items(_ output: String, folder: String) -> [StoredItem] {
        let marker = folder.hasSuffix("/") ? folder : folder + "/"
        return output.split(separator: "\n").compactMap { line in
            guard !line.hasPrefix("sftp>"), let range = line.range(of: " " + marker) else {
                return nil
            }
            let fields = line[..<range.lowerBound].split(separator: " ")
            let name = String(line[range.upperBound...])
            guard fields.count >= 8, name != ".", name != "..", !name.contains("/"), let bytes = Int64(fields[fields.count - 4]) else {
                return nil
            }
            return StoredItem(name: name, bytes: bytes, isFolder: fields[0].hasPrefix("d"))
        }
    }

    public func list(_ folder: String) async throws -> [StoredItem] {
        let target = try remote(folder)
        let result = try await batch(["ls -lan \(Self.quote(target))"])
        do {
            try check(result, path: folder)
        } catch BackupStoreError.notFound {
            return []
        }
        return Self.items(result.output, folder: target)
    }

    public func upload(_ file: URL, to path: String, progress: @escaping TransferProgress) async throws {
        let target = try remote(path)
        let partial = try remote(StorePath.partial(path))
        let bytes = Int64((try FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.int64Value ?? 0)
        var commands: [String] = []
        let folders = try StorePath.checked(StorePath.parent(path))
        let rootParts = root.isEmpty ? [] : StorePath.components(root)
        for count in rootParts.indices.map({ $0 + 1 }) {
            commands.append("-mkdir " + Self.quote((root.hasPrefix("/") ? "/" : "") + rootParts.prefix(count).joined(separator: "/")))
        }
        for count in folders.indices.map({ $0 + 1 }) {
            commands.append("-mkdir " + Self.quote(try remote(folders.prefix(count).joined(separator: "/"))))
        }
        commands.append("put \(Self.quoteLocal(file.path)) \(Self.quote(partial))")
        commands.append("ls -lan \(Self.quote(try remote(StorePath.parent(path))))")
        let result = try await batch(commands)
        do {
            try check(result, path: path)
        } catch BackupStoreError.notFound {
            throw BackupStoreError.refused("FitVault can't create its folder on \(server.host). Check the folder and the user's rights.")
        }
        let stored = Self.items(result.output, folder: try remote(StorePath.parent(path))).first { $0.name == StorePath.name(partial) }?.bytes
        guard stored == bytes else {
            _ = try? await batch(["-rm \(Self.quote(partial))"])
            throw BackupStoreError.failed("\(server.host) only kept \(stored ?? 0) of \(bytes) bytes of \(StorePath.name(path)).")
        }
        let move = "rename \(Self.quote(partial)) \(Self.quote(target))"
        let renamed = try await batch([move])
        if renamed.status != 0 {
            try check(try await batch(["-rm \(Self.quote(target))", move]), path: path)
        }
        progress(bytes)
    }

    public func download(_ path: String, to file: URL, progress: @escaping TransferProgress) async throws {
        try? FileManager.default.removeItem(at: file)
        let result = try await batch(["get \(Self.quote(try remote(path))) \(Self.quoteLocal(file.path))"])
        try check(result, path: path)
        progress(Int64((try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.int64Value ?? 0))
    }

    public func delete(_ path: String) async throws {
        let result = try await batch(["rm \(Self.quote(try remote(path)))"])
        do {
            try check(result, path: path)
        } catch BackupStoreError.notFound {
            return
        }
    }

    public func close() async {
        guard FileManager.default.fileExists(atPath: session.path) else {
            return
        }
        _ = try? await CommandRunner.run("/usr/bin/ssh", options + ["-p", "\(server.port)", "-O", "exit", destination], environment: ["SSH_ASKPASS_REQUIRE": "never"], timeout: 5)
        try? FileManager.default.removeItem(at: session)
    }
}
