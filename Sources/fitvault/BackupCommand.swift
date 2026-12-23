import ArgumentParser
import FitVaultCore
import Foundation

enum BackupText {
    static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    static func date(_ date: Date) -> String {
        date.formatted(date: .abbreviated, time: .shortened)
    }

    static func encryption(_ encrypted: Bool) -> String {
        encrypted ? "encrypted" : "not encrypted"
    }
}

struct BackupCommand: AsyncParsableCommand {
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
            let vault = options.vault
            let places = BackupPlaces(vault: vault)
            let chosen = try to.map { try places.find($0).id }
            let runner = BackupRunner(vault: vault, database: try vault.openDatabase())
            let report = try await runner.run(chosen.isEmpty ? nil : chosen)
            for outcome in report.outcomes {
                print("\(outcome.place.name): \(outcome.name) (\(BackupText.size(outcome.bytes))), activity files copied: \(outcome.uploadedFiles), old backups removed: \(outcome.removed)")
                if outcome.checked {
                    print("  Checked: downloaded and opened again without problems.")
                }
                if outcome.heldBack {
                    print("  This backup holds far less data than the one before. Older backups are kept until you run 'fitvault backup test --accept-smaller'.")
                }
            }
            let names = Dictionary(uniqueKeysWithValues: try vault.loadSettings().backupPlaces.map { ($0.id, $0.name) })
            for (id, problem) in report.problems.sorted(by: { $0.key < $1.key }) {
                Console.error("\(names[id] ?? id): \(problem.message)")
            }
            if !report.problems.isEmpty {
                throw ExitCode(1)
            }
        }
    }

    struct List: AsyncParsableCommand {
        static let configuration = CommandConfiguration(commandName: "list", abstract: "List the backups in a place.")

        @OptionGroup var options: VaultOptions

        @Option(help: "Place to look in (name or id). Default: This Mac.")
        var from: String = BackupPlace.thisMacID

        func run() async throws {
            let places = BackupPlaces(vault: options.vault)
            let place = try places.find(from)
            let backups = try await places.backups(in: place)
            if backups.isEmpty {
                print("No backups in \(place.name) yet.")
            }
            for backup in backups {
                let source = backup.mac.map { "  from \($0)" } ?? ""
                print("\(BackupText.date(backup.date))  \(BackupText.size(backup.bytes))  \(BackupText.encryption(backup.isEncrypted))  \(backup.name)\(source)")
            }
        }
    }

    struct Places: AsyncParsableCommand {
        static let configuration = CommandConfiguration(commandName: "places", abstract: "Show where backups go and how each place is doing.")

        @OptionGroup var options: VaultOptions

        func run() async throws {
            let vault = options.vault
            let state = BackupState.load(vault.paths)
            for place in try vault.loadSettings().backupPlaces {
                let current = state[place.id]
                let last = current.lastSuccessAt.map { "last backup \(BackupText.date($0))" } ?? "no backup yet"
                let kind = place.kind == .thisMac ? "" : "\(place.kind.title), "
                print("\(place.name) (\(place.id)): \(kind)\(place.schedule.title.lowercased()), \(BackupText.encryption(place.encrypted)), \(last)")
                if let problem = current.problem {
                    print("  \(problem.message)")
                }
            }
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
            let vault = options.vault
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
            let places = BackupPlaces(vault: options.vault)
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
            let vault = options.vault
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
            let vault = options.vault
            if !noEncryption, try vault.loadSettings().backupEncryption == nil {
                throw ValidationError("Turn on encryption first with 'fitvault backup encryption on', or add --no-encryption.")
            }
            var url = URL(fileURLWithPath: (file as NSString).expandingTildeInPath)
            if url.pathExtension != "fitvault" {
                url.appendPathExtension("fitvault")
            }
            try await BackupRunner(vault: vault, database: try vault.openDatabase()).saveCopy(to: url, encrypted: !noEncryption)
            print("Saved \(url.path) (\(BackupText.encryption(!noEncryption))).")
        }
    }

    struct Folder: AsyncParsableCommand {
        static let configuration = CommandConfiguration(commandName: "folder", abstract: "Show or change the backup folder ('default' removes it). Backups on this Mac are always kept too.")

        @OptionGroup var options: VaultOptions

        @Argument(help: "New backup folder, e.g. an iCloud Drive or external disk folder.")
        var path: String?

        func run() async throws {
            let vault = options.vault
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
        static let configuration = CommandConfiguration(
            commandName: "encryption",
            abstract: "Set up encryption for backups.",
            subcommands: [Status.self, On.self, ChangePassphrase.self, Words.self],
            defaultSubcommand: Status.self
        )

        static func newPassphrase() throws -> String {
            guard let first = Console.secret("New passphrase (at least \(BackupError.minimumPassphrase) characters): "), first.count >= BackupError.minimumPassphrase else {
                throw BackupError.passphraseTooShort
            }
            guard Console.secret("Again: ") == first else {
                throw ValidationError("The two passphrases are different.")
            }
            return first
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
                let settings = try options.vault.loadSettings()
                guard settings.backupEncryption != nil else {
                    print("Encryption isn't set up. Run 'fitvault backup encryption on'.")
                    return
                }
                print("Encryption is set up.")
                for place in settings.backupPlaces {
                    print("\(place.name): \(BackupText.encryption(place.encrypted))")
                }
            }
        }

        struct On: AsyncParsableCommand {
            static let configuration = CommandConfiguration(commandName: "on", abstract: "Choose a passphrase and get 12 recovery words.")

            @OptionGroup var options: VaultOptions

            @Flag(name: .customLong("new-words"), help: "Start over with new words. Older backups still need the old ones.")
            var newWords = false

            func run() async throws {
                let vault = options.vault
                if try vault.loadSettings().backupEncryption != nil, !newWords {
                    throw ValidationError("Encryption is already set up. Use change-passphrase, or --new-words to start over.")
                }
                guard Console.isInteractive else {
                    throw ValidationError("Run this in a terminal, so you can save the recovery words.")
                }
                let passphrase = try Encryption.newPassphrase()
                let key = BackupKey.random()
                let words = key.words
                print("\nYour 12 recovery words. Write them down in order, or put them in a password manager:\n")
                Encryption.show(words)
                print("\nThey open your backups if you forget the passphrase. If you lose both, nobody can open these backups, not even FitVault.")
                print("They belong to FitVault and aren't a crypto wallet. Never type them into a website.\n")
                for index in Array(words.indices.shuffled().prefix(2)).sorted() {
                    guard RecoveryWords.completed(Console.prompt("Word \(index + 1): ") ?? "") == words[index] else {
                        throw ValidationError("That isn't word \(index + 1). Encryption wasn't turned on.")
                    }
                }
                try BackupEncryption(vault: vault).turnOn(key, passphrase: passphrase)
                print("Encryption is set up. New places are encrypted unless you add --no-encryption.")
            }
        }

        struct ChangePassphrase: AsyncParsableCommand {
            static let configuration = CommandConfiguration(commandName: "change-passphrase", abstract: "Choose a new passphrase. The recovery words stay the same.")

            @OptionGroup var options: VaultOptions

            func run() async throws {
                let encryption = BackupEncryption(vault: options.vault)
                _ = try encryption.currentKey()
                try encryption.changePassphrase(Encryption.newPassphrase())
                print("Passphrase changed. It opens older backups in a place too, once the next backup there is done. Someone who has an old backup file and knows the old passphrase can still open that file.")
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
                let key = try BackupEncryption(vault: options.vault).currentKey()
                guard Console.isInteractive else {
                    throw ValidationError("Run this in a terminal to see the words.")
                }
                Encryption.show(key.words)
            }
        }
    }
}
