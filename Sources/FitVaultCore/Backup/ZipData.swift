import Compression
import Foundation
import zlib

enum ZipData {
    static let tooLarge = BackupError.damaged("it's too large to open here")
    static let broken = BackupError.damaged("its contents can't be unpacked")

    static func checksum(_ data: Data) -> UInt32 {
        data.withUnsafeBytes { bytes in
            var value = crc32(0, nil, 0)
            var offset = 0
            while offset < bytes.count {
                let count = min(bytes.count - offset, 1 << 30)
                value = crc32(value, bytes.baseAddress!.assumingMemoryBound(to: UInt8.self) + offset, uInt(count))
                offset += count
            }
            return UInt32(value)
        }
    }

    static func deflate(_ data: Data) -> Data? {
        guard data.count > 64 else {
            return nil
        }
        var output = Data(count: data.count)
        let size = output.withUnsafeMutableBytes { target in
            data.withUnsafeBytes { source in
                compression_encode_buffer(target.baseAddress!.assumingMemoryBound(to: UInt8.self), target.count, source.baseAddress!.assumingMemoryBound(to: UInt8.self), source.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard size > 0, size < data.count else {
            return nil
        }
        output.count = size
        return output
    }

    static func inflate(_ data: Data, size: Int) throws -> Data {
        guard size > 0 else {
            return Data()
        }
        var output = Data(count: size + 1)
        let count = output.withUnsafeMutableBytes { target in
            data.withUnsafeBytes { source in
                guard let start = source.baseAddress else {
                    return 0
                }
                return compression_decode_buffer(target.baseAddress!.assumingMemoryBound(to: UInt8.self), target.count, start.assumingMemoryBound(to: UInt8.self), source.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard count == size else {
            throw broken
        }
        output.count = size
        return output
    }
}

struct ZipWriter {
    private struct Entry {
        let name: Data
        let method: UInt16
        let checksum: UInt32
        let packed: UInt32
        let size: UInt32
        let offset: UInt32
    }

    static let date: UInt32 = 0x0021_0000

    private let write: (Data) throws -> Void
    private var entries: [Entry] = []
    private var offset: UInt64 = 0

    init(write: @escaping (Data) throws -> Void) {
        self.write = write
    }

    private mutating func put(_ data: Data) throws {
        try write(data)
        offset += UInt64(data.count)
    }

    mutating func add(_ name: String, _ data: Data) throws {
        let packed = ZipData.deflate(data)
        let body = packed ?? data
        guard let size = UInt32(exactly: data.count), let packedSize = UInt32(exactly: body.count), let start = UInt32(exactly: offset), entries.count < Int(UInt16.max) - 1 else {
            throw ZipData.tooLarge
        }
        let entry = Entry(name: Data(name.utf8), method: packed == nil ? 0 : 8, checksum: ZipData.checksum(data), packed: packedSize, size: size, offset: start)
        entries.append(entry)
        var header = Data()
        header.append(little: UInt32(0x0403_4B50))
        header.append(common(entry))
        try put(header + entry.name)
        try put(body)
    }

    private func common(_ entry: Entry) -> Data {
        var fields = Data()
        fields.append(little: UInt16(20))
        fields.append(little: UInt16(0x0800))
        fields.append(little: entry.method)
        fields.append(little: Self.date)
        fields.append(little: entry.checksum)
        fields.append(little: entry.packed)
        fields.append(little: entry.size)
        fields.append(little: UInt16(entry.name.count))
        fields.append(little: UInt16(0))
        return fields
    }

    mutating func finish() throws {
        guard let start = UInt32(exactly: offset) else {
            throw ZipData.tooLarge
        }
        var directory = Data()
        for entry in entries {
            directory.append(little: UInt32(0x0201_4B50))
            directory.append(little: UInt16(0x0314))
            directory.append(common(entry))
            directory.append(little: UInt16(0))
            directory.append(little: UInt16(0))
            directory.append(little: UInt16(0))
            directory.append(little: UInt32(0o100600) << 16)
            directory.append(little: entry.offset)
            directory.append(entry.name)
        }
        let size = UInt32(directory.count)
        directory.append(little: UInt32(0x0605_4B50))
        directory.append(little: UInt32(0))
        directory.append(little: UInt16(entries.count))
        directory.append(little: UInt16(entries.count))
        directory.append(little: size)
        directory.append(little: start)
        directory.append(little: UInt16(0))
        try put(directory)
    }
}

struct ZipReader: Sendable {
    private struct Entry {
        let method: UInt16
        let checksum: UInt32
        let packed: Int
        let size: Int
        let offset: Int
    }

    private let data: Data
    private let entries: [String: Entry]

    var names: [String] {
        entries.keys.sorted()
    }

    init(_ data: Data) throws {
        let data = data.startIndex == 0 ? data : Data(data)
        self.data = data
        let lowest = max(0, data.count - 22 - Int(UInt16.max))
        guard data.count >= 22, let end = stride(from: data.count - 22, through: lowest, by: -1).first(where: { data.little32($0) == 0x0605_4B50 }) else {
            throw ZipData.broken
        }
        let count = Int(data.little16(end + 10))
        var position = Int(data.little32(end + 16))
        guard count < Int(UInt16.max), position != Int(UInt32.max) else {
            throw ZipData.tooLarge
        }
        var found: [String: Entry] = [:]
        for _ in 0..<count {
            guard position + 46 <= end, data.little32(position) == 0x0201_4B50 else {
                throw ZipData.broken
            }
            let nameLength = Int(data.little16(position + 28))
            let next = position + 46 + nameLength + Int(data.little16(position + 30)) + Int(data.little16(position + 32))
            guard next <= end else {
                throw ZipData.broken
            }
            let name = String(decoding: data[(position + 46)..<(position + 46 + nameLength)], as: UTF8.self)
            found[name] = Entry(
                method: data.little16(position + 10),
                checksum: data.little32(position + 16),
                packed: Int(data.little32(position + 20)),
                size: Int(data.little32(position + 24)),
                offset: Int(data.little32(position + 42))
            )
            position = next
        }
        entries = found
    }

    func contents(_ name: String) throws -> Data? {
        guard let entry = entries[name] else {
            return nil
        }
        guard entry.offset + 30 <= data.count, data.little32(entry.offset) == 0x0403_4B50 else {
            throw ZipData.broken
        }
        let start = entry.offset + 30 + Int(data.little16(entry.offset + 26)) + Int(data.little16(entry.offset + 28))
        guard start + entry.packed <= data.count else {
            throw ZipData.broken
        }
        let body = Data(data[start..<(start + entry.packed)])
        let result: Data
        switch entry.method {
        case 0: result = body
        case 8: result = try ZipData.inflate(body, size: entry.size)
        default: throw ZipData.broken
        }
        guard result.count == entry.size, ZipData.checksum(result) == entry.checksum else {
            throw ZipData.broken
        }
        return result
    }
}

private extension Data {
    mutating func append(little value: some FixedWidthInteger) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }

    func little16(_ offset: Int) -> UInt16 {
        withUnsafeBytes { UInt16(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt16.self)) }
    }

    func little32(_ offset: Int) -> UInt32 {
        withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) }
    }
}
