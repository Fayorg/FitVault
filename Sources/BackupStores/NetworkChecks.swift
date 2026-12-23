import CryptoKit
import Darwin
import Foundation
import Network
import SystemConfiguration

public enum HostCheck: Sendable, Hashable {
    case reachable(local: Bool)
    case unreachable
    case notAllowed
}

public enum HostProbe {
    public static func check(host: String, port: Int, timeout: TimeInterval = 3) async -> HostCheck {
        guard let port = UInt16(exactly: port).flatMap(NWEndpoint.Port.init(rawValue:)), !host.isEmpty else {
            return .unreachable
        }
        let options = NWProtocolTCP.Options()
        options.connectionTimeout = max(1, Int(timeout.rounded(.up)))
        let connection = NWConnection(host: NWEndpoint.Host(host), port: port, using: NWParameters(tls: nil, tcp: options))
        let queue = DispatchQueue(label: "ch.eliebaier.fitvault.host-check")
        let once = Once<HostCheck>()
        let result = try? await withCheckedThrowingContinuation { (continuation: CheckedContinuation<HostCheck, any Error>) in
            once.set(continuation)
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    once.finish(.success(.reachable(local: isLocal(connection.currentPath))))
                case .waiting(.posix(.ECONNREFUSED)):
                    once.finish(.success(.unreachable))
                case .waiting:
                    if connection.currentPath?.unsatisfiedReason == .localNetworkDenied {
                        once.finish(.success(.notAllowed))
                    }
                case .failed, .cancelled:
                    once.finish(.success(.unreachable))
                default:
                    break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) {
                once.finish(.success(.unreachable))
            }
        }
        connection.stateUpdateHandler = nil
        connection.cancel()
        return result ?? .unreachable
    }

    static func isLocal(_ path: NWPath?) -> Bool {
        guard let path, !path.isExpensive, !path.isConstrained else {
            return false
        }
        return [.wifi, .wiredEthernet, .loopback].contains { path.usesInterfaceType($0) }
    }

    public static func ipv4(of host: String) async -> String? {
        try? await Blocking.run(timeout: 5) {
            var hints = addrinfo()
            hints.ai_family = AF_INET
            hints.ai_socktype = SOCK_STREAM
            var list: UnsafeMutablePointer<addrinfo>?
            guard getaddrinfo(host, nil, &hints, &list) == 0, let first = list else {
                throw BackupStoreError.unreachable(host)
            }
            defer { freeaddrinfo(list) }
            var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(first.pointee.ai_addr, first.pointee.ai_addrlen, &buffer, socklen_t(buffer.count), nil, 0, NI_NUMERICHOST) == 0 else {
                throw BackupStoreError.unreachable(host)
            }
            return String(decoding: buffer.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
        }
    }
}

public enum CurrentNetwork {
    public struct Router: Sendable, Hashable {
        public let address: String
        public let fingerprint: String
    }

    public static func metered() async -> Bool {
        let monitor = NWPathMonitor()
        defer { monitor.cancel() }
        let once = Once<Bool>()
        return (try? await withCheckedThrowingContinuation { continuation in
            once.set(continuation)
            monitor.pathUpdateHandler = { path in
                once.finish(.success(path.isExpensive || path.isConstrained))
            }
            monitor.start(queue: DispatchQueue(label: "ch.eliebaier.fitvault.metered"))
        }) ?? false
    }

    public static func routers() -> [Router] {
        guard let store = SCDynamicStoreCreate(nil, "FitVault" as CFString, nil, nil),
              let keys = SCDynamicStoreCopyKeyList(store, "State:/Network/Service/.*/IPv4" as CFString) as? [String]
        else {
            return []
        }
        let known = hardwareAddresses()
        var routers: [Router] = []
        for key in keys {
            guard let value = SCDynamicStoreCopyValue(store, key as CFString) as? [String: Any],
                  let interface = value["InterfaceName"] as? String, interface.hasPrefix("en"),
                  let address = value["Router"] as? String,
                  let hardware = known[address]
            else {
                continue
            }
            let router = Router(address: address, fingerprint: fingerprint(hardware))
            if !routers.contains(router) {
                routers.append(router)
            }
        }
        return routers
    }

    static func fingerprint(_ hardware: [UInt8]) -> String {
        String(FileDigest.hex(SHA256.hash(data: Data("fitvault network".utf8) + Data(hardware))).prefix(16))
    }

    static func hardwareAddresses() -> [String: [UInt8]] {
        var request: [Int32] = [CTL_NET, PF_ROUTE, 0, AF_INET, NET_RT_FLAGS, RTF_LLINFO]
        var size = 0
        guard sysctl(&request, UInt32(request.count), nil, &size, nil, 0) == 0, size > 0 else {
            return [:]
        }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&request, UInt32(request.count), &buffer, &size, nil, 0) == 0 else {
            return [:]
        }
        var result: [String: [UInt8]] = [:]
        buffer.withUnsafeBytes { bytes in
            var offset = 0
            while offset + MemoryLayout<rt_msghdr>.size <= size {
                let header = bytes.loadUnaligned(fromByteOffset: offset, as: rt_msghdr.self)
                let length = Int(header.rtm_msglen)
                guard length > 0, offset + length <= size else {
                    break
                }
                let address = offset + MemoryLayout<rt_msghdr>.size
                if address + MemoryLayout<sockaddr_in>.size <= offset + length {
                    let socket = bytes.loadUnaligned(fromByteOffset: address, as: sockaddr_in.self)
                    let link = address + max((Int(socket.sin_len) + 3) & ~3, 4)
                    if link + 8 <= offset + length {
                        let nameLength = Int(bytes[link + 5])
                        let hardwareLength = Int(bytes[link + 6])
                        let start = link + 8 + nameLength
                        if hardwareLength == 6, start + 6 <= offset + length {
                            let hardware = Array(bytes[start..<start + 6])
                            let number = UInt32(bigEndian: socket.sin_addr.s_addr)
                            let text = [24, 16, 8, 0].map { String(number >> UInt32($0) & 0xFF) }.joined(separator: ".")
                            if hardware != [UInt8](repeating: 0, count: 6) {
                                result[text] = hardware
                            }
                        }
                    }
                }
                offset += length
            }
        }
        return result
    }
}
