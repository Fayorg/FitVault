import Darwin
import Foundation
import NetFS

public struct SMBAddress: Sendable, Hashable {
    public var host: String
    public var port: Int?
    public var share: String
    public var folder: String

    public init(_ text: String, share fallback: String? = nil) throws {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\\", with: "/")
        if let range = text.range(of: "://") {
            guard text[..<range.lowerBound].lowercased() == "smb" else {
                throw BackupStoreError.refused("Use an address like smb://nas.local/backups.")
            }
            text = String(text[range.upperBound...])
        }
        if let at = text.firstIndex(of: "@"), at < (text.firstIndex(of: "/") ?? text.endIndex) {
            text = String(text[text.index(after: at)...])
        }
        let parts = try StorePath.checked(text.removingPercentEncoding ?? text)
        guard var host = parts.first else {
            throw BackupStoreError.refused("Enter the NAS's address, like smb://nas.local/backups.")
        }
        if host.filter({ $0 == ":" }).count == 1, let colon = host.firstIndex(of: ":") {
            port = Int(host[host.index(after: colon)...])
            host = String(host[..<colon])
        }
        guard SSHServer.isValid(host: host) else {
            throw BackupStoreError.refused("\"\(host)\" isn't a valid address.")
        }
        self.host = host
        guard let share = parts.dropFirst().first ?? fallback, !share.isEmpty else {
            throw BackupStoreError.refused("Add the name of the shared folder, like smb://\(host)/backups.")
        }
        self.share = share
        folder = parts.dropFirst(2).joined(separator: "/")
    }

    var url: URL? {
        var components = URLComponents()
        components.scheme = "smb"
        components.host = host
        components.port = port
        components.path = "/" + share
        return components.url
    }
}

public enum SMBShare {
    public static func open(_ address: SMBAddress, user: String, password: String, mountFolder: URL) async throws -> FolderStore {
        if let existing = mounted(address), existing.path != mountFolder.path {
            return FolderStore(root: append(address.folder, to: existing), timeout: 600)
        }
        guard let url = address.url else {
            throw BackupStoreError.refused("The NAS address isn't valid.")
        }
        try await Blocking.run(timeout: 40, "\(address.host) took too long to answer.") {
            if mounted(address)?.path != mountFolder.path {
                try mount(url, address: address, user: user, password: password, at: mountFolder)
            }
        }
        let root = append(address.folder, to: mountFolder)
        try await Blocking.run(timeout: 20, "\(address.host) took too long to answer.") {
            try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        }
        return FolderStore(root: root, timeout: 600) {
            try? await Blocking.run(timeout: 20) { eject(mountFolder) }
        }
    }

    static func append(_ folder: String, to root: URL) -> URL {
        StorePath.components(folder).reduce(root) { $0.appendingPathComponent($1, isDirectory: true) }
    }

    static func mount(_ url: URL, address: SMBAddress, user: String, password: String, at folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let open = NSMutableDictionary()
        open[kNAUIOptionKey] = kNAUIOptionNoUI
        if user.isEmpty {
            open[kNetFSUseGuestKey] = true
        }
        let options = NSMutableDictionary()
        options[kNetFSSoftMountKey] = true
        options[kNetFSMountAtMountDirKey] = true
        options[kNetFSMountFlagsKey] = NSNumber(value: MNT_DONTBROWSE | MNT_NOSUID | MNT_NODEV)
        let status = NetFSMountURLSync(
            url as CFURL,
            folder as CFURL,
            (user.isEmpty ? nil : user) as CFString?,
            (user.isEmpty ? nil : password) as CFString?,
            open,
            options,
            nil
        )
        guard status == 0 || status == EEXIST else {
            throw error(status, address: address)
        }
    }

    static func error(_ status: Int32, address: SMBAddress) -> BackupStoreError {
        switch status {
        case EAUTH, EACCES, EPERM, -5000, -5023, -5042, -5045, -5046, -5999, -6004:
            return .signIn("\(address.host) didn't accept the user name or password.")
        case ENOENT, ENODEV, -6003:
            return .refused("There is no shared folder called \(address.share) on \(address.host).")
        case ETIMEDOUT, EHOSTDOWN, EHOSTUNREACH, ENETUNREACH, ECONNREFUSED, ECONNRESET, ENOTCONN:
            return .unreachable("\(address.host) can't be reached right now.")
        default:
            return .failed("macOS couldn't connect to \(address.host) (error \(status)).")
        }
    }

    static func eject(_ folder: URL) {
        if unmount(folder.path, 0) != 0 {
            _ = unmount(folder.path, MNT_FORCE)
        }
        rmdir(folder.path)
    }

    static func mounted(_ address: SMBAddress) -> URL? {
        var pointer: UnsafeMutablePointer<statfs>?
        let count = getmntinfo(&pointer, MNT_NOWAIT)
        guard count > 0, let pointer else {
            return nil
        }
        for index in 0..<Int(count) {
            var entry = pointer[index]
            let type = withUnsafeBytes(of: &entry.f_fstypename) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            guard type == "smbfs" else {
                continue
            }
            let source = withUnsafeBytes(of: &entry.f_mntfromname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            guard matches(source, address: address) else {
                continue
            }
            let path = withUnsafeBytes(of: &entry.f_mntonname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return nil
    }

    static func matches(_ source: String, address: SMBAddress) -> Bool {
        guard source.hasPrefix("//"), let mounted = try? SMBAddress(String(source.dropFirst(2))) else {
            return false
        }
        return mounted.host.lowercased() == address.host.lowercased()
            && mounted.share.lowercased() == address.share.lowercased()
            && (mounted.port ?? 445) == (address.port ?? 445)
    }
}
