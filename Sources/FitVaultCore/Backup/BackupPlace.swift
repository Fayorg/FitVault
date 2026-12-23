import BackupStores
import Foundation

public enum BackupSchedule: String, Codable, Sendable, CaseIterable, Hashable {
    case daily
    case weekly
    case manual

    public var title: String {
        switch self {
        case .daily: return "Every day"
        case .weekly: return "Every week"
        case .manual: return "Only by hand"
        }
    }

    var interval: TimeInterval? {
        switch self {
        case .daily: return 20 * 3600
        case .weekly: return 6.5 * 86400
        case .manual: return nil
        }
    }

    var overdueAfter: TimeInterval? {
        switch self {
        case .daily: return 7 * 86400
        case .weekly: return 14 * 86400
        case .manual: return nil
        }
    }
}

public struct BackupNetwork: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }

    public static func current() -> [BackupNetwork] {
        CurrentNetwork.routers().map { BackupNetwork(id: $0.fingerprint, name: "Router \($0.address)") }
    }
}

public enum S3Provider: String, Codable, Sendable, CaseIterable, Hashable {
    case aws
    case google
    case backblaze
    case cloudflare
    case wasabi
    case other

    public var title: String {
        switch self {
        case .aws: return "Amazon S3"
        case .google: return "Google Cloud Storage"
        case .backblaze: return "Backblaze B2"
        case .cloudflare: return "Cloudflare R2"
        case .wasabi: return "Wasabi"
        case .other: return "Other"
        }
    }

    public var regionTitle: String? {
        switch self {
        case .aws, .backblaze, .wasabi: return "Region"
        case .cloudflare: return "Account ID"
        case .google: return nil
        case .other: return "Region"
        }
    }

    public var regionExample: String {
        switch self {
        case .aws: return "eu-central-1"
        case .backblaze: return "eu-central-003"
        case .wasabi: return "eu-central-2"
        case .cloudflare: return "32 letters and digits"
        case .google, .other: return "auto"
        }
    }

    public func endpoint(region: String) -> String? {
        switch self {
        case .aws: return "https://s3.\(region).amazonaws.com"
        case .google: return "https://storage.googleapis.com"
        case .backblaze: return "https://s3.\(region).backblazeb2.com"
        case .cloudflare: return "https://\(region).r2.cloudflarestorage.com"
        case .wasabi: return "https://s3.\(region).wasabisys.com"
        case .other: return nil
        }
    }

    public func signingRegion(_ region: String) -> String {
        switch self {
        case .google, .cloudflare: return "auto"
        default: return region.isEmpty ? "auto" : region
        }
    }
}

public struct BackupPlace: Codable, Sendable, Hashable, Identifiable {
    public enum Kind: String, Codable, Sendable, CaseIterable, Hashable {
        case thisMac
        case folder
        case iCloudDrive
        case smb
        case sftp
        case s3
        case webdav
        case googleDrive
        case oneDrive
        case dropbox

        public var title: String {
            switch self {
            case .thisMac: return "This Mac"
            case .folder: return "Folder or disk"
            case .iCloudDrive: return "iCloud Drive"
            case .smb: return "NAS"
            case .sftp: return "SFTP"
            case .s3: return "S3"
            case .webdav: return "WebDAV"
            case .googleDrive: return "Google Drive"
            case .oneDrive: return "OneDrive"
            case .dropbox: return "Dropbox"
            }
        }

        var provider: OAuthProvider? {
            switch self {
            case .googleDrive: return AppRegistrations.google
            case .oneDrive: return AppRegistrations.microsoft
            case .dropbox: return AppRegistrations.dropbox
            default: return nil
            }
        }

        public var isAvailable: Bool {
            provider?.isConfigured ?? true
        }

        public var leavesThisMac: Bool {
            self != .thisMac
        }

        public var needsBrowser: Bool {
            provider != nil
        }

        public var isNearby: Bool {
            self == .smb || self == .sftp
        }

        var usesNetwork: Bool {
            ![.thisMac, .folder, .iCloudDrive].contains(self)
        }

        var rootFolder: String {
            [.thisMac, .oneDrive, .dropbox].contains(self) ? "" : "FitVault"
        }
    }

    public static let thisMacID = "this-mac"
    public static let folderID = "folder"

    public var id: String
    public var kind: Kind
    public var name: String
    public var schedule: BackupSchedule
    public var encrypted: Bool
    public var addedAt: Date?
    public var path: String?
    public var address: String?
    public var secondAddress: String?
    public var port: Int?
    public var user: String?
    public var keyFile: String?
    public var hostKeys: [String]?
    public var provider: S3Provider?
    public var bucket: String?
    public var region: String?
    public var networks: [BackupNetwork]?
    public var keepDaily: Int?
    public var keepWeekly: Int?
    public var root: String?
    public var mac: String?
    public var marker: String?

    public init(id: String = UUID().uuidString.lowercased(), kind: Kind, name: String? = nil, schedule: BackupSchedule = .daily, encrypted: Bool = false, path: String? = nil) {
        self.id = id
        self.kind = kind
        self.name = name ?? kind.title
        self.schedule = schedule
        self.encrypted = encrypted
        self.path = path
    }

    public static var thisMac: BackupPlace {
        BackupPlace(id: thisMacID, kind: .thisMac)
    }

    public static func folder(_ path: String, id: String = folderID) -> BackupPlace {
        let expanded = (path as NSString).expandingTildeInPath
        return BackupPlace(id: id, kind: .folder, name: URL(fileURLWithPath: expanded).lastPathComponent, path: expanded)
    }

    public func connects(like other: BackupPlace) -> Bool {
        func connection(_ place: BackupPlace) -> [String?] {
            [place.kind.rawValue, place.path, place.address, place.secondAddress, place.port.map(String.init), place.user, place.keyFile, place.provider?.rawValue, place.bucket, place.region]
        }
        return connection(self) == connection(other)
    }

    public var secretAccount: String {
        "\(BackupKeyring.prefix)place-\(id)"
    }

    var rootFolder: String {
        if let root {
            return root
        }
        if kind == .folder, let path, URL(fileURLWithPath: path).lastPathComponent == "FitVault" {
            return ""
        }
        return kind.rootFolder
    }

    var home: String {
        kind == .thisMac ? "" : StorePath.join(rootFolder, mac ?? "")
    }

    var markerPath: String? {
        kind == .thisMac ? nil : StorePath.join(rootFolder, "fitvault.json")
    }

    var mayHoldOldBackups: Bool {
        kind == .thisMac || kind == .folder
    }

    public var isReady: Bool {
        kind == .thisMac || (marker != nil && mac != nil)
    }

    public var serverFingerprints: [String] {
        (hostKeys ?? []).compactMap { key in
            SSHServer.fingerprint(key).map { "\($0) (\(key.prefix { $0 != " " }))" }
        }
    }

    public var symbol: String {
        switch kind {
        case .thisMac: return "laptopcomputer"
        case .folder: return "externaldrive.fill"
        case .iCloudDrive: return "icloud.fill"
        case .smb: return "server.rack"
        case .sftp: return "terminal.fill"
        case .s3: return "shippingbox.fill"
        case .webdav: return "globe"
        case .googleDrive, .oneDrive, .dropbox: return "cloud.fill"
        }
    }
}

enum MacName {
    static func current() -> String {
        clean(Host.current().localizedName ?? "Mac")
    }

    static func clean(_ name: String) -> String {
        let plain = name.applyingTransform(.toLatin, reverse: false)?.applyingTransform(.stripDiacritics, reverse: false) ?? name
        let kept = plain.replacingOccurrences(of: "'", with: "").replacingOccurrences(of: "\u{2019}", with: "").unicodeScalars.map { scalar -> Character in
            let allowed = scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar) || scalar == "-" || scalar == "_")
            return allowed ? Character(scalar) : " "
        }
        let words = String(kept).split(separator: " ").joined(separator: " ")
        let short = String(words.prefix(40)).trimmingCharacters(in: .whitespaces)
        return short.isEmpty ? "Mac" : short
    }
}
