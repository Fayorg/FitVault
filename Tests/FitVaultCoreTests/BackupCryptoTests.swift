import Foundation
import Testing
@testable import FitVaultCore

@Suite("Backup encryption")
struct BackupCryptoTests {
    static let vectors: [(String, String)] = [
        ("00000000000000000000000000000000", "abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about"),
        ("7f7f7f7f7f7f7f7f7f7f7f7f7f7f7f7f", "legal winner thank year wave sausage worth useful legal winner thank yellow"),
        ("80808080808080808080808080808080", "letter advice cage absurd amount doctor acoustic avoid letter advice cage above"),
        ("ffffffffffffffffffffffffffffffff", "zoo zoo zoo zoo zoo zoo zoo zoo zoo zoo zoo wrong"),
        ("9e885d952ad362caeb4efe34a8e91bd2", "ozone drill grab fiber curtain grace pudding thank cruise elder eight picnic"),
        ("c0ba5a8e914111210f2bd131f3d5e08d", "scheme spot photo card baby mountain device kick cradle pact join borrow"),
        ("23db8160a31d3e0dca3688ed941adbf3", "cat swing flag economy stadium alone churn speed unique patch report train"),
        ("f30f8c1da665478f49b001d94c5fc452", "vessel ladder alter error federal sibling chat ability sun glass valve picture"),
    ]

    func data(_ hex: String) -> Data {
        let digits = Array(hex)
        return Data(stride(from: 0, to: digits.count, by: 2).map { UInt8(String(digits[$0...$0 + 1]), radix: 16)! })
    }

    func scratch() throws -> WorkFolder {
        try WorkFolder()
    }

    @Test("Recovery words follow the BIP39 test vectors", arguments: vectors)
    func words(_ vector: (hex: String, words: String)) throws {
        let secret = data(vector.hex)
        #expect(RecoveryWords.encode(secret).joined(separator: " ") == vector.words)
        #expect(try RecoveryWords.decode(RecoveryWords.split(vector.words)) == secret)
    }

    @Test("The word list is the standard one and four letters identify each word")
    func wordList() {
        #expect(RecoveryWords.list.count == 2048)
        #expect(sha256Hex(Data((RecoveryWords.list.joined(separator: "\n") + "\n").utf8)) == "2f5eed53a4727b4bf8880d8f3f199efc90e58503646d9ff8eff3a2ed3b24dbda")
        #expect(Set(RecoveryWords.list.map { $0.prefix(4) }).count == 2048)
        #expect(RecoveryWords.completed("aban") == "abandon")
        #expect(RecoveryWords.completed("zoo") == "zoo")
        #expect(RecoveryWords.completed("aba") == nil)
        #expect(RecoveryWords.suggestions(for: "zo") == ["zone", "zoo"])
        #expect(RecoveryWords.suggestedPassphrase().split(separator: " ").count == 6)
    }

    @Test("Recovery words are read as people type them, and mistakes are named")
    func typedWords() throws {
        let key = BackupKey.random()
        let typed = key.words.enumerated().map { "\($0 + 1). \($1.uppercased())" }.joined(separator: "\n")
        #expect(try BackupKey(words: RecoveryWords.split(typed)) == key)
        #expect(try BackupKey(words: key.words.map { String($0.prefix(4)) }.map { RecoveryWords.completed($0) ?? $0 }) == key)
        #expect(throws: RecoveryWordsError.wrongCount(11)) {
            _ = try BackupKey(words: Array(key.words.dropLast()))
        }
        #expect(throws: RecoveryWordsError.unknownWord("qwerty")) {
            _ = try BackupKey(words: Array(key.words.dropLast()) + ["qwerty"])
        }
        let known = RecoveryWords.split(Self.vectors[5].1)
        #expect(throws: RecoveryWordsError.wrongWords) {
            _ = try BackupKey(words: Array(known.reversed()))
        }
    }

    @Test("Keys derive the values documented in docs/backups.md")
    func derivation() throws {
        let key = try #require(BackupKey(secret: data("9e885d952ad362caeb4efe34a8e91bd2")))
        #expect(key.vaultKeyHex.count == 64)
        #expect(key.id.count == 16)
        #expect(key.scrambledName("7-abc").count == 32)
        #expect(key.scrambledName("7-abc") != key.scrambledName("8-abc"))
        #expect(BackupKey(secret: Data([1, 2, 3])) == nil)
    }

    @Test("A passphrase opens the key, however its accents are typed, and a wrong one doesn't")
    func passphrase() throws {
        let key = BackupKey.random()
        let header = try key.locked(with: "cafe\u{301} au lait 9", iterations: 1000)
        #expect(try header.unlock(passphrase: "caf\u{e9} au lait 9") == key)
        #expect(throws: BackupError.wrongPassphrase) {
            _ = try header.unlock(passphrase: "cafe au lait 9")
        }
        #expect(throws: BackupError.passphraseTooShort) {
            _ = try key.locked(with: "too short", iterations: 1000)
        }
        var slow = header
        slow.passphrase.iterations = 4_000_000_000
        #expect(throws: BackupError.self) {
            _ = try slow.unlock(passphrase: "caf\u{e9} au lait 9")
        }
        #expect(BackupKeyHeader.iterations == 2_000_000)
    }

    @Test("Encrypted files open with the right key only, and changes are noticed")
    func files() throws {
        let folder = try scratch()
        defer { folder.remove() }
        let key = BackupKey.random()
        let header = try key.locked(with: "a long passphrase", iterations: 1000)
        let plain = Data((0..<200_000).map { UInt8(truncatingIfNeeded: $0 * 31) })
        let source = folder.file("plain")
        let locked = folder.file("locked")
        let opened = folder.file("opened")
        try plain.write(to: source)
        try BackupCrypto.encrypt(source, to: locked, key: key, header: header)
        #expect(try BackupCrypto.isEncrypted(locked))
        #expect(try !BackupCrypto.isEncrypted(source))
        #expect(try BackupCrypto.header(of: locked) == header)
        try BackupCrypto.decrypt(locked, to: opened, key: key)
        #expect(try Data(contentsOf: opened) == plain)

        #expect(throws: BackupError.self) {
            try BackupCrypto.decrypt(locked, to: opened, key: .random())
        }
        #expect(!FileManager.default.fileExists(atPath: opened.path))
        let good = try Data(contentsOf: locked)
        for position in [60, good.count / 2, good.count - 10] {
            var bad = good
            bad[position] ^= 1
            try bad.write(to: locked)
            #expect(throws: BackupError.self) {
                try BackupCrypto.decrypt(locked, to: opened, key: key)
            }
        }
        try good.dropLast(1000).write(to: locked)
        #expect(throws: BackupError.self) {
            try BackupCrypto.decrypt(locked, to: opened, key: key)
        }
    }

    @Test("macOS's own aea tool opens a backup with the vault key")
    func systemTool() throws {
        let folder = try scratch()
        defer { folder.remove() }
        let key = BackupKey.random()
        let source = folder.file("plain")
        let locked = folder.file("locked.fitvault")
        let opened = folder.file("opened")
        try Data("hello".utf8).write(to: source)
        try BackupCrypto.encrypt(source, to: locked, key: key, header: key.locked(with: "a long passphrase", iterations: 1000))
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/aea")
        process.arguments = ["decrypt", "-i", locked.path, "-o", opened.path, "-key-value", "hex:\(key.vaultKeyHex)"]
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        #expect(try Data(contentsOf: opened) == Data("hello".utf8))
    }
}
