import CoreBluetooth
import FitVaultLive
import Foundation

@MainActor
final class WatchMonitor: NSObject {
    static let heartRateService = CBUUID(string: "180D")
    static let heartRateMeasurement = CBUUID(string: "2A37")
    static let multiLinkService = CBUUID(string: MultiLink.serviceUUID)
    static let multiLinkNotify = CBUUID(string: MultiLink.notifyUUID)
    static let multiLinkWrite = CBUUID(string: MultiLink.writeUUID)
    static let connectLimit: Duration = .seconds(10)
    static let silenceLimit: TimeInterval = 15
    static let sampleInterval: Duration = .seconds(30)
    static let sampleWindow: Duration = .seconds(4)
    static let sampleHold: Duration = .seconds(3)
    static let pairingLimit: Duration = .seconds(40)

    enum Link {
        case live
        case sample
    }

    private let identifier: UUID?
    private let name: String?
    private let pairing: Bool
    private let emit: @MainActor (WatchEvent) -> Void
    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var link: Link?
    private var connected = false
    private var finishing = false
    private var reported: Set<UUID> = []
    private var lastStatus: WatchStatus?
    private var pairingState: WatchPairing?
    private var notify: CBCharacteristic?
    private var write: CBCharacteristic?
    private var handles: [UInt8: MultiLink.Service] = [:]
    private var sampled: Set<MultiLink.Service> = []
    private var lastHeartRateAt: Date?
    private var timer: Task<Void, Never>?
    private var pairingHint: Task<Void, Never>?
    private var sampler: Task<Void, Never>?

    init(identifier: UUID?, name: String?, pairing: Bool, emit: @escaping @MainActor (WatchEvent) -> Void) {
        self.identifier = identifier
        self.name = name
        self.pairing = pairing
        self.emit = emit
        super.init()
    }

    func start() {
        central = CBCentralManager(delegate: self, queue: nil)
    }

    private var hasTarget: Bool {
        identifier != nil || name != nil
    }

    private var usesMultiLink: Bool {
        pairing && pairingState != .refused
    }

    private func report(_ status: WatchStatus) {
        guard status != lastStatus else {
            return
        }
        lastStatus = status
        emit(.status(status))
    }

    private func resume() {
        guard peripheral == nil, let central else {
            return
        }
        switch central.state {
        case .poweredOn:
            break
        case .poweredOff:
            report(.bluetoothOff)
            return
        case .unauthorized:
            report(.notAllowed)
            return
        case .unsupported:
            report(.unsupported)
            return
        default:
            return
        }
        if lastStatus != .sampling {
            report(hasTarget ? .waiting : .searching)
        }
        central.stopScan()
        central.scanForPeripherals(withServices: [Self.heartRateService])
        startSampling()
    }

    private func connect(_ candidate: CBPeripheral, as kind: Link) {
        peripheral = candidate
        link = kind
        candidate.delegate = self
        central?.connect(candidate)
    }

    private func reset() {
        timer?.cancel()
        timer = nil
        pairingHint?.cancel()
        pairingHint = nil
        peripheral = nil
        link = nil
        connected = false
        finishing = false
        notify = nil
        write = nil
        handles = [:]
        sampled = []
        lastHeartRateAt = nil
    }

    private func drop() {
        if let peripheral {
            central?.cancelPeripheralConnection(peripheral)
        }
    }

    private func schedule(after delay: Duration, _ action: @escaping @MainActor (WatchMonitor) -> Void) {
        timer?.cancel()
        timer = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else {
                return
            }
            action(self)
        }
    }

    private func retryLater() {
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            self?.resume()
        }
    }

    private func startSampling() {
        guard usesMultiLink, identifier != nil, sampler == nil else {
            return
        }
        sampler = Task { [weak self] in
            while !Task.isCancelled {
                self?.sample()
                try? await Task.sleep(for: Self.sampleInterval)
            }
        }
    }

    private func stopSampling() {
        sampler?.cancel()
        sampler = nil
    }

    private func sample() {
        guard usesMultiLink, peripheral == nil, let central, central.state == .poweredOn, let identifier,
              let known = central.retrievePeripherals(withIdentifiers: [identifier]).first
        else {
            return
        }
        connect(known, as: .sample)
        schedule(after: Self.sampleWindow) { monitor in
            guard !monitor.connected else {
                return
            }
            monitor.drop()
            monitor.reset()
            if monitor.lastStatus == .sampling {
                monitor.report(.waiting)
            }
            monitor.resume()
        }
    }

    private func finishSample() {
        guard link == .sample, !finishing else {
            return
        }
        finishing = true
        pairingHint?.cancel()
        for (handle, service) in handles {
            send(MultiLink.close(service, handle: handle))
        }
        handles = [:]
        schedule(after: .milliseconds(300)) { $0.drop() }
    }

    private func watchSilence() {
        schedule(after: .seconds(5)) { monitor in
            guard monitor.link == .live, let last = monitor.lastHeartRateAt else {
                return
            }
            if Date().timeIntervalSince(last) > Self.silenceLimit {
                monitor.drop()
            } else {
                monitor.watchSilence()
            }
        }
    }

    private func hintPairing() {
        pairingHint?.cancel()
        guard pairingState == nil else {
            return
        }
        pairingHint = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, let self, self.pairingState == nil, self.notify?.isNotifying == false else {
                return
            }
            self.pairingState = .requesting
            self.emit(.pairing(.requesting))
        }
    }

    private func send(_ data: Data) {
        guard let peripheral, let write, peripheral.state == .connected else {
            return
        }
        peripheral.writeValue(data, for: write, type: write.properties.contains(.write) ? .withResponse : .withoutResponse)
    }

    private func receive(_ message: MultiLink.Message) {
        switch message {
        case .registered(let service, let handle):
            handles[handle] = service
        case .data(let handle, let payload):
            guard let service = handles[handle] else {
                return
            }
            if link == .sample {
                if sampled.isEmpty {
                    report(.sampling)
                }
                sampled.insert(service)
            }
            for reading in MultiLink.readings(service, payload: payload) {
                emit(.reading(reading))
            }
            if link == .sample, sampled.count == MultiLink.Service.allCases.count {
                finishSample()
            }
        case .refused, .closed, .ignored:
            break
        }
    }

    private static func isPairingError(_ error: any Error) -> Bool {
        let error = error as NSError
        if error.domain == CBATTErrorDomain {
            let codes: [CBATTError.Code] = [.insufficientAuthentication, .insufficientAuthorization, .insufficientEncryption, .insufficientEncryptionKeySize]
            return codes.map(\.rawValue).contains(error.code)
        }
        if error.domain == CBErrorDomain {
            let codes: [CBError.Code] = [.peerRemovedPairingInformation, .encryptionTimedOut]
            return codes.map(\.rawValue).contains(error.code)
        }
        return false
    }
}

extension WatchMonitor: @preconcurrency CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        if central.state != .poweredOn, peripheral != nil {
            let wasLive = link == .live
            reset()
            if wasLive {
                emit(.heartRate(nil))
            }
        }
        resume()
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let advertisedName = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name
        guard hasTarget else {
            if reported.insert(peripheral.identifier).inserted {
                emit(.sensor(id: peripheral.identifier, name: advertisedName ?? "Heart rate sensor"))
            }
            return
        }
        guard peripheral.identifier == identifier || (name != nil && advertisedName == name), self.peripheral == nil else {
            return
        }
        report(.connecting)
        connect(peripheral, as: .live)
        schedule(after: Self.connectLimit) { monitor in
            guard !monitor.connected else {
                return
            }
            monitor.drop()
            monitor.reset()
            monitor.resume()
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard peripheral == self.peripheral, let link else {
            central.cancelPeripheralConnection(peripheral)
            return
        }
        connected = true
        switch link {
        case .live:
            central.stopScan()
            report(.connected)
            lastHeartRateAt = Date()
            watchSilence()
            peripheral.discoverServices(usesMultiLink ? [Self.heartRateService, Self.multiLinkService] : [Self.heartRateService])
        case .sample:
            schedule(after: Self.pairingLimit) { $0.finishSample() }
            peripheral.discoverServices([Self.multiLinkService])
        }
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: (any Error)?) {
        guard peripheral == self.peripheral else {
            return
        }
        reset()
        retryLater()
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: (any Error)?) {
        guard peripheral == self.peripheral else {
            return
        }
        let wasLive = link == .live
        reset()
        if wasLive {
            emit(.heartRate(nil))
        }
        resume()
    }
}

extension WatchMonitor: @preconcurrency CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: (any Error)?) {
        guard peripheral == self.peripheral else {
            return
        }
        let services = peripheral.services ?? []
        for service in services {
            switch service.uuid {
            case Self.heartRateService:
                peripheral.discoverCharacteristics([Self.heartRateMeasurement], for: service)
            case Self.multiLinkService:
                peripheral.discoverCharacteristics([Self.multiLinkNotify, Self.multiLinkWrite], for: service)
            default:
                break
            }
        }
        if link == .sample, !services.contains(where: { $0.uuid == Self.multiLinkService }) {
            finishSample()
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: (any Error)?) {
        guard peripheral == self.peripheral else {
            return
        }
        for characteristic in service.characteristics ?? [] {
            switch characteristic.uuid {
            case Self.heartRateMeasurement:
                peripheral.setNotifyValue(true, for: characteristic)
            case Self.multiLinkNotify:
                notify = characteristic
            case Self.multiLinkWrite:
                write = characteristic
            default:
                break
            }
        }
        guard service.uuid == Self.multiLinkService else {
            return
        }
        guard let notify, write != nil else {
            if link == .sample {
                finishSample()
            }
            return
        }
        peripheral.setNotifyValue(true, for: notify)
        hintPairing()
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: (any Error)?) {
        guard peripheral == self.peripheral, characteristic.uuid == Self.multiLinkNotify else {
            return
        }
        pairingHint?.cancel()
        if let error {
            if Self.isPairingError(error) {
                pairingState = .refused
                emit(.pairing(.refused))
                stopSampling()
            }
            if link == .sample {
                finishSample()
            }
            return
        }
        guard characteristic.isNotifying else {
            return
        }
        if pairingState != .paired {
            pairingState = .paired
            emit(.pairing(.paired))
        }
        for service in MultiLink.Service.allCases {
            send(MultiLink.register(service))
        }
        if link == .sample {
            schedule(after: Self.sampleHold) { $0.finishSample() }
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: (any Error)?) {
        guard peripheral == self.peripheral, error == nil, let value = characteristic.value else {
            return
        }
        switch characteristic.uuid {
        case Self.heartRateMeasurement:
            guard let measurement = HeartRateMeasurement(value) else {
                return
            }
            lastHeartRateAt = Date()
            emit(.heartRate(measurement.isUsable ? measurement.beatsPerMinute : nil))
        case Self.multiLinkNotify:
            receive(MultiLink.Message(value))
        default:
            break
        }
    }
}
