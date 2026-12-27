import CoreBluetooth
import Foundation

// Read-only CoreBluetooth diagnostic probe for PAR28xx keyboards.
// Scans all advertisers, connects without OS HID pairing, logs DIS/battery +
// exact connection/disconnection errors with elapsed ms, and sends only 10 00 & 23 00.

private let disUUID = CBUUID(string: "180A")
private let batUUID = CBUUID(string: "180F")
private let hidUUID = CBUUID(string: "1812")
private let ff00UUID = CBUUID(string: "FF00")
private let ff01UUID = CBUUID(string: "FF01")
private let batLevelUUID = CBUUID(string: "2A19")

private let disChars: [(CBUUID, String)] = [
    (CBUUID(string: "2A29"), "Manufacturer"),
    (CBUUID(string: "2A24"), "Model Number"),
    (CBUUID(string: "2A25"), "Serial Number"),
    (CBUUID(string: "2A27"), "Hardware Rev"),
    (CBUUID(string: "2A26"), "Firmware Rev"),
    (CBUUID(string: "2A28"), "Software Rev"),
    (CBUUID(string: "2A50"), "PnP ID"),
]

private func hex(_ data: Data) -> String {
    data.map { String(format: "%02x", $0) }.joined(separator: " ")
}

private func formatError(_ error: Error?) -> String {
    guard let e = error as NSError? else { return "none" }
    return "domain=\(e.domain) code=\(e.code) desc=\"\(e.localizedDescription)\""
}

enum ProbeStep {
    case idle
    case sent10
    case sent23
    case done
}

final class ScanProbe: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    private var central: CBCentralManager!
    private var seen: Set<UUID> = []
    private var queue: [CBPeripheral] = []
    private var active: CBPeripheral?
    private var ff01: CBCharacteristic?
    private var disValues: [CBUUID: Data] = [:]
    private var battery: UInt8?
    private var pendingReads = 0
    private var connectStartedAt: Date?
    private var step: ProbeStep = .idle
    private var scanTimer: Timer?
    private var cmdTimer: Timer?
    private var holdTimer: Timer?
    private var holdStartedAt: Date?
    private var foundMatch = false
    private var finished = false

    func start() {
        print("Read-only BLE scan & FF01 probe (sends only 10 00 and 23 00)")
        central = CBCentralManager(delegate: self, queue: .main)
    }

    private func exitProbe(_ code: Int32) {
        guard !finished else { return }
        finished = true
        scanTimer?.invalidate()
        cmdTimer?.invalidate()
        holdTimer?.invalidate()
        if let p = active {
            central.cancelPeripheralConnection(p)
        }
        fflush(stdout)
        exit(code)
    }

    private func elapsedMs() -> Int {
        guard let t = connectStartedAt else { return -1 }
        return Int(Date().timeIntervalSince(t) * 1000.0)
    }

    private func isCandidate(name: String, serviceUUIDs: [CBUUID]) -> Bool {
        let lower = name.lowercased()
        let nameMatch = lower.contains("cube")
            || lower.contains("keyboard")
            || lower.contains("par28")
            || lower.contains("wireless")
        let svcMatch = serviceUUIDs.contains(hidUUID) || serviceUUIDs.contains(ff00UUID)
        return nameMatch || svcMatch
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            break
        case .unauthorized:
            print("ERROR: Bluetooth permission denied for Terminal.")
            exitProbe(2)
            return
        case .poweredOff:
            print("ERROR: Bluetooth is powered off.")
            exitProbe(2)
            return
        default:
            print("Bluetooth state: \(central.state.rawValue) (waiting...)")
            return
        }

        let connected = central.retrieveConnectedPeripherals(withServices: [ff00UUID])
        if !connected.isEmpty {
            print("Already-connected FF00 peripheral(s): \(connected.count)")
            for p in connected {
                let n = p.name ?? "<unnamed>"
                print("  [CONNECTED] \(n) [\(p.identifier.uuidString)]")
                if !seen.contains(p.identifier) {
                    seen.insert(p.identifier)
                    if n.lowercased().contains("cube") {
                        queue.insert(p, at: 0)
                    } else {
                        queue.append(p)
                    }
                }
            }
        } else {
            print("No already-connected FF00 peripheral found.")
        }

        print("Scanning all BLE advertisers for 12s...")
        central.scanForPeripherals(
            withServices: nil,
            options: [CBCentralManagerScanOptionAllowDuplicatesKey: false]
        )
        scanTimer = Timer.scheduledTimer(withTimeInterval: 12.0, repeats: false) { [weak self] _ in
            guard let self = self else { return }
            self.central.stopScan()
            if !self.foundMatch && self.active == nil && self.queue.isEmpty {
                print("DONE: No matching peripheral discovered within 12s.")
                self.exitProbe(3)
            }
        }
        connectNextIfIdle()
    }

    func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        let localName = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? ""
        let name = !localName.isEmpty ? localName : (peripheral.name ?? "<unnamed>")
        let svcs = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID]) ?? []

        guard isCandidate(name: name, serviceUUIDs: svcs) else { return }
        guard !seen.contains(peripheral.identifier) else { return }
        seen.insert(peripheral.identifier)

        let svcStr = svcs.isEmpty ? "none" : svcs.map { $0.uuidString }.joined(separator: ",")
        print("  [ADV] name=\"\(name)\" id=[\(peripheral.identifier.uuidString)] RSSI=\(RSSI) services=[\(svcStr)]")
        fflush(stdout)

        if name.lowercased().contains("cube") {
            queue.insert(peripheral, at: 0)
        } else {
            queue.append(peripheral)
        }
        connectNextIfIdle()
    }

    private func connectNextIfIdle() {
        guard active == nil, !foundMatch, !queue.isEmpty else { return }
        let p = queue.removeFirst()
        active = p
        p.delegate = self
        ff01 = nil
        disValues.removeAll()
        battery = nil
        pendingReads = 0
        step = .idle
        connectStartedAt = Date()
        print("\nConnecting to \"\(p.name ?? "<unnamed>")\" [\(p.identifier.uuidString)]...")
        fflush(stdout)
        central.connect(p, options: nil)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        print("didConnect at +\(elapsedMs()) ms. Discovering FF00 ONLY...")
        fflush(stdout)
        peripheral.discoverServices([ff00UUID])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        print("didFailToConnect at +\(elapsedMs()) ms: \(formatError(error))")
        fflush(stdout)
        active = nil
        connectNextIfIdle()
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        print("didDisconnectPeripheral at +\(elapsedMs()) ms (step=\(step)): \(formatError(error))")
        fflush(stdout)
        cmdTimer?.invalidate()
        holdTimer?.invalidate()
        active = nil
        if step == .done {
            exitProbe(0)
        } else if foundMatch {
            exitProbe(4)
        } else {
            connectNextIfIdle()
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        if let error = error {
            print("didDiscoverServices error at +\(elapsedMs()) ms: \(formatError(error))")
            central.cancelPeripheralConnection(peripheral)
            return
        }
        guard let services = peripheral.services else {
            print("No services discovered at +\(elapsedMs()) ms.")
            central.cancelPeripheralConnection(peripheral)
            return
        }
        print("Services at +\(elapsedMs()) ms: \(services.map { $0.uuid.uuidString }.joined(separator: ", "))")
        var hasFF00 = false
        for s in services {
            if s.uuid == disUUID {
                peripheral.discoverCharacteristics(disChars.map { $0.0 }, for: s)
            } else if s.uuid == batUUID {
                peripheral.discoverCharacteristics([batLevelUUID], for: s)
            } else if s.uuid == ff00UUID {
                hasFF00 = true
                peripheral.discoverCharacteristics([ff01UUID], for: s)
            }
        }
        if !hasFF00 {
            print("No FF00 service; skipping.")
            central.cancelPeripheralConnection(peripheral)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        if let error = error {
            print("didDiscoverCharacteristicsFor(\(service.uuid)) error at +\(elapsedMs()) ms: \(formatError(error))")
            return
        }
        for c in service.characteristics ?? [] {
            if service.uuid == disUUID || (service.uuid == batUUID && c.uuid == batLevelUUID) {
                pendingReads += 1
                peripheral.readValue(for: c)
            } else if service.uuid == ff00UUID && c.uuid == ff01UUID {
                ff01 = c
            }
        }
        maybeSendOtaQueries(peripheral)
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        guard characteristic.uuid == ff01UUID else { return }
        if let error = error {
            print("didWriteValueFor(FF01) error at +\(elapsedMs()) ms (step=\(step)): \(formatError(error))")
            step = .done
            exitProbe(5)
            return
        }
        peripheral.readValue(for: characteristic)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        if characteristic.service?.uuid == disUUID {
            if error == nil, let d = characteristic.value { disValues[characteristic.uuid] = d }
            pendingReads = max(0, pendingReads - 1)
            maybeSendOtaQueries(peripheral)
            return
        }
        if characteristic.uuid == batLevelUUID {
            if error == nil, let d = characteristic.value { battery = d.first }
            pendingReads = max(0, pendingReads - 1)
            maybeSendOtaQueries(peripheral)
            return
        }
        guard characteristic.uuid == ff01UUID else { return }
        cmdTimer?.invalidate()

        if let error = error {
            print("FF01 read error at +\(elapsedMs()) ms (step=\(step)): \(formatError(error))")
            step = .done
            exitProbe(6)
            return
        }
        let data = characteristic.value ?? Data()
        let bytes = [UInt8](data)
        print("<- Reply (step=\(step), \(bytes.count) B, +\(elapsedMs()) ms): \(hex(data))")
        fflush(stdout)

        switch step {
        case .sent10:
            if bytes == [0x0E, 0x02, 0x10, 0x00] {
                sendCmd(peripheral, next: .sent23, bytes: [0x23, 0x00], label: "23 00")
            } else {
                print("Unexpected 0x10 reply; stopping.")
                step = .done
                exitProbe(7)
            }
        case .sent23:
            if bytes.count == 11 && bytes[0] == 0x0E && bytes[1] == 0x09 && bytes[2] == 0x23 && bytes[3] == 0x00 {
                let verBytes = bytes[4..<9].filter { $0 != 0 }
                let ver = String(bytes: verBytes, encoding: .ascii) ?? "<non-ascii>"
                let sum = UInt16(bytes[9]) | (UInt16(bytes[10]) << 8)
                print(String(format: "   Version: \"%@\", sum16: 0x%04X (%u)", ver, sum, sum))
                print("FF01 ALIVE — holding link open up to 10s to check disconnect timing...")
                fflush(stdout)
                step = .done
                holdStartedAt = Date()
                holdTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
                    guard let self = self, let hs = self.holdStartedAt else { return }
                    print("Still connected at +\(self.elapsedMs()) ms")
                    fflush(stdout)
                    if Date().timeIntervalSince(hs) >= 10.0 {
                        print("HOLD COMPLETE: stayed connected for 10s.")
                        self.exitProbe(0)
                    }
                }
            } else {
                print("Unexpected 0x23 reply; stopping.")
                step = .done
                exitProbe(7)
            }
        default:
            break
        }
    }

    private func disString(_ uuid: CBUUID) -> String {
        guard let d = disValues[uuid] else { return "<missing>" }
        if uuid == CBUUID(string: "2A50") { return hex(d) }
        return String(data: d, encoding: .utf8)?.trimmingCharacters(in: .controlCharacters) ?? hex(d)
    }

    private func maybeSendOtaQueries(_ peripheral: CBPeripheral) {
        guard step == .idle, pendingReads == 0, ff01 != nil else { return }
        foundMatch = true
        central.stopScan()
        scanTimer?.invalidate()

        print("\n=== Read-only FF01 Check (DIS/battery skipped) at +\(elapsedMs()) ms ===")
        sendCmd(peripheral, next: .sent10, bytes: [0x10, 0x00], label: "10 00")
    }

    private func sendCmd(_ peripheral: CBPeripheral, next: ProbeStep, bytes: [UInt8], label: String) {
        guard let ff01 = ff01 else { return }
        step = next
        print("-> \(label) at +\(elapsedMs()) ms")
        fflush(stdout)
        peripheral.writeValue(Data(bytes), for: ff01, type: .withResponse)
        cmdTimer?.invalidate()
        cmdTimer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: false) { [weak self] _ in
            guard let self = self, self.step == next else { return }
            print("TIMEOUT waiting for \(label) reply at +\(self.elapsedMs()) ms")
            self.step = .done
            self.exitProbe(8)
        }
    }
}

let probe = ScanProbe()
probe.start()
RunLoop.main.run()
