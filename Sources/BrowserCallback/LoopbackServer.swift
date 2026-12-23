import Foundation
import Network

public enum LoopbackError: Error, Sendable, Hashable {
    case timedOut
    case cancelled
    case noFreePort
}

public final class LoopbackServer: @unchecked Sendable {
    public typealias Accept = @Sendable (URLComponents) -> Result<String, any Error>?

    private let ports: [UInt16]
    private let title: String
    private let message: String
    private let accept: Accept
    private let queue = DispatchQueue(label: "ch.eliebaier.fitvault.browser-callback")
    private var listener: NWListener?
    private var readyContinuation: CheckedContinuation<UInt16, any Error>?
    private var valueContinuation: CheckedContinuation<String, any Error>?
    private var result: Result<String, any Error>?
    private var stopped = false

    public init(ports: [UInt16] = [], title: String, message: String = "You can close this tab and go back to FitVault.", accept: @escaping Accept) {
        self.ports = ports
        self.title = title
        self.message = message
        self.accept = accept
    }

    public func start() async throws -> UInt16 {
        guard !ports.isEmpty else {
            return try await listen(on: .any)
        }
        for port in ports {
            if let port = NWEndpoint.Port(rawValue: port), let started = try? await listen(on: port) {
                return started
            }
        }
        throw LoopbackError.noFreePort
    }

    private func listen(on port: NWEndpoint.Port) async throws -> UInt16 {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: port)
        parameters.acceptLocalOnly = true
        let listener = try NWListener(using: parameters)
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<UInt16, any Error>) in
            queue.async {
                self.listener = listener
                self.readyContinuation = continuation
                listener.stateUpdateHandler = { state in
                    self.stateChanged(state, port: listener.port?.rawValue)
                }
                listener.newConnectionHandler = { connection in
                    self.handle(connection)
                }
                listener.start(queue: self.queue)
            }
        }
    }

    private func stateChanged(_ state: NWListener.State, port: UInt16?) {
        switch state {
        case .ready:
            if let continuation = readyContinuation, let port {
                readyContinuation = nil
                continuation.resume(returning: port)
            }
        case .failed(let error), .waiting(let error):
            if let continuation = readyContinuation {
                readyContinuation = nil
                release()
                continuation.resume(throwing: error)
            } else {
                finish(.failure(error))
            }
        default:
            break
        }
    }

    private func release() {
        listener?.newConnectionHandler = nil
        listener?.stateUpdateHandler = nil
        listener?.cancel()
        listener = nil
    }

    private func handle(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, _, _ in
            guard let self else {
                connection.cancel()
                return
            }
            let answer = data.flatMap(Self.components(ofRequest:)).flatMap(self.accept)
            let body: String
            switch answer {
            case .success:
                body = Self.page(title: self.title, message: self.message)
            case .failure:
                body = Self.page(title: "Sign-in didn't work", message: "Go back to FitVault and try again.")
            case nil:
                body = Self.emptyPage
            }
            let response = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nCache-Control: no-store\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n" + body
            connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
            if let answer {
                self.finish(answer)
            }
        }
    }

    private func finish(_ value: Result<String, any Error>) {
        guard result == nil else {
            return
        }
        result = value
        if let continuation = valueContinuation {
            valueContinuation = nil
            continuation.resume(with: value)
        }
    }

    public func wait(timeout: TimeInterval) async throws -> String {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String, any Error>) in
                queue.async {
                    if let result = self.result {
                        continuation.resume(with: result)
                        return
                    }
                    self.valueContinuation = continuation
                    self.queue.asyncAfter(deadline: .now() + timeout) {
                        self.finish(.failure(LoopbackError.timedOut))
                    }
                }
            }
        } onCancel: {
            queue.async {
                self.finish(.failure(LoopbackError.cancelled))
            }
        }
    }

    public func stop() {
        queue.async {
            guard !self.stopped else {
                return
            }
            self.stopped = true
            self.release()
            self.finish(.failure(LoopbackError.cancelled))
        }
    }

    public static func components(ofRequest data: Data) -> URLComponents? {
        guard let text = String(data: data, encoding: .utf8),
              let line = text.components(separatedBy: "\r\n").first
        else {
            return nil
        }
        let parts = line.split(separator: " ")
        guard parts.count >= 2, parts[0] == "GET" else {
            return nil
        }
        return URLComponents(string: "http://127.0.0.1" + parts[1])
    }

    static func page(title: String, message: String) -> String {
        """
        <!doctype html><html><head><meta charset="utf-8"><title>FitVault</title></head>\
        <body style="font-family:-apple-system,sans-serif;margin:3em;color:#222">\
        <h1>\(title)</h1><p>\(message)</p></body></html>
        """
    }

    static let emptyPage = "<!doctype html><html><head><meta charset=\"utf-8\"><title>FitVault</title></head><body></body></html>"
}
