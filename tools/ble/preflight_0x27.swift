import CoreBluetooth
import Foundation

// 100% READ-ONLY PixArt OTA preflight probe.
// Sends ONLY:
//   1. 10 00                   (CMD_FW_OTA_INIT)
//   2. 23 00                   (CMD_FW_GET_INFO)
//   3. 27 0c e4 01 00 00       (CMD_FW_OTA_INIT_NEW for 123,916-byte image)
// Does NOT send object-create, raw payload, upgrade, reset, or retransmit commands.

private let disServiceUUID = CBUUID(string: "180A")
private let ff00ServiceUUID = CBUUID(string: "FF00")
private let ff01CharUUID = CBUUID(string: "FF01")
private let batServiceUUID = CBUUID(string: "180F")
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

private let targetFWSize: UInt32 = 123_916 // 0x0001E40C

private func hex(_ data: Data) -> String {
    data.map { String(format: "%02x", $0) }.joined(separator: " ")
}

private func u16le(_ bytes: [UInt8], _ off: Int) -> UInt16 {
    UInt16(bytes[off]) | (UInt16(bytes[off + 1]) << 8)
}

private func u32le(_ bytes: [UInt8], _ off: Int) -> UInt32 {
    UInt32(bytes[off])
        | (UInt32(bytes[off + 1]) << 8)
        | (UInt32(bytes[off + 2]) << 16)
        | (UInt32(bytes[off + 3]) << 24)
}

private func specCheckName(_ code: UInt8) -> String {
    switch code {
    case 1: return "OK (OTA_SPEC_CHECK_OK)"
    case 2: return "FW_OUT_OF_BOUNDS"
    case 3: return "PROCESS_ILLEGAL"
    case 4: return "RECONNECT"
    case 5: return "FW_IMG_VERSION_ERROR"
    case 6: return "LOW_BATTERY"
    default: return "UNKNOWN(\(code))"
    }
}

private enum Step {
    case idle
    case sentInit10
    case sentInfo23
    case sentInitNew27
    case done
}

final class PreflightProbe: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    private var central: CBCentralManager!
    private var candidateQueue: [CBPeripheral] = []
    private var seenIDs: Set<UUID> = []
    private var current: CBPeripheral?
    private var ff01: CBCharacteristic?
    private var disReadChars: [CBCharacteristic] = []
    private var pendingDisReads = 0
    private var disValues: [CBUUID: Data] = [:]
    private var batteryLevel: UInt8?
    private var step: Step = .idle
    private var readTimer: Timer?
    private var scanTimer: Timer?
    private var foundTarget = false
    private var lastNotifyByStep: [Step: Data] = [:]

    func start() {
        print("PixArt PAR28xx read-only OTA preflight (0x10 / 0x23 / 0x27 for \(targetFWSize) B)")
        print("Nothing is flashed or modified on the device.")
        central = CBCentralManager(delegate: self, queue: .main)
    }

    private func finish(_ code: Int32) -> Never {
        readTimer?.invalidate()
        scanTimer?.invalidate()
        if let p = current {
            central.cancelPeripheralConnection(p)
        }
        fflush(stdout)
        exit(code)
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            break
        case .unauthorized:
            print("ERROR: Bluetooth permission denied for this terminal.")
            print("Grant access in System Settings -> Privacy & Security -> Bluetooth.")
            finish(2)
        case .poweredOff:
            print("ERROR: Bluetooth is turned off.")
            finish(2)
        default:
            print("Bluetooth state: \(central.state.rawValue) (waiting...)")
            return
        }

        // First check already-connected peripherals exposing FF00 (typical when keyboard is paired to macOS).
        let connected = central.retrieveConnectedPeripherals(withServices: [ff00ServiceUUID])
        if !connected.isEmpty {
            print("Found \(connected.count) connected peripheral(s) exposing FF00:")
            for p in connected {
                print("  - \(p.name ?? "<unnamed>") [\(p.identifier.uuidString)]")
                enqueue(p)
            }
        } else {
            print("No already-connected FF00 peripheral found; scanning for FF00 advertisers (10s)...")
        }

        central.scanForPeripherals(withServices: [ff00ServiceUUID], options: nil)
        scanTimer = Timer.scheduledTimer(withTimeInterval: 10.0, repeats: false) { [weak self] _ in
            guard let self = self else { return }
            self.central.stopScan()
            if !self.foundTarget && self.current == nil && self.candidateQueue.isEmpty {
                print("ERROR: No matching PAR2801 / K31_DEUK_02 keyboard with FF00 found.")
                print("Make sure the keyboard is powered on and connected/advertising.")
                self.finish(3)
            }
        }
        connectNextIfIdle()
    }

    private func enqueue(_ p: CBPeripheral) {
        guard !seenIDs.contains(p.identifier) else { return }
        seenIDs.insert(p.identifier)
        candidateQueue.append(p)
    }

    private func connectNextIfIdle() {
        guard current == nil, !foundTarget, !candidateQueue.isEmpty else { return }
        let p = candidateQueue.removeFirst()
        current = p
        p.delegate = self
        disReadChars.removeAll()
        disValues.removeAll()
        pendingDisReads = 0
        batteryLevel = nil
        ff01 = nil
        step = .idle
        print("\nConnecting to \(p.name ?? "<unnamed>") [\(p.identifier.uuidString)]...")
        central.connect(p, options: nil)
    }

    func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        guard !seenIDs.contains(peripheral.identifier) else { return }
        print("Discovered FF00 advertiser: \(peripheral.name ?? "<unnamed>") [\(peripheral.identifier.uuidString)] RSSI=\(RSSI)")
        enqueue(peripheral)
        connectNextIfIdle()
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        print("Connected. Discovering services 180A, 180F, FF00...")
        peripheral.discoverServices([disServiceUUID, batServiceUUID, ff00ServiceUUID])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        print("Failed to connect: \(error?.localizedDescription ?? "unknown")")
        current = nil
        connectNextIfIdle()
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        if step != .done && foundTarget {
            print("Disconnected early: \(error?.localizedDescription ?? "no error")")
            finish(4)
        }
        current = nil
        if !foundTarget {
            connectNextIfIdle()
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        if let error = error {
            print("Service discovery error: \(error.localizedDescription)")
            central.cancelPeripheralConnection(peripheral)
            return
        }
        guard let services = peripheral.services else {
            central.cancelPeripheralConnection(peripheral)
            return
        }
        var hasFF00 = false
        for s in services {
            if s.uuid == disServiceUUID {
                peripheral.discoverCharacteristics(disChars.map { $0.0 }, for: s)
            } else if s.uuid == batServiceUUID {
                peripheral.discoverCharacteristics([batLevelUUID], for: s)
            } else if s.uuid == ff00ServiceUUID {
                hasFF00 = true
                peripheral.discoverCharacteristics([ff01CharUUID], for: s)
            }
        }
        if !hasFF00 {
            print("Peripheral does not expose FF00; skipping.")
            central.cancelPeripheralConnection(peripheral)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        if let error = error {
            print("Characteristic discovery error on \(service.uuid): \(error.localizedDescription)")
            return
        }
        guard let chars = service.characteristics else { return }
        for c in chars {
            if service.uuid == disServiceUUID || (service.uuid == batServiceUUID && c.uuid == batLevelUUID) {
                disReadChars.append(c)
                pendingDisReads += 1
                peripheral.readValue(for: c)
            } else if service.uuid == ff00ServiceUUID && c.uuid == ff01CharUUID {
                ff01 = c
            }
        }
        maybeBeginOtaQueries(peripheral)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        if let error = error {
            print("Read error on \(characteristic.uuid): \(error.localizedDescription)")
            if characteristic.service?.uuid == disServiceUUID || characteristic.service?.uuid == batServiceUUID {
                pendingDisReads = max(0, pendingDisReads - 1)
                maybeBeginOtaQueries(peripheral)
            }
            return
        }
        let data = characteristic.value ?? Data()

        if characteristic.service?.uuid == disServiceUUID {
            disValues[characteristic.uuid] = data
            pendingDisReads = max(0, pendingDisReads - 1)
            maybeBeginOtaQueries(peripheral)
            return
        }
        if characteristic.uuid == batLevelUUID {
            batteryLevel = data.first
            pendingDisReads = max(0, pendingDisReads - 1)
            maybeBeginOtaQueries(peripheral)
            return
        }
        if characteristic.uuid == ff01CharUUID {
            if step != .idle && step != .done && !data.isEmpty && !data.allSatisfy({ $0 == 0 }) {
                lastNotifyByStep[step] = data
                readTimer?.invalidate()
                handleOtaReply(peripheral, data: data)
            }
        }
    }

    private func disString(_ uuid: CBUUID) -> String {
        guard let d = disValues[uuid] else { return "<missing>" }
        if uuid == CBUUID(string: "2A50") {
            return hex(d)
        }
        return String(data: d, encoding: .utf8)?.trimmingCharacters(in: .controlCharacters) ?? hex(d)
    }

    private func maybeBeginOtaQueries(_ peripheral: CBPeripheral) {
        guard step == .idle, pendingDisReads == 0, let ff01 = ff01 else { return }

        print("\n=== Device Information (180A) ===")
        for (uuid, label) in disChars {
            print("  \(label) (\(uuid.uuidString)): \(disString(uuid))")
        }
        if let bat = batteryLevel {
            print("  Battery (2A19): \(bat)%")
        }

        let model = disString(CBUUID(string: "2A24"))
        let swRev = disString(CBUUID(string: "2A28"))
        let matches = model.contains("PAR2801") || swRev.contains("K31_DEUK_02") || swRev.contains("K31")
        if !matches {
            print("WARNING: DIS does not match PAR2801 / K31 (model=\(model), sw=\(swRev)); skipping this device.")
            central.cancelPeripheralConnection(peripheral)
            return
        }

        foundTarget = true
        central.stopScan()
        scanTimer?.invalidate()

        if ff01.properties.contains(.notify) {
            peripheral.setNotifyValue(true, for: ff01)
        }

        print("\n=== Read-only OTA queries on FF01 ===")
        // Slight delay after enabling notify before sending 0x10 0x00.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            self?.sendCommand(peripheral, step: .sentInit10, bytes: [0x10, 0x00], label: "CMD_FW_OTA_INIT (10 00)")
        }
    }

    private func sendCommand(_ peripheral: CBPeripheral, step nextStep: Step, bytes: [UInt8], label: String) {
        guard let ff01 = ff01 else { finish(5) }
        step = nextStep
        let payload = Data(bytes)
        print("\n-> \(label): \(hex(payload))")
        peripheral.writeValue(payload, for: ff01, type: .withResponse)

        // Fallback explicit read in case replies aren't pushed via notify.
        readTimer?.invalidate()
        readTimer = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: false) { [weak self] _ in
            guard let self = self, self.step == nextStep, self.lastNotifyByStep[nextStep] == nil else { return }
            peripheral.readValue(for: ff01)
            // Safety timeout if device never replies with non-zero bytes.
            self.readTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: false) { [weak self] _ in
                guard let self = self, self.step == nextStep else { return }
                print("<- TIMEOUT / no non-zero reply for \(label)")
                self.step = .done
                self.finish(6)
            }
        }
    }

    private func handleOtaReply(_ peripheral: CBPeripheral, data: Data) {
        let bytes = [UInt8](data)
        print("<- Reply (\(bytes.count) B): \(hex(data))")

        switch step {
        case .sentInit10:
            if bytes.count == 4 && bytes[0] == 0x0E && bytes[1] == 0x02 && bytes[2] == 0x10 && bytes[3] == 0x00 {
                print("   OK: OTA init confirmed (0e 02 10 00)")
                sendCommand(peripheral, step: .sentInfo23, bytes: [0x23, 0x00], label: "CMD_FW_GET_INFO (23 00)")
            } else {
                print("   UNEXPECTED reply to 0x10; stopping safely.")
                step = .done
                finish(7)
            }

        case .sentInfo23:
            if bytes.count == 11 && bytes[0] == 0x0E && bytes[1] == 0x09 && bytes[2] == 0x23 && bytes[3] == 0x00 {
                let verBytes = bytes[4..<9].filter { $0 != 0 }
                let ver = String(bytes: verBytes, encoding: .ascii) ?? "<non-ascii>"
                let csum = u16le(bytes, 9)
                print(String(format: "   Version: \"%@\", sum16: 0x%04X (%u)", ver, csum, csum))
                let sz = targetFWSize
                let cmd27: [UInt8] = [
                    0x27,
                    UInt8(sz & 0xFF),
                    UInt8((sz >> 8) & 0xFF),
                    UInt8((sz >> 16) & 0xFF),
                    UInt8((sz >> 24) & 0xFF),
                    0x00,
                ]
                sendCommand(
                    peripheral,
                    step: .sentInitNew27,
                    bytes: cmd27,
                    label: "CMD_FW_OTA_INIT_NEW (fw_size=\(targetFWSize))"
                )
            } else {
                print("   UNEXPECTED reply to 0x23; stopping safely.")
                step = .done
                finish(7)
            }

        case .sentInitNew27:
            print("\n=== Parsed 0x27 OtaState ===")
            if bytes.count == 18 && bytes[0] == 0x0E && bytes[1] == 0x10 && bytes[2] == 0x27 {
                let status = bytes[3]
                let newFlow = bytes[4]
                let offset = u16le(bytes, 5)
                let checksum = u16le(bytes, 7)
                let maxObj = u32le(bytes, 9)
                let mtu = u16le(bytes, 13)
                let prn = u16le(bytes, 15)
                let spec = bytes[17]
                print("  status:            \(status) (\(status == 0 ? "OK" : "ERROR"))")
                print("  new_flow:          \(newFlow) (\(newFlow == 1 ? "new flow selected" : "legacy/unexpected"))")
                print("  offset:            \(offset) bytes")
                print(String(format: "  checksum:          0x%04X (%u)", checksum, checksum))
                print("  max_object_size:   \(maxObj) bytes")
                print("  mtu_size:          \(mtu) bytes")
                print("  prn_threshold:     \(prn)")
                print("  spec_check_result: \(spec) = \(specCheckName(spec))")
            } else {
                print("  UNEXPECTED frame length/envelope (expected 18 bytes starting with 0e 10 27).")
                print("  Raw bytes: \(hex(data))")
            }
            print("\nPreflight complete. No firmware data was written.")
            step = .done
            finish(0)

        default:
            break
        }
    }
}

let probe = PreflightProbe()
probe.start()
RunLoop.main.run()
