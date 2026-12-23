import Foundation
import Testing
@testable import BackupStores

final class Box<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) {
        self.value = value
    }

    var current: Value {
        lock.withLock { value }
    }

    @discardableResult
    func update<Result>(_ body: (inout Value) throws -> Result) rethrows -> Result {
        try lock.withLock { try body(&value) }
    }
}

struct Scratch {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("fv-stores-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    func file(_ name: String, _ data: Data) throws -> URL {
        let file = url.appendingPathComponent(name)
        try data.write(to: file)
        return file
    }

    func remove() {
        try? FileManager.default.removeItem(at: url)
    }
}

func bytes(_ count: Int, seed: UInt8 = 1) -> Data {
    var state = UInt32(seed) &+ 7
    return Data((0..<count).map { _ in
        state = state &* 1_664_525 &+ 1_013_904_223
        return UInt8(truncatingIfNeeded: state >> 16)
    })
}

func checkContract(_ store: any BackupStore, size: Int = 300_000) async throws {
    let scratch = try Scratch()
    defer { scratch.remove() }
    let folder = "FitVault/Test Mac"
    let path = folder + "/2026-12-23T090446Z.fitvault"

    #expect(try await store.list(folder).isEmpty)
    #expect(try await store.read(folder + "/keys.json") == nil)
    try await store.delete(folder + "/missing")

    let first = bytes(size)
    let sent = Box<Int64>(0)
    try await store.upload(scratch.file("first file (1).bin", first), to: path) { total in sent.update { $0 = max($0, total) } }
    #expect(sent.current == Int64(size))
    let items = try await store.list(folder)
    #expect(items.map(\.name) == ["2026-12-23T090446Z.fitvault"])
    #expect(items.first?.bytes == Int64(size))
    #expect(items.first?.isFolder == false)
    #expect(try await store.list("FitVault").contains { $0.name == "Test Mac" && $0.isFolder })

    let copy = scratch.url.appendingPathComponent("down load.bin")
    try await store.download(path, to: copy)
    #expect(try Data(contentsOf: copy) == first)

    let second = bytes(size / 2, seed: 9)
    try await store.upload(scratch.file("second.bin", second), to: path)
    #expect(try await store.list(folder).count == 1)
    #expect(try await store.read(path) == second)

    let odd = folder + "/files/a b & c+d %20 é's.zip"
    try await store.write(Data("odd".utf8), to: odd)
    #expect(try await store.read(odd) == Data("odd".utf8))
    #expect(try await store.list(folder + "/files").count == 1)
    #expect(Set(try await store.list(folder).map(\.name)) == ["2026-12-23T090446Z.fitvault", "files"])

    try await store.delete(odd)
    #expect(try await store.read(odd) == nil)
    try await store.delete(path)
    #expect(try await store.list(folder).filter { !$0.isFolder }.isEmpty)

    await #expect(throws: BackupStoreError.self) {
        _ = try await store.read("../outside")
    }
    await store.close()
}
