import CoreBluetooth
import Foundation
import Observation

@Observable @MainActor
final class Printer: NSObject, @MainActor CBCentralManagerDelegate, @MainActor CBPeripheralDelegate {
    private(set) var ready = false
    private(set) var batteryPercent: Int?
    private(set) var searching = false
    private(set) var status = "Printer disconnected"
    var problem: String?
    @ObservationIgnored private var central: CBCentralManager?
    @ObservationIgnored private var device: CBPeripheral?
    @ObservationIgnored private var output: CBCharacteristic?
    @ObservationIgnored private var events: CBCharacteristic?
    @ObservationIgnored private var timeout: Task<Void, Never>?
    @ObservationIgnored private var confirmations = 0
    @ObservationIgnored private var batteryRefresh: Task<Void, Never>?
    @ObservationIgnored private var lastBatteryQuery: ContinuousClock.Instant?
    @ObservationIgnored private var sendingSticker = false
    private let writeID = CBUUID(string: "FF02")
    private let notifyID = CBUUID(string: "FF03")

    func connect() {
        guard !ready, !searching else { return }
        searching = true
        problem = nil
        status = "Looking for M02 Pro…"
        timeout = Task {
            try? await Task.sleep(for: .seconds(18))
            guard !Task.isCancelled, searching else { return }
            fail("Couldn’t connect. Turn on the M02 Pro, close any other app using it, then try again.")
        }
        if let central { centralManagerDidUpdateState(central) }
        else { central = CBCentralManager(delegate: self, queue: .main) }
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            guard searching, device == nil else { return }
            let connected = central.retrieveConnectedPeripherals(withServices: [CBUUID(string: "FF00")])
            if let printer = connected.first(where: { matches($0.name) }) { attach(printer) }
            else { central.scanForPeripherals(withServices: nil) }
        case .unauthorized: fail("Allow Bluetooth access for Sticker Press in Settings, then reconnect.")
        case .poweredOff: fail("Turn on Bluetooth, then reconnect.")
        case .unsupported: fail("This device doesn’t support Bluetooth LE printing.")
        default: if ready { fail("Bluetooth was interrupted. Reconnect the printer.") }
        }
    }

    private func matches(_ name: String?) -> Bool {
        let key = (name ?? "").uppercased().filter { $0.isLetter || $0.isNumber }
        return key.hasSuffix("M02PRO") || key == "SANDYMARO"
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard searching, device == nil,
              matches(advertisementData[CBAdvertisementDataLocalNameKey] as? String) || matches(peripheral.name) else { return }
        attach(peripheral)
    }

    private func attach(_ peripheral: CBPeripheral) {
        central?.stopScan()
        device = peripheral
        status = "Connecting to M02 Pro…"
        peripheral.delegate = self
        central?.connect(peripheral)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard peripheral === device else { return }
        peripheral.discoverServices(nil)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard peripheral === device else { return }
        if let error { fail(error.localizedDescription); return }
        for service in peripheral.services ?? [] {
            peripheral.discoverCharacteristics([writeID, notifyID], for: service)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard peripheral === device, error == nil, events == nil else { return }
        let chars = service.characteristics ?? []
        guard let write = chars.first(where: { $0.uuid == writeID && $0.properties.contains(.writeWithoutResponse) }),
              let notify = chars.first(where: { $0.uuid == notifyID && $0.properties.contains(.notify) }) else { return }
        output = write
        events = notify
        peripheral.setNotifyValue(true, for: notify)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard peripheral === device, characteristic === events else { return }
        guard error == nil, characteristic.isNotifying else { fail("Couldn’t subscribe to the printer’s status."); return }
        ready = true
        searching = false
        timeout?.cancel()
        status = "M02 Pro connected"
        refreshBatteryIfDue()
        batteryRefresh?.cancel()
        batteryRefresh = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
                guard let self, self.ready else { return }
                self.refreshBatteryIfDue()
            }
        }
    }

    // FF02 carries both commands and raster bytes. Only query between complete stickers.
    private func refreshBatteryIfDue() {
        guard ready, !sendingSticker, let device, let output,
              device.canSendWriteWithoutResponse else { return }
        let now = ContinuousClock.now
        if let lastBatteryQuery, now < lastBatteryQuery + .seconds(60) { return }
        lastBatteryQuery = now
        device.writeValue(Data([0x1f, 0x11, 0x08]), for: output, type: .withoutResponse)
    }

    func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        if peripheral === device { refreshBatteryIfDue() }
    }

    nonisolated static func batteryReading(in notification: Data) -> Int? {
        // Firmware can also send 1A 04 A1…A3 when USB is attached.
        // Only documented percentage replies should replace the current reading.
        var bytes = notification[...]
        while bytes.starts(with: [0x01, 0x01]) { bytes = bytes.dropFirst(2) }
        guard bytes.count == 3, bytes.starts(with: [0x1a, 0x04]),
              let percent = bytes.last, percent <= 100 else { return nil }
        return Int(percent)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard peripheral === device, characteristic === events else { return }
        if let error { fail(error.localizedDescription); return }
        guard let data = characteristic.value else { return }
        if let percent = Self.batteryReading(in: data) { batteryPercent = percent }
        if data.range(of: Data([0x1a, 0x0f, 0x0c])) != nil { confirmations += 1 }
        for (frame, message) in [([0x1a, 6, 0x88], "Load paper"), ([0x1a, 5, 0x99], "Close the printer cover"), ([0x1a, 3, 0xa9], "Let the printer cool down")] as [([UInt8], String)] {
            if data.range(of: Data(frame)) != nil { fail(message + ", then reconnect."); return }
        }
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        if peripheral === device { fail(error?.localizedDescription ?? "Connection failed.") }
    }
    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        if peripheral === device { fail("Connection lost. Check the printer and reconnect.") }
    }
    private func fail(_ message: String) {
        timeout?.cancel()
        if central?.isScanning == true { central?.stopScan() }
        batteryRefresh?.cancel()
        batteryRefresh = nil
        batteryPercent = nil
        lastBatteryQuery = nil
        let old = device
        device = nil
        output = nil
        events = nil
        searching = false
        ready = false
        status = "Printer disconnected"
        problem = message
        if let old, old.state != .disconnected { central?.cancelPeripheralConnection(old) }
    }

    func printSticker(_ raster: Raster, density: PrintDensity) async throws {
        guard ready, let peripheral = device, let output else { throw PrintIssue("Reconnect the M02 Pro.") }
        sendingSticker = true
        defer {
            sendingSticker = false
            refreshBatteryIfDue()
        }
        let initial = confirmations
        let limit = max(1, min(182, peripheral.maximumWriteValueLength(for: .withoutResponse)))
        func checkConnection() throws {
            guard device === peripheral, ready else { throw PrintIssue(problem ?? "Printer disconnected.") }
        }
        for segment in raster.segments(density: density) {
            for offset in stride(from: 0, to: segment.count, by: limit) {
                let deadline = ContinuousClock.now + .seconds(10)
                while !peripheral.canSendWriteWithoutResponse {
                    try checkConnection()
                    if ContinuousClock.now >= deadline {
                        fail("Printer stopped accepting data. Check the paper and reconnect.")
                        throw PrintIssue(problem!)
                    }
                    try await Task.sleep(for: .milliseconds(20))
                }
                try checkConnection()
                peripheral.writeValue(segment.subdata(in: offset..<min(segment.count, offset + limit)), for: output, type: .withoutResponse)
                try await Task.sleep(for: .milliseconds(20))
            }
        }
        let deadline = ContinuousClock.now + .seconds(30 + raster.height / 60)
        while confirmations == initial {
            try checkConnection()
            if ContinuousClock.now >= deadline {
                fail("The M02 Pro didn’t confirm this sticker. Check the paper before continuing.")
                throw PrintIssue(problem!)
            }
            try await Task.sleep(for: .milliseconds(80))
        }
    }
}
