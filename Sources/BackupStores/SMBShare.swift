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
    public static var mountRoot: URL {
        var folder = [CChar](repeating: 0, count: Int(PATH_MAX))
        var resolved = [CChar](repeating: 0, count: Int(PATH_MAX))
        guard confstr(_CS_DARWIN_USER_CACHE_DIR, &folder, folder.count) > 0, realpath(folder, &resolved) != nil else {
            return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".fitvault", isDirectory: true)
        }
        return URL(fileURLWithPath: String(decoding: resolved.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self), isDirectory: true)
    }

    public static func open(_ address: SMBAddress, user: String, password: String, mountFolder: URL) async throws -> FolderStore {
        guard let url = address.url else {
            throw BackupStoreError.refused("The NAS address isn't valid.")
        }
        let (share, lease) = try await Blocking.run(timeout: 40, "\(address.host) took too long to answer.") {
            if let existing = mounted(address), existing.path != mountFolder.path {
                return (existing, MountLease?.none)
            }
            let lease = try MountLease(mountFolder) {
                try mount(url, address: address, user: user, password: password, at: mountFolder)
                guard isMounted(mountFolder) else {
                    throw BackupStoreError.failed("macOS didn't connect to \(address.share) on \(address.host).")
                }
            }
            return (mountFolder, lease)
        }
        let root = append(address.folder, to: share)
        let store = FolderStore(root: root, share: share, timeout: 600) {
            try? await Blocking.run(timeout: 20) { lease?.end() }
        }
        do {
            try await Blocking.run(timeout: 20, "\(address.host) took too long to answer.") {
                guard isMounted(share) else {
                    throw BackupStoreError.unreachable("The connection to \(address.host) was lost.")
                }
                try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            }
        } catch {
            await store.close()
            throw error
        }
        return store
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
        guard status == 0 || isMounted(folder) else {
            rmdir(folder.path)
            throw error(status, address: address)
        }
    }

    static func error(_ status: Int32, address: SMBAddress) -> BackupStoreError {
        switch status {
        case EAUTH, EACCES, -5000, -5023, -5042, -5045, -5046, -5999, -6004:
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

    static func isMounted(_ folder: URL) -> Bool {
        var entry = statfs()
        guard statfs(folder.path, &entry) == 0 else {
            return false
        }
        return text(&entry.f_fstypename) == "smbfs" && text(&entry.f_mntonname) == folder.path
    }

    static func mounted(_ address: SMBAddress) -> URL? {
        var pointer: UnsafeMutablePointer<statfs>?
        let count = getmntinfo_r_np(&pointer, MNT_NOWAIT)
        guard count > 0, let pointer else {
            return nil
        }
        defer { free(pointer) }
        for index in 0..<Int(count) where text(&pointer[index].f_fstypename) == "smbfs" {
            if matches(text(&pointer[index].f_mntfromname), address: address) {
                return URL(fileURLWithPath: text(&pointer[index].f_mntonname), isDirectory: true)
            }
        }
        return nil
    }

    private static func text<Field>(_ field: inout Field) -> String {
        withUnsafeBytes(of: &field) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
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

final class MountLease: @unchecked Sendable {
    private let folder: URL
    private let path: String
    private let lock = NSLock()
    private var file: Int32 = -1

    init(_ folder: URL, mount: () throws -> Void) throws {
        self.folder = folder
        path = folder.path + ".lock"
        try FileManager.default.createDirectory(at: folder.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        for _ in 0..<40 {
            file = Darwin.open(path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
            guard file >= 0 else {
                throw BackupStoreError.failed("FitVault couldn't prepare the connection to the NAS.")
            }
            if flock(file, LOCK_EX | LOCK_NB) == 0, isCurrent, !SMBShare.isMounted(folder) {
                do {
                    try mount()
                } catch {
                    unlink(path)
                    throw error
                }
            }
            if flock(file, LOCK_SH) == 0, isCurrent, SMBShare.isMounted(folder) {
                return
            }
            release()
            usleep(250_000)
        }
        throw BackupStoreError.unreachable("The connection to the NAS was lost.")
    }

    deinit {
        release()
    }

    private var isCurrent: Bool {
        var opened = stat()
        var named = stat()
        return fstat(file, &opened) == 0 && stat(path, &named) == 0 && opened.st_ino == named.st_ino
    }

    private func release() {
        if file >= 0 {
            Darwin.close(file)
            file = -1
        }
    }

    func end() {
        lock.lock()
        defer { lock.unlock() }
        guard file >= 0 else {
            return
        }
        flock(file, LOCK_UN)
        if flock(file, LOCK_EX | LOCK_NB) == 0, isCurrent {
            if SMBShare.isMounted(folder) {
                SMBShare.eject(folder)
            }
            unlink(path)
        }
        release()
    }
}
