import ArgumentParser
import FitVaultCore
import FitVaultMCP
import Foundation

struct BackupCommand: AsyncParsableCommand {
    static let inApp = "Settings > Backups"

    static let configuration = CommandConfiguration(
        commandName: "backup",
        abstract: "Back up the vault to one or more places, encrypted if you want.",
        subcommands: [Run.self, List.self, Places.self, Add.self, Remove.self, Test.self, SaveCopy.self, Encryption.self, Folder.self],
        defaultSubcommand: Run.self
    )

    struct Run: AsyncParsableCommand {
        static let configuration = CommandConfiguration(commandName: "run", abstract: "Make a backup now.")

        @OptionGroup var options: VaultOptions

        @Option(help: "Only back up to this place (name or id). Repeat for more than one.")
        var to: [String] = []

        func run() async throws {
            try await options.run(.backUp(places: to))
        }
    }

    struct List: AsyncParsableCommand {
        static let configuration = CommandConfiguration(commandName: "list", abstract: "List the backups in a place.")

        @OptionGroup var options: VaultOptions

        @Option(help: "Place to look in (name or id). Default: This Mac.")
        var from: String = BackupPlace.thisMacID

        func run() async throws {
            try await options.run(.backups(place: from))
        }
    }

    struct Places: AsyncParsableCommand {
        static let configuration = CommandConfiguration(commandName: "places", abstract: "Show where backups go and how each place is doing.")

        @OptionGroup var options: VaultOptions

        func run() async throws {
            try await options.run(.backupPlaces)
        }
    }

    enum PlaceKind: String, ExpressibleByArgument, CaseIterable {
        case folder
        case icloud
        case smb
        case sftp
        case s3
        case webdav

        var kind: BackupPlace.Kind {
            switch self {
            case .folder: return .folder
            case .icloud: return .iCloudDrive
            case .smb: return .smb
            case .sftp: return .sftp
            case .s3: return .s3
            case .webdav: return .webdav
            }
        }
    }

    struct Add: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "add",
            abstract: "Add a place for backups. Passwords are asked for or read from stdin, never passed as an option."
        )

        @OptionGroup var options: VaultOptions

        @Argument(help: "What kind of place: \(PlaceKind.allCases.map(\.rawValue).joined(separator: ", ")).")
        var kind: PlaceKind

        @Argument(help: "Folder path, or the server's address, e.g. smb://nas.local/backups.")
        var address: String?

        @Option(help: "Name shown in FitVault.")
        var name: String?

        @Option(help: "Second address, tried when the first one fails (SMB and SFTP).")
        var secondAddress: String?

        @Option(help: "User name, or the key ID for S3.")
        var user: String?

        @Option(help: "Folder on the server or in the bucket.")
        var folder: String?

        @Option(help: "SSH private key file (SFTP).")
        var sshKey: String?

        @Option(help: "S3 provider: \(S3Provider.allCases.map(\.rawValue).joined(separator: ", ")).")
        var provider: String?

        @Option(help: "S3 bucket.")
        var bucket: String?

        @Option(help: "S3 region, or the account ID for Cloudflare R2.")
        var region: String?

        @Option(help: "How often: daily, weekly or manual.")
        var schedule: String = BackupSchedule.daily.rawValue

        @Flag(name: .customLong("no-encryption"), help: "Keep backups in this place readable.")
        var noEncryption = false

        func run() async throws {
            let vault = try options.readableVault(inApp: BackupCommand.inApp)
            guard let schedule = BackupSchedule(rawValue: schedule) else {
                throw ValidationError("Use daily, weekly or manual for --schedule.")
            }
            if !noEncryption, try vault.loadSettings().backupEncryption == nil {
                throw ValidationError("Turn on encryption first with 'fitvault backup encryption on', or add --no-encryption.")
            }
            var place = BackupPlace(kind: kind.kind, name: name, schedule: schedule, encrypted: !noEncryption)
            place.user = user
            place.secondAddress = secondAddress
            place.path = folder
            var needsSecret = false
            switch kind {
            case .folder:
                guard let address else {
                    throw ValidationError("Add the folder's path.")
                }
                let path = URL(fileURLWithPath: (address as NSString).expandingTildeInPath).standardizedFileURL
                place.path = path.path
                place.name = name ?? path.lastPathComponent
            case .icloud:
                break
            case .smb:
                place.address = address
                needsSecret = user != nil
            case .sftp:
                place.address = address
                place.keyFile = sshKey
                needsSecret = true
            case .s3:
                if let provider {
                    guard let known = S3Provider(rawValue: provider) else {
                        throw ValidationError("Unknown S3 provider \"\(provider)\".")
                    }
                    place.provider = known
                } else {
                    place.provider = .other
                }
                place.address = address
                place.bucket = bucket
                place.region = region
                needsSecret = true
            case .webdav:
                place.address = address
                needsSecret = true
            }
            var secret: String?
            if needsSecret {
                let message = kind == .s3 ? "Secret key: " : (kind == .sftp ? "Password or key passphrase (empty for none): " : "Password: ")
                secret = Console.secret(message)
                if secret?.isEmpty == true {
                    secret = nil
                }
            }
            let saved = try await BackupPlaces(vault: vault).save(place, secret: secret)
            for fingerprint in saved.serverFingerprints {
                print("Server key: \(fingerprint)")
            }
            print("Added \(saved.name) (\(saved.id)). FitVault wrote, read and deleted a test file there.")
        }
    }

    struct Remove: AsyncParsableCommand {
        static let configuration = CommandConfiguration(commandName: "remove", abstract: "Stop backing up to a place. The backups there are kept.")

        @OptionGroup var options: VaultOptions

        @Argument(help: "Place (name or id).")
        var place: String

        func run() async throws {
            let places = try BackupPlaces(vault: options.readableVault(inApp: BackupCommand.inApp))
            let found = try places.find(place)
            guard found.kind != .thisMac else {
                throw ValidationError("This Mac always keeps backups.")
            }
            try places.remove(found.id)
            print("Removed \(found.name). The backups there were kept.")
        }
    }

    struct Test: AsyncParsableCommand {
        static let configuration = CommandConfiguration(commandName: "test", abstract: "Check that a place works by writing, reading and deleting a small file.")

        @OptionGroup var options: VaultOptions

        @Argument(help: "Place (name or id). All places when omitted.")
        var place: String?

        @Flag(name: .customLong("set-up-again"), help: "Accept that the server or disk was replaced.")
        var setUpAgain = false

        @Flag(name: .customLong("accept-smaller"), help: "Accept that the vault got smaller and clean up old backups again.")
        var acceptSmaller = false

        func run() async throws {
            let vault = try options.readableVault(inApp: BackupCommand.inApp)
            let places = BackupPlaces(vault: vault)
            if acceptSmaller {
                try places.acceptSmallerVault()
                print("Old backups are cleaned up again with the next backup.")
                return
            }
            var failed = false
            for var target in try place.map({ [try places.find($0)] }) ?? vault.loadSettings().backupPlaces {
                do {
                    if setUpAgain, target.kind != .thisMac {
                        target.hostKeys = nil
                        try await places.save(target, secret: nil, startsOver: true)
                    } else {
                        _ = try await places.test(target, secret: nil)
                    }
                    print("\(target.name): works")
                } catch {
                    failed = true
                    Console.error("\(target.name): \(error.localizedDescription)")
                }
            }
            if failed {
                throw ExitCode(1)
            }
        }
    }

    struct SaveCopy: AsyncParsableCommand {
        static let configuration = CommandConfiguration(commandName: "save-copy", abstract: "Save one file with everything in it, activity files included.")

        @OptionGroup var options: VaultOptions

        @Argument(help: "File to write, e.g. ~/Desktop/FitVault.fitvault.")
        var file: String

        @Flag(name: .customLong("no-encryption"), help: "Make a readable copy.")
        var noEncryption = false

        func run() async throws {
            let vault = try options.readableVault(inApp: BackupCommand.inApp)
            if !noEncryption, try vault.loadSettings().backupEncryption == nil {
                throw ValidationError("Turn on encryption first with 'fitvault backup encryption on', or add --no-encryption.")
            }
            var url = URL(fileURLWithPath: (file as NSString).expandingTildeInPath)
            if url.pathExtension != "fitvault" {
                url.appendPathExtension("fitvault")
            }
            try await BackupRunner(vault: vault, database: try vault.openDatabase()).saveCopy(to: url, encrypted: !noEncryption)
            print("Saved \(url.path) (\(CommandText.encryption(!noEncryption))).")
        }
    }

    struct Folder: AsyncParsableCommand {
        static let configuration = CommandConfiguration(commandName: "folder", abstract: "Show or change the backup folder ('default' removes it). Backups on this Mac are always kept too.")

        @OptionGroup var options: VaultOptions

        @Argument(help: "New backup folder, e.g. an iCloud Drive or external disk folder.")
        var path: String?

        func run() async throws {
            let vault = try options.readableVault(inApp: BackupCommand.inApp)
            if let path {
                if path == "default" {
                    try BackupPlaces(vault: vault).remove(BackupPlace.folderID)
                } else {
                    let changed = BackupPlace.folder(path)
                    try vault.updateSettings { settings in
                        var place = changed
                        if let current = settings.backupPlace(BackupPlace.folderID), current.path == changed.path {
                            place = current
                        }
                        place.addedAt = place.addedAt ?? Date()
                        settings.setBackupPlace(place)
                    }
                }
            }
            print(try vault.loadSettings().backupPlace(BackupPlace.folderID)?.path ?? vault.paths.backups.path)
        }
    }

    struct Encryption: AsyncParsableCommand {
        static let inApp = "Settings > Security"

        static let configuration = CommandConfiguration(
            commandName: "encryption",
            abstract: "Set up encryption for backups.",
            subcommands: [Status.self, On.self, ChangePassword.self, Words.self],
            defaultSubcommand: Status.self
        )

        static func newPassword() throws -> LockPassword {
            guard let first = Console.secret("New password (at least \(BackupError.minimumPassphrase) characters): "), first.count >= BackupError.minimumPassphrase else {
                throw BackupError.passphraseTooShort
            }
            guard Console.secret("Again: ") == first else {
                throw ValidationError("The two passwords are different.")
            }
            return .password(first)
        }

        static func show(_ words: [String]) {
            for (index, word) in words.enumerated() {
                print(String(format: "%3d. ", index + 1) + word)
            }
        }

        struct Status: AsyncParsableCommand {
            static let configuration = CommandConfiguration(abstract: "Show whether encryption is set up and which places use it.")

            @OptionGroup var options: VaultOptions

            func run() async throws {
                let settings = try options.readableVault(inApp: Encryption.inApp).loadSettings()
                guard settings.backupEncryption != nil else {
                    print("Encryption isn't set up. Run 'fitvault backup encryption on'.")
                    return
                }
                print("Encryption is set up.")
                for place in settings.backupPlaces {
                    print("\(place.name): \(CommandText.encryption(place.encrypted))")
                }
            }
        }

        struct On: AsyncParsableCommand {
            static let configuration = CommandConfiguration(commandName: "on", abstract: "Choose a password and get 12 recovery words.")

            @OptionGroup var options: VaultOptions

            @Flag(name: .customLong("new-words"), help: "Start over with new words. Older backups still need the old ones.")
            var newWords = false

            func run() async throws {
                let vault = try options.readableVault(inApp: Encryption.inApp)
                if try vault.loadSettings().backupEncryption != nil, !newWords {
                    throw ValidationError("Encryption is already set up. Use change-password, or --new-words to start over.")
                }
                guard Console.isInteractive else {
                    throw ValidationError("Run this in a terminal, so you can save the recovery words.")
                }
                let password = try Encryption.newPassword()
                let key = BackupKey.random()
                let words = key.words
                print("\nYour 12 recovery words. Write them down in order, or put them in a password manager:\n")
                Encryption.show(words)
                print("\nThey open your backups if you forget the password. If you lose both, nobody can open these backups, not even FitVault.")
                print("They belong to FitVault and aren't a crypto wallet. Never type them into a website.\n")
                for index in Array(words.indices.shuffled().prefix(2)).sorted() {
                    guard RecoveryWords.completed(Console.prompt("Word \(index + 1): ") ?? "") == words[index] else {
                        throw ValidationError("That isn't word \(index + 1). Encryption wasn't turned on.")
                    }
                }
                try BackupEncryption(vault: vault).turnOn(key, password: password)
                print("Encryption is set up. New places are encrypted unless you add --no-encryption.")
            }
        }

        struct ChangePassword: AsyncParsableCommand {
            static let configuration = CommandConfiguration(commandName: "change-password", abstract: "Choose a new password. The recovery words stay the same.", aliases: ["change-passphrase"])

            @OptionGroup var options: VaultOptions

            func run() async throws {
                let encryption = try BackupEncryption(vault: options.readableVault(inApp: Encryption.inApp))
                _ = try encryption.currentKey()
                try encryption.change(Encryption.newPassword())
                print("Password changed. It opens older backups in a place too, once the next backup there is done. Someone who has an old backup file and knows the old password can still open that file.")
            }
        }

        struct Words: AsyncParsableCommand {
            static let configuration = CommandConfiguration(commandName: "recovery-words", abstract: "Show the recovery words, or turn words into the key for Apple's aea tool.")

            @OptionGroup var options: VaultOptions

            @Flag(name: .customLong("to-key"), help: "Read 12 words and print the vault key.")
            var toKey = false

            func run() async throws {
                if toKey {
                    guard let text = Console.isInteractive ? Console.secret("Recovery words: ") : readLine() else {
                        throw ValidationError("No words were entered.")
                    }
                    print(try BackupKey(words: RecoveryWords.split(text)).vaultKeyHex)
                    return
                }
                let key = try BackupEncryption(vault: options.readableVault(inApp: Encryption.inApp)).currentKey()
                guard Console.isInteractive else {
                    throw ValidationError("Run this in a terminal to see the words.")
                }
                Encryption.show(key.words)
            }
        }
    }
}
