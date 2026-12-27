import Foundation
import Testing
@testable import BackupStores

@Suite("Upload progress")
struct UploadProgressTests {
    @Test("An accepted upload ends at its full size, even when macOS never reports what was sent")
    func accepted() async throws {
        #expect(try await progress(of: .data(bytes(3000)), status: 201) == [3000])
        let scratch = try Scratch()
        defer { scratch.remove() }
        #expect(try await progress(of: .file(scratch.file("a", bytes(3000))), status: 201) == [3000])
    }

    @Test("A refused upload doesn't count as sent")
    func refused() async throws {
        #expect(try await progress(of: .data(bytes(3000)), status: 507) == [])
    }

    @Test("Reports that arrive late are ignored")
    func late() {
        let reported = Box<[Int64]>([])
        let watcher = TransferWatcher(upload: { total in reported.update { $0.append(total) } })
        for total: Int64 in [1000, 3000, 2000, 3000] {
            watcher.report(sent: total)
        }
        #expect(reported.current == [1000, 3000])
    }

    func progress(of body: HTTPBody, status: Int) async throws -> [Int64] {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SilentServer.self]
        var request = URLRequest(url: try #require(URL(string: "http://localhost/\(status)")))
        request.httpMethod = "PUT"
        let reported = Box<[Int64]>([])
        let reply = try await URLSessionTransfer(session: URLSession(configuration: configuration)).send(request, body: body) { total in
            reported.update { $0.append(total) }
        }
        #expect(reply.status == status)
        return reported.current
    }
}

final class SilentServer: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let url = request.url, let status = Int(url.lastPathComponent),
              let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
