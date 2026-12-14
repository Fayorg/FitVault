import Foundation

public struct ConnectError: Error, LocalizedError, Sendable, Equatable {
    public let message: String

    public init(_ message: String) {
        self.message = message
    }

    public var errorDescription: String? {
        message
    }
}

struct JSONConfigFile {
    let url: URL
    let serversKey: String

    func text() -> String? {
        try? String(contentsOf: url, encoding: .utf8)
    }

    func object(lenient: Bool) throws -> [String: Any]? {
        guard let text = text() else {
            return nil
        }
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return [:]
        }
        if let object = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] {
            return object
        }
        if lenient, let object = (try? JSONSerialization.jsonObject(with: Data(JSONC.strip(text).utf8))) as? [String: Any] {
            return object
        }
        throw ConnectError("\(url.lastPathComponent) isn't plain JSON, so FitVault won't change it.")
    }

    func entry(_ name: String, lenient: Bool) throws -> [String: Any]? {
        guard let object = try object(lenient: lenient) else {
            return nil
        }
        return (object[serversKey] as? [String: Any])?[name] as? [String: Any]
    }

    func command(_ name: String, lenient: Bool) throws -> String? {
        try entry(name, lenient: lenient)?["command"] as? String
    }

    func proposal(setting name: String, command: String, includesType: Bool) throws -> Data? {
        var object = try self.object(lenient: false) ?? [:]
        var servers = object[serversKey] as? [String: Any] ?? [:]
        var entry = servers[name] as? [String: Any] ?? [:]
        entry["command"] = command
        if includesType {
            entry["type"] = "stdio"
        }
        servers[name] = entry
        object[serversKey] = servers
        return try changed(object)
    }

    func proposal(removing name: String) throws -> Data? {
        guard var object = try self.object(lenient: false), var servers = object[serversKey] as? [String: Any], servers[name] != nil else {
            return nil
        }
        servers[name] = nil
        object[serversKey] = servers
        return try changed(object)
    }

    func changed(_ object: [String: Any]) throws -> Data? {
        let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) + Data("\n".utf8)
        if let current = try? Data(contentsOf: url), current == data {
            return nil
        }
        return data
    }

    func write(_ data: Data, at date: Date) throws -> URL? {
        try ConfigWriter.write(data, to: url, at: date)
    }
}

enum ConfigWriter {
    static func write(_ data: Data, to url: URL, at date: Date) throws -> URL? {
        let manager = FileManager.default
        var backup: URL?
        var permissions: Any?
        let attributes = try? manager.attributesOfItem(atPath: url.path)
        if let attributes, (attributes[.size] as? Int ?? 0) == 0 {
            permissions = attributes[.posixPermissions]
        } else if let attributes {
            permissions = attributes[.posixPermissions]
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyyMMdd-HHmmss"
            var candidate = url.deletingLastPathComponent().appendingPathComponent("\(url.lastPathComponent).bak-fitvault-\(formatter.string(from: date))")
            var counter = 2
            while manager.fileExists(atPath: candidate.path) {
                candidate = url.deletingLastPathComponent().appendingPathComponent("\(url.lastPathComponent).bak-fitvault-\(formatter.string(from: date))-\(counter)")
                counter += 1
            }
            try manager.copyItem(at: url, to: candidate)
            backup = candidate
        } else {
            try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        try data.write(to: url, options: .atomic)
        if let permissions {
            try? manager.setAttributes([.posixPermissions: permissions], ofItemAtPath: url.path)
        }
        return backup
    }
}

enum JSONC {
    static func strip(_ text: String) -> String {
        var output: [Character] = []
        var characters = Array(text)
        var index = 0
        var inString = false
        while index < characters.count {
            let character = characters[index]
            let next = index + 1 < characters.count ? characters[index + 1] : nil
            if inString {
                output.append(character)
                if character == "\\", let next {
                    output.append(next)
                    index += 2
                    continue
                }
                if character == "\"" {
                    inString = false
                }
                index += 1
                continue
            }
            if character == "\"" {
                inString = true
                output.append(character)
                index += 1
            } else if character == "/", next == "/" {
                while index < characters.count, characters[index] != "\n" {
                    index += 1
                }
            } else if character == "/", next == "*" {
                index += 2
                while index < characters.count, !(characters[index] == "*" && index + 1 < characters.count && characters[index + 1] == "/") {
                    index += 1
                }
                index += 2
            } else {
                output.append(character)
                index += 1
            }
        }
        characters = output
        output = []
        inString = false
        for (position, character) in characters.enumerated() {
            if inString {
                output.append(character)
                if character == "\"" && !escaped(characters, position) {
                    inString = false
                }
                continue
            }
            if character == "\"" {
                inString = true
            }
            if character == "," {
                var lookahead = position + 1
                while lookahead < characters.count, characters[lookahead].isWhitespace {
                    lookahead += 1
                }
                if lookahead < characters.count, characters[lookahead] == "}" || characters[lookahead] == "]" {
                    continue
                }
            }
            output.append(character)
        }
        return String(output)
    }

    static func escaped(_ characters: [Character], _ position: Int) -> Bool {
        var count = 0
        var index = position - 1
        while index >= 0, characters[index] == "\\" {
            count += 1
            index -= 1
        }
        return count % 2 == 1
    }
}

enum TOMLServers {
    static func command(_ name: String, in text: String) -> String? {
        var inTable = false
        var inServers = false
        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") {
                continue
            }
            if line.hasPrefix("[") {
                let header = tableName(line)
                inTable = header == ["mcp_servers", name]
                inServers = header == ["mcp_servers"]
                continue
            }
            guard inTable || inServers, let equals = line.firstIndex(of: "=") else {
                continue
            }
            let key = splitKey(String(line[..<equals]))
            let value = line[line.index(after: equals)...].drop { $0 == " " || $0 == "\t" }
            if inTable, key == ["command"] {
                return string(value)
            }
            if inServers, key == [name, "command"] {
                return string(value)
            }
            if inServers, key == [name], value.first == "{" {
                return assignment("command", in: String(value.dropFirst()))
            }
        }
        return nil
    }

    static func tableName(_ line: String) -> [String]? {
        guard line.hasPrefix("["), !line.hasPrefix("[[") else {
            return nil
        }
        var body = line.dropFirst()
        guard let end = body.lastIndex(of: "]") else {
            return nil
        }
        body = body[..<end]
        return splitKey(String(body))
    }

    static func splitKey(_ key: String) -> [String] {
        var parts: [String] = []
        var current = ""
        var quote: Character?
        for character in key {
            if let open = quote {
                if character == open {
                    quote = nil
                } else {
                    current.append(character)
                }
            } else if character == "\"" || character == "'" {
                quote = character
            } else if character == "." {
                parts.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
            } else {
                current.append(character)
            }
        }
        parts.append(current.trimmingCharacters(in: .whitespaces))
        return parts
    }

    static func assignment(_ key: String, in text: String) -> String? {
        var remainder = Substring(text)
        while let range = remainder.range(of: key) {
            let before = remainder[..<range.lowerBound].last
            var after = remainder[range.upperBound...].drop { $0 == " " || $0 == "\t" }
            remainder = remainder[range.upperBound...]
            guard before == nil || before == " " || before == "{" || before == "," || before == "\t", after.first == "=" else {
                continue
            }
            after = after.dropFirst().drop { $0 == " " || $0 == "\t" }
            return string(after)
        }
        return nil
    }

    static func string(_ text: Substring) -> String? {
        guard let open = text.first, open == "\"" || open == "'" else {
            return nil
        }
        var result = ""
        var index = text.index(after: text.startIndex)
        while index < text.endIndex {
            let character = text[index]
            if character == open {
                return result
            }
            if open == "\"", character == "\\" {
                index = text.index(after: index)
                guard index < text.endIndex else {
                    return nil
                }
                switch text[index] {
                case "n": result.append("\n")
                case "t": result.append("\t")
                case "r": result.append("\r")
                case "b": result.append("\u{8}")
                case "f": result.append("\u{c}")
                case "u", "U":
                    let length = text[index] == "u" ? 4 : 8
                    let start = text.index(after: index)
                    guard let end = text.index(start, offsetBy: length, limitedBy: text.endIndex),
                          let scalar = UInt32(text[start..<end], radix: 16).flatMap(Unicode.Scalar.init)
                    else {
                        return nil
                    }
                    result.unicodeScalars.append(scalar)
                    index = text.index(before: end)
                default: result.append(text[index])
                }
            } else {
                result.append(character)
            }
            index = text.index(after: index)
        }
        return nil
    }

    static func table(_ name: String, command: String) -> String {
        "[mcp_servers.\(name)]\ncommand = \(quoted(command))\n"
    }

    static func quoted(_ text: String) -> String {
        var result = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\\": result += "\\\\"
            case "\"": result += "\\\""
            case "\n": result += "\\n"
            case "\t": result += "\\t"
            case "\r": result += "\\r"
            default:
                if scalar.value < 0x20 || scalar.value == 0x7F {
                    result += String(format: "\\u%04X", scalar.value)
                } else {
                    result.unicodeScalars.append(scalar)
                }
            }
        }
        return result + "\""
    }
}
