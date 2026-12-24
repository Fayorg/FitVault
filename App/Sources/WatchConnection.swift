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
        case holding
        case pausing
        case sampling

        init(_ status: WatchStatus) {
            switch status {
            case .bluetoothOff: self = .bluetoothOff
            case .notAllowed: self = .notAllowed
            case .unsupported: self = .unsupported
            case .searching: self = .searching
            case .waiting: self = .waiting
            case .connecting: self = .connecting
            case .connected: self = .connected
            case .holding: self = .holding
            case .pausing: self = .pausing
            case .sampling: self = .sampling
            }
        }
    }

    struct Sensor: Identifiable, Equatable {
        let id: UUID
        let name: String
    }

    static let broadcastStaleAfter: TimeInterval = 10
    static let restartDelay: Duration = .seconds(5)

    private(set) var status: Status = .off
    private(set) var heartRate: Int?
    private(set) var readings: [WatchMetric: Int] = [:]
    private(set) var pairing: WatchPairing?
    private(set) var source: WatchSource?
    private(set) var sensors: [Sensor] = []

    @ObservationIgnored private var options: WatchOptions?
    @ObservationIgnored private var helper: Process?
    @ObservationIgnored private var helperInput: Pipe?
    @ObservationIgnored private var reader: Task<Void, Never>?
    @ObservationIgnored private var restart: Task<Void, Never>?
    @ObservationIgnored private var watchdog: Task<Void, Never>?
    @ObservationIgnored private var heartRateAt: Date?
    @ObservationIgnored private var readingsAt: Date?

    var schedule: WatchSchedule {
        options?.schedule ?? .standard
    }

    var isLive: Bool {
        status == .connected || status == .holding
    }

    var hasReadings: Bool {
        isLive || status == .sampling || status == .pausing
    }

    var showsHeartRate: Bool {
        isLive || (hasReadings && heartRate != nil)
    }

    static var helperURL: URL? {
        Bundle.main.url(forAuxiliaryExecutable: "fitvault-watch")
    }

    func configure(_ next: WatchOptions?) {
        guard next != options else {
            return
        }
        options = next
        stopHelper()
        sensors = []
        pairing = nil
        guard let next else {
            status = .off
            return
        }
        launch(next)
    }

    func retryPairing() {
        guard let options, options.pairing else {
            return
        }
        stopHelper()
        pairing = nil
        launch(options)
    }

    func suspend() {
        guard options != nil else {
            return
        }
        stopHelper()
        status = .waiting
    }

    func resume() {
        guard let options, helper == nil else {
            return
        }
        restart?.cancel()
        restart = nil
        launch(options)
    }

    private func launch(_ options: WatchOptions) {
        guard let url = Self.helperURL else {
            status = .unavailable
            return
        }
        let process = Process()
        process.executableURL = url
        process.arguments = options.arguments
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
        status = options.identifier == nil && options.name == nil ? .searching : .waiting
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
        clearReadings()
    }

    private func helperExited(_ pid: Int32) {
        guard pid == helper?.processIdentifier else {
            return
        }
        stopHelper()
        guard options != nil else {
            return
        }
        status = .waiting
        restart = Task { [weak self] in
            try? await Task.sleep(for: Self.restartDelay)
            guard !Task.isCancelled, let self, let options = self.options, self.helper == nil else {
                return
            }
            self.launch(options)
        }
    }

    private func handle(_ event: WatchEvent) {
        switch event {
        case .status(let next):
            status = Status(next)
            if !hasReadings {
                clearReadings()
            }
        case .sensor(let id, let name):
            if !sensors.contains(where: { $0.id == id }) {
                sensors.append(Sensor(id: id, name: name))
            }
        case .heartRate(let value):
            heartRate = value
            heartRateAt = value == nil ? nil : Date()
        case .reading(let reading):
            readings[reading.metric] = reading.value
            readingsAt = Date()
            if reading.metric == .heartRate {
                heartRate = reading.value
                heartRateAt = Date()
            }
        case .pairing(let state):
            pairing = state
        case .source(let next):
            source = next
        }
    }

    private func clearReadings() {
        heartRate = nil
        heartRateAt = nil
        readings = [:]
        readingsAt = nil
        source = nil
    }

    private func startWatchdog() {
        watchdog?.cancel()
        watchdog = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                self?.expireStaleReadings()
            }
        }
    }

    private func expireStaleReadings() {
        let now = Date()
        let heartRateLimit = status == .connected && source != .pairing ? Self.broadcastStaleAfter : schedule.readingsLast
        if let heartRateAt, now.timeIntervalSince(heartRateAt) > heartRateLimit {
            heartRate = nil
            self.heartRateAt = nil
        }
        if !isLive, let readingsAt, now.timeIntervalSince(readingsAt) > schedule.readingsLast {
            readings = [:]
            self.readingsAt = nil
        }
    }
}
