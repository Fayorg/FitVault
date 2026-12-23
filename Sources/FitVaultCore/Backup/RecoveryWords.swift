import CryptoKit
import Foundation

public enum RecoveryWordsError: Error, LocalizedError, Sendable, Hashable {
    case wrongCount(Int)
    case unknownWord(String)
    case wrongWords

    public var errorDescription: String? {
        switch self {
        case .wrongCount(let count):
            return "Enter all 12 recovery words. You entered \(count)."
        case .unknownWord(let word):
            return "\"\(word)\" isn't one of the possible words. Check its spelling."
        case .wrongWords:
            return "These words don't belong together. Check their spelling and order."
        }
    }
}

public enum RecoveryWords {
    public static let count = 12
    public static let list = RecoveryWordList.words
    private static let positions = Dictionary(uniqueKeysWithValues: list.enumerated().map { ($1, $0) })

    public static func encode(_ secret: Data) -> [String] {
        let bytes = [UInt8](secret) + [UInt8](SHA256.hash(data: secret))
        let total = secret.count * 8 * 33 / 32 / 11
        return (0..<total).map { index in
            let position = (index * 11..<index * 11 + 11).reduce(0) { value, bit in
                value << 1 | Int(bytes[bit / 8] >> UInt8(7 - bit % 8) & 1)
            }
            return list[position]
        }
    }

    public static func split(_ text: String) -> [String] {
        text.lowercased().split { !$0.isLetter }.map(String.init)
    }

    public static func decode(_ words: [String]) throws -> Data {
        guard words.count == count else {
            throw RecoveryWordsError.wrongCount(words.count)
        }
        var bits: [Bool] = []
        for word in words {
            guard let position = position(of: word) else {
                throw RecoveryWordsError.unknownWord(word)
            }
            bits += (0..<11).map { position >> (10 - $0) & 1 == 1 }
        }
        let secret = Data((0..<16).map { byte in
            (0..<8).reduce(UInt8(0)) { $0 << 1 | (bits[byte * 8 + $1] ? 1 : 0) }
        })
        guard encode(secret) == words.compactMap({ completed($0) }) else {
            throw RecoveryWordsError.wrongWords
        }
        return secret
    }

    static func position(of word: String) -> Int? {
        completed(word).flatMap { positions[$0] }
    }

    public static func completed(_ word: String) -> String? {
        let word = word.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if positions[word] != nil {
            return word
        }
        guard word.count >= 4 else {
            return nil
        }
        let matches = list.filter { $0.hasPrefix(word) }
        return matches.count == 1 ? matches[0] : nil
    }

    public static func suggestions(for text: String, limit: Int = 4) -> [String] {
        let text = text.lowercased()
        guard !text.isEmpty else {
            return []
        }
        return Array(list.lazy.filter { $0.hasPrefix(text) }.prefix(limit))
    }

    public static func suggestedPassphrase() -> String {
        var generator = SystemRandomNumberGenerator()
        return (0..<6).map { _ in list[Int.random(in: 0..<list.count, using: &generator)] }.joined(separator: " ")
    }
}
