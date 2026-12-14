import FitVaultLive
import Foundation
import Observation

@MainActor
@Observable
final class WatchConnection {
    enum Status: Equatable {
        case off
        case unavailable
        case bluetoothOff
        case notAllowed
        case unsupported
        case searching
        case waiting
        case connecting
        case connected

        init(_ status: WatchStatus) {
            switch status {
            case .bluetoothOff: self = .bluetoothOff
            case .notAllowed: self = .notAllowed
            case .unsupported: self = .unsupported
            case .searching: self = .searching
            case .waiting: self = .waiting
            case .connecting: self = .connecting
            case .connected: self = .connected
            }
        }
    }

    struct Sensor: Identifiable, Equatable {
        let id: UUID
        let name: String
    }

    struct Configuration: Equatable {
        var identifier: String?
        var name: String?

        var arguments: [String] {
            var arguments: [String] = []
            if let identifier {
                arguments += ["--id", identifier]
            }
            if let name {
                arguments += ["--name", name]
            }
            return arguments
        }
    }

    static let staleAfter: TimeInterval = 10
    static let restartDelay: Duration = .seconds(5)

    private(set) var status: Status = .off
    private(set) var heartRate: Int?
    private(set) var sensors: [Sensor] = []

    @ObservationIgnored private var configuration: Configuration?
    @ObservationIgnored private var helper: Process?
    @ObservationIgnored private var helperInput: Pipe?
    @ObservationIgnored private var reader: Task<Void, Never>?
    @ObservationIgnored private var restart: Task<Void, Never>?
    @ObservationIgnored private var watchdog: Task<Void, Never>?
    @ObservationIgnored private var lastReadingAt: Date?

    var isConnected: Bool {
        status == .connected
    }

    static var helperURL: URL? {
        Bundle.main.url(forAuxiliaryExecutable: "fitvault-watch")
    }

    func configure(enabled: Bool, identifier: String?, name: String?) {
        let next = enabled ? Configuration(identifier: identifier, name: name) : nil
        guard next != configuration else {
            return
        }
        configuration = next
        stopHelper()
        sensors = []
        guard let next else {
            status = .off
            return
        }
        launch(next)
    }

    private func launch(_ configuration: Configuration) {
        guard let url = Self.helperURL else {
            status = .unavailable
            return
        }
        let process = Process()
        process.executableURL = url
        process.arguments = configuration.arguments
        let input = Pipe()
        let output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { [weak self] finished in
            let pid = finished.processIdentifier
            Task { @MainActor in
                self?.helperExited(pid)
            }
        }
        do {
            try process.run()
        } catch {
            status = .unavailable
            return
        }
        helper = process
        helperInput = input
        status = configuration.identifier == nil && configuration.name == nil ? .searching : .waiting
        let lines = output.fileHandleForReading.bytes.lines
        reader = Task { [weak self] in
            do {
                for try await line in lines {
                    guard let event = try? WatchEvent(line: line) else {
                        continue
                    }
                    self?.handle(event)
                }
            } catch {
                return
            }
        }
        startWatchdog()
    }

    private func stopHelper() {
        restart?.cancel()
        restart = nil
        reader?.cancel()
        reader = nil
        watchdog?.cancel()
        watchdog = nil
        if let helper, helper.isRunning {
            helper.terminate()
        }
        helper = nil
        helperInput = nil
        heartRate = nil
        lastReadingAt = nil
    }

    private func helperExited(_ pid: Int32) {
        guard pid == helper?.processIdentifier else {
            return
        }
        stopHelper()
        guard configuration != nil else {
            return
        }
        status = .waiting
        restart = Task { [weak self] in
            try? await Task.sleep(for: Self.restartDelay)
            guard !Task.isCancelled, let self, let configuration = self.configuration, self.helper == nil else {
                return
            }
            self.launch(configuration)
        }
    }

    private func handle(_ event: WatchEvent) {
        switch event {
        case .status(let next):
            status = Status(next)
            if next != .connected {
                heartRate = nil
            }
        case .sensor(let id, let name):
            if !sensors.contains(where: { $0.id == id }) {
                sensors.append(Sensor(id: id, name: name))
            }
        case .heartRate(let value):
            heartRate = value
            lastReadingAt = value == nil ? nil : Date()
        }
    }

    private func startWatchdog() {
        watchdog?.cancel()
        watchdog = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                self?.expireStaleReading()
            }
        }
    }

    private func expireStaleReading() {
        guard let lastReadingAt, Date().timeIntervalSince(lastReadingAt) > Self.staleAfter else {
            return
        }
        heartRate = nil
        self.lastReadingAt = nil
    }
}
