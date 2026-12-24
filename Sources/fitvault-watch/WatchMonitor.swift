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
    static let staySilenceLimit: TimeInterval = 120
    static let reachWindow: Duration = .seconds(4)
    static let checkInLimit: Duration = .seconds(3)
    static let pairingLimit: Duration = .seconds(40)
    static let takeOverDelay: TimeInterval = 2

    enum Link {
        case broadcast
        case checkIn
        case stay
    }

    private let options: WatchOptions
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
    private var lastReadingAt: Date?
    private var arbiter = HeartRateArbiter()
    private var lastSource: WatchSource?
    private var timer: Task<Void, Never>?
    private var pairingHint: Task<Void, Never>?
    private var nextReach: Task<Void, Never>?
    private var reachedOutAt = Date()

    init(options: WatchOptions, emit: @escaping @MainActor (WatchEvent) -> Void) {
        self.options = options
        self.emit = emit
        super.init()
    }

    func start() {
        central = CBCentralManager(delegate: self, queue: nil)
    }

    private var hasTarget: Bool {
        options.identifier != nil || options.name != nil
    }

    private var usesMultiLink: Bool {
        options.pairing && pairingState != .refused
    }

    private func report(_ status: WatchStatus) {
        guard status != lastStatus else {
            return
        }
        lastStatus = status
        emit(.status(status))
    }

    private func report(_ source: WatchSource) {
        guard source != lastSource else {
            return
        }
        lastSource = source
        emit(.source(source))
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
        if lastStatus != .sampling, lastStatus != .pausing {
            report(hasTarget ? .waiting : .searching)
        }
        central.stopScan()
        central.scanForPeripherals(withServices: [Self.heartRateService])
        if nextReach == nil {
            reachOut(after: 0)
        }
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
        lastReadingAt = nil
        arbiter = HeartRateArbiter()
        lastSource = nil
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

    private func reachOut(after delay: TimeInterval) {
        nextReach?.cancel()
        nextReach = nil
        guard usesMultiLink, options.identifier != nil else {
            return
        }
        nextReach = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self else {
                return
            }
            self.nextReach = nil
            self.reachOut()
        }
    }

    private func reachOut() {
        guard usesMultiLink, peripheral == nil, let central, central.state == .poweredOn, let identifier = options.identifier else {
            return
        }
        reachedOutAt = Date()
        guard let known = central.retrievePeripherals(withIdentifiers: [identifier]).first else {
            reachAgain(after: .unreachable)
            return
        }
        switch options.schedule {
        case .checkIn: connect(known, as: .checkIn)
        case .stayConnected: connect(known, as: .stay)
        }
        schedule(after: Self.reachWindow) { monitor in
            guard !monitor.connected else {
                return
            }
            monitor.drop()
            monitor.reset()
            monitor.report(.waiting)
            monitor.reachAgain(after: .unreachable)
            monitor.resume()
        }
    }

    private func reachAgain(after ending: WatchSchedule.Ending) {
        reachOut(after: options.schedule.secondsUntilNext(after: ending, elapsed: Date().timeIntervalSince(reachedOutAt)))
    }

    private func letGo() {
        guard link == .checkIn || link == .stay, !finishing else {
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
            guard monitor.link == .broadcast, let last = monitor.lastReadingAt else {
                return
            }
            if Date().timeIntervalSince(last) > Self.silenceLimit {
                monitor.drop()
            } else {
                monitor.watchSilence()
            }
        }
    }

    private func watchStay(until pause: Date?) {
        schedule(after: .seconds(5)) { monitor in
            guard monitor.link == .stay, let last = monitor.lastReadingAt else {
                return
            }
            let now = Date()
            if pause.map({ $0 <= now }) ?? false || now.timeIntervalSince(last) > Self.staySilenceLimit {
                monitor.letGo()
            } else {
                monitor.watchStay(until: pause)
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
            if link == .checkIn {
                if sampled.isEmpty {
                    report(.sampling)
                }
                sampled.insert(service)
            } else {
                lastReadingAt = Date()
            }
            for reading in MultiLink.readings(service, payload: payload) {
                if reading.metric == .heartRate {
                    arbiter.receivePaired(reading.value, at: Date())
                }
                if link != .broadcast || reading.metric == .heartRate {
                    report(.pairing)
                }
                emit(.reading(reading))
            }
            if link == .checkIn, sampled.count == MultiLink.Service.allCases.count {
                letGo()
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
        if central.state != .poweredOn {
            nextReach?.cancel()
            nextReach = nil
            if peripheral != nil {
                let wasBroadcast = link == .broadcast
                reset()
                if wasBroadcast {
                    emit(.heartRate(nil))
                }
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
        guard peripheral.identifier == options.identifier || (options.name != nil && advertisedName == options.name), self.peripheral == nil else {
            return
        }
        report(.connecting)
        connect(peripheral, as: .broadcast)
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
        case .broadcast:
            central.stopScan()
            report(.connected)
            lastReadingAt = Date()
            watchSilence()
            peripheral.discoverServices(usesMultiLink ? [Self.heartRateService, Self.multiLinkService] : [Self.heartRateService])
        case .checkIn, .stay:
            central.stopScan()
            schedule(after: Self.pairingLimit) { $0.letGo() }
            peripheral.discoverServices([Self.multiLinkService])
        }
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: (any Error)?) {
        guard peripheral == self.peripheral else {
            return
        }
        reset()
        reachAgain(after: .unreachable)
        retryLater()
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: (any Error)?) {
        guard peripheral == self.peripheral else {
            return
        }
        let ended = link
        let ending: WatchSchedule.Ending = finishing ? .finished : .lost
        let stayed = ended == .stay && lastStatus == .holding
        reset()
        if ended == .broadcast {
            emit(.heartRate(nil))
        }
        if stayed {
            report(ending == .finished ? .pausing : .waiting)
        }
        if ended == .broadcast {
            reachOut(after: Self.takeOverDelay)
        } else {
            reachAgain(after: ending)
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
        if link != .broadcast, !services.contains(where: { $0.uuid == Self.multiLinkService }) {
            letGo()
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
            letGo()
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
            }
            letGo()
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
        switch link {
        case .checkIn:
            schedule(after: Self.checkInLimit) { $0.letGo() }
        case .stay:
            report(.holding)
            lastReadingAt = Date()
            watchStay(until: options.schedule.pauseInterval.map { Date().addingTimeInterval($0) })
        case .broadcast, nil:
            break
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
            let now = Date()
            let value = measurement.isUsable ? measurement.beatsPerMinute : nil
            lastReadingAt = now
            switch arbiter.receiveBroadcast(value, at: now) {
            case .use:
                report(.broadcast)
                emit(.heartRate(value))
            case .confirmsPairing:
                emit(.heartRate(value))
            case .ignore:
                break
            }
        case Self.multiLinkNotify:
            receive(MultiLink.Message(value))
        default:
            break
        }
    }
}
