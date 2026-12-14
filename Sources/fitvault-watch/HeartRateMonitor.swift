import CoreBluetooth
import FitVaultLive
import Foundation

@MainActor
final class HeartRateMonitor: NSObject {
    static let heartRateService = CBUUID(string: "180D")
    static let heartRateMeasurement = CBUUID(string: "2A37")

    private let identifier: UUID?
    private let name: String?
    private let emit: @MainActor (WatchEvent) -> Void
    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var reported: Set<UUID> = []
    private var lastStatus: WatchStatus?

    init(identifier: UUID?, name: String?, emit: @escaping @MainActor (WatchEvent) -> Void) {
        self.identifier = identifier
        self.name = name
        self.emit = emit
        super.init()
    }

    func start() {
        central = CBCentralManager(delegate: self, queue: nil)
    }

    private var hasTarget: Bool {
        identifier != nil || name != nil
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
        report(hasTarget ? .waiting : .searching)
        if let identifier, let known = central.retrievePeripherals(withIdentifiers: [identifier]).first {
            connect(known)
        }
        central.stopScan()
        central.scanForPeripherals(withServices: [Self.heartRateService])
    }

    private func connect(_ candidate: CBPeripheral) {
        peripheral = candidate
        candidate.delegate = self
        central?.connect(candidate)
    }

    private func lost() {
        peripheral = nil
        emit(.heartRate(nil))
    }

    private func retryLater() {
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            self?.resume()
        }
    }
}

extension HeartRateMonitor: @preconcurrency CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        if central.state != .poweredOn, peripheral != nil {
            lost()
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
        guard peripheral.identifier == identifier || (name != nil && advertisedName == name) else {
            return
        }
        if let current = self.peripheral {
            guard current.identifier != peripheral.identifier, current.state != .connected else {
                return
            }
            central.cancelPeripheralConnection(current)
        }
        report(.connecting)
        connect(peripheral)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard peripheral == self.peripheral else {
            return
        }
        central.stopScan()
        report(.connected)
        peripheral.discoverServices([Self.heartRateService])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: (any Error)?) {
        guard peripheral == self.peripheral else {
            return
        }
        lost()
        retryLater()
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: (any Error)?) {
        guard peripheral == self.peripheral else {
            return
        }
        lost()
        resume()
    }
}

extension HeartRateMonitor: @preconcurrency CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: (any Error)?) {
        for service in peripheral.services ?? [] where service.uuid == Self.heartRateService {
            peripheral.discoverCharacteristics([Self.heartRateMeasurement], for: service)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: (any Error)?) {
        for characteristic in service.characteristics ?? [] where characteristic.uuid == Self.heartRateMeasurement {
            peripheral.setNotifyValue(true, for: characteristic)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: (any Error)?) {
        guard peripheral == self.peripheral, characteristic.uuid == Self.heartRateMeasurement, let value = characteristic.value,
              let measurement = HeartRateMeasurement(value)
        else {
            return
        }
        emit(.heartRate(measurement.isUsable ? measurement.beatsPerMinute : nil))
    }
}
