import CoreBluetooth
import Foundation

// Single-shot macOS CoreBluetooth JSON bridge for live K31_MOD configuration over FF01.
// Subcommands:
//   --read-all
//   --write-config <94-byte-hex> (also accepts legacy 62-byte-hex on v6)
//   --save
//   --rates [seconds]   (K31_MOD_11+: Bluetooth interval and trackpad reports per second; default 20)
//   --reset
//   --channel <0|1|2>
//   --rollback [--expected-rev <str>] [--expected-sum16 <hex>]
//   --self-test
// Optional device filters (for any subcommand):
//   --uuid <UUID>
//   --name <substring>

private let ff00UUID = CBUUID(string: "FF00")
private let ff01UUID = CBUUID(string: "FF01")
private let disUUID  = CBUUID(string: "180A")
private let swRevUUID = CBUUID(string: "2A28")

private func hex(_ bytes: [UInt8]) -> String {
    bytes.map { String(format: "%02x", $0) }.joined()
}

private func parseHex(_ s: String) -> [UInt8]? {
    let clean = s.filter { !$0.isWhitespace && $0 != ":" && $0 != "-" }
    guard clean.count % 2 == 0 else { return nil }
    var out: [UInt8] = []
    out.reserveCapacity(clean.count / 2)
    var idx = clean.startIndex
    while idx < clean.endIndex {
        let next = clean.index(idx, offsetBy: 2)
        guard let b = UInt8(clean[idx..<next], radix: 16) else { return nil }
        out.append(b)
        idx = next
    }
    return out
}

private func crc16CCITT(_ data: [UInt8]) -> UInt16 {
    var crc: UInt16 = 0xFFFF
    for byte in data {
        crc ^= UInt16(byte) << 8
        for _ in 0..<8 {
            if (crc & 0x8000) != 0 {
                crc = (crc << 1) ^ 0x1021
            } else {
                crc <<= 1
            }
        }
    }
    return crc
}

private func emitJSON(_ obj: [String: Any], exitCode: Int32 = 0) -> Never {
    if let data = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]),
       let str = String(data: data, encoding: .utf8) {
        print(str)
    } else {
        print("{\"ok\":false,\"error\":\"json_encode_failed\"}")
    }
    fflush(stdout)
    exit(exitCode)
}

enum BridgeMode {
    case readAll
    case watchGestures
    case rates(Double)
    case writeConfig([UInt8])
    case save
    case reset
    case channel(UInt8)
    case rollback
}

enum RollbackPhase {
    case none
    case waitingReboot
    case reconnecting
}

private func parseFwInfo23(_ r: [UInt8]) -> (ver: String, sum16: UInt16)? {
    guard r.count >= 11, r[0] == 0x0E, r[2] == 0x23, r[3] == 0x00 else { return nil }
    let verBytes = Array(r[4..<9])
    let ver = String(bytes: verBytes, encoding: .utf8)?.trimmingCharacters(in: .controlCharacters) ?? ""
    let sum16 = UInt16(r[9]) | (UInt16(r[10]) << 8)
    return (ver, sum16)
}

/// Strictly verify that the keyboard actually booted the target bank.
/// Because 0x35 updates the flash header before reboot, 0x23 can change even if 0x22 failed
/// to reboot the MCU — so the running 0x2A28 revision MUST be non-empty and changed/matching
/// in addition to the 0x23 checksum check.
private func verifyRollbackResult(
    beforeSwRev: String,
    beforeSum16: UInt16,
    afterSwRev: String,
    afterSum16: UInt16,
    expectedRev: String?,
    expectedSum16: UInt16?
) -> Bool {
    guard !beforeSwRev.isEmpty, !afterSwRev.isEmpty else { return false }
    let revOK: Bool
    if let expRev = expectedRev {
        revOK = (afterSwRev == expRev)
    } else {
        revOK = (afterSwRev != beforeSwRev)
    }
    let sumOK: Bool
    if let expSum = expectedSum16 {
        sumOK = (afterSum16 == expSum)
    } else {
        sumOK = (afterSum16 != beforeSum16)
    }
    return revOK && sumOK
}

private func runSelfTests() -> Never {
    // 1. Unrebooted device: 0x23 changed (flash header updated) while running 0x2A28 stayed K31_STG1_05 -> MUST FAIL
    assert(!verifyRollbackResult(
        beforeSwRev: "K31_STG1_05", beforeSum16: 0x8CE2,
        afterSwRev: "K31_STG1_05", afterSum16: 0xD0F3,
        expectedRev: nil, expectedSum16: nil
    ))
    assert(!verifyRollbackResult(
        beforeSwRev: "K31_STG1_05", beforeSum16: 0x8CE2,
        afterSwRev: "K31_STG1_05", afterSum16: 0xD0F3,
        expectedRev: "K31_DEUK_02", expectedSum16: 0xD0F3
    ))
    // 2. Empty afterSwRev (DIS read failed) -> MUST FAIL
    assert(!verifyRollbackResult(
        beforeSwRev: "K31_STG1_05", beforeSum16: 0x8CE2,
        afterSwRev: "", afterSum16: 0xD0F3,
        expectedRev: nil, expectedSum16: nil
    ))
    // 3. Revision changed, checksum did not -> MUST FAIL
    assert(!verifyRollbackResult(
        beforeSwRev: "K31_STG1_05", beforeSum16: 0x8CE2,
        afterSwRev: "K31_DEUK_02", afterSum16: 0x8CE2,
        expectedRev: nil, expectedSum16: nil
    ))
    // 4. Revision matches K31_DEUK_02, wrong checksum -> MUST FAIL
    assert(!verifyRollbackResult(
        beforeSwRev: "K31_STG1_05", beforeSum16: 0x8CE2,
        afterSwRev: "K31_DEUK_02", afterSum16: 0x1234,
        expectedRev: "K31_DEUK_02", expectedSum16: 0xD0F3
    ))
    // 5. Both K31_DEUK_02 and 0xD0F3 match -> PASS
    assert(verifyRollbackResult(
        beforeSwRev: "K31_STG1_05", beforeSum16: 0x8CE2,
        afterSwRev: "K31_DEUK_02", afterSum16: 0xD0F3,
        expectedRev: "K31_DEUK_02", expectedSum16: 0xD0F3
    ))
    assert(verifyRollbackResult(
        beforeSwRev: "K31_MOD_v05", beforeSum16: 0x8DE6,
        afterSwRev: "K31_DEUK_02", afterSum16: 0xD0F3,
        expectedRev: nil, expectedSum16: nil
    ))
    emitJSON(["ok": true, "self_test": "passed"])
}

final class K31Bridge: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    private let mode: BridgeMode
    private let filterUUID: UUID?
    private let filterName: String?
    private let expectedRev: String?
    private let expectedSum16: UInt16?
    private var central: CBCentralManager!
    private var active: CBPeripheral?
    private var ff01: CBCharacteristic?
    private var swRev: String = ""
    private var deviceName: String = ""
    private var pendingDisRead = false
    private var startedCommands = false
    private var scanTimer: Timer?
    private var cmdTimer: Timer?
    private var rebootTimer: Timer?
    private var done = false

    private var rollbackPhase: RollbackPhase = .none
    private var rollbackCommitted = false
    private var rollbackTargetUUID: UUID?
    private var beforeSwRev: String = ""
    private var beforeFwVer: String = ""
    private var beforeSum16: UInt16 = 0

    private var readHandler: (([UInt8]) -> Void)?
    private var pendingReadChar: CBCharacteristic?
    private var configBytes: [UInt8] = []
    private var statusBytes: [UInt8] = []

    init(
        mode: BridgeMode,
        filterUUID: UUID? = nil,
        filterName: String? = nil,
        expectedRev: String? = nil,
        expectedSum16: UInt16? = nil
    ) {
        self.mode = mode
        self.filterUUID = filterUUID
        self.filterName = filterName
        self.expectedRev = expectedRev
        self.expectedSum16 = expectedSum16
    }

    func start() {
        central = CBCentralManager(delegate: self, queue: .main)
    }

    private func matchesTarget(name: String, identifier: UUID) -> Bool {
        if rollbackPhase == .reconnecting, let target = rollbackTargetUUID {
            return identifier == target
        }
        if let u = filterUUID {
            return identifier == u
        }
        if let n = filterName {
            return name.lowercased().contains(n.lowercased())
        }
        return name.lowercased().contains("wirelesskeyboard")
    }

    private func fail(_ msg: String) {
        guard !done else { return }
        done = true
        scanTimer?.invalidate()
        cmdTimer?.invalidate()
        rebootTimer?.invalidate()
        if let p = active {
            central.cancelPeripheralConnection(p)
        }
        var payload: [String: Any] = ["ok": false, "error": msg]
        if rollbackCommitted {
            payload["committed"] = true
            payload["verified"] = false
            payload["before_sw_rev"] = beforeSwRev
            payload["before_sum16"] = String(format: "0x%04X", beforeSum16)
        }
        emitJSON(payload, exitCode: 1)
    }

    private func armTimeout(_ sec: TimeInterval, _ msg: String) {
        cmdTimer?.invalidate()
        cmdTimer = Timer.scheduledTimer(withTimeInterval: sec, repeats: false) { [weak self] _ in
            self?.fail(msg)
        }
    }

    private func findAndConnect(_ central: CBCentralManager, scanTimeout: TimeInterval) {
        let connected = central.retrieveConnectedPeripherals(withServices: [ff00UUID])
        if let p = connected.first(where: { matchesTarget(name: $0.name ?? "", identifier: $0.identifier) }) {
            deviceName = p.name ?? "WirelessKeyboard"
            connect(p)
            return
        }

        central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        scanTimer?.invalidate()
        scanTimer = Timer.scheduledTimer(withTimeInterval: scanTimeout, repeats: false) { [weak self] _ in
            guard let self = self else { return }
            self.central.stopScan()
            if self.active == nil {
                if self.rollbackPhase == .reconnecting {
                    self.fail("Rollback committed, but keyboard did not reappear within \(Int(scanTimeout))s to verify boot revision.")
                } else {
                    self.fail("No matching WirelessKeyboard (FF00) found. Make sure it is powered on and connected.")
                }
            }
        }
    }

    private func beginRollbackReconnect() {
        guard rollbackPhase == .waitingReboot, !done else { return }
        rollbackPhase = .reconnecting
        rebootTimer?.invalidate()
        cmdTimer?.invalidate()
        active = nil
        ff01 = nil
        swRev = ""
        pendingDisRead = false
        startedCommands = false
        armTimeout(18.0, "Rollback committed, but timed out reconnecting to verify boot revision.")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self = self, !self.done, self.rollbackPhase == .reconnecting else { return }
            self.findAndConnect(self.central, scanTimeout: 12.0)
        }
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            break
        case .unauthorized:
            fail("Bluetooth permission denied for Terminal / Python host.")
        case .poweredOff:
            fail("Bluetooth is turned off.")
        default:
            return
        }

        findAndConnect(central, scanTimeout: 8.0)
    }

    func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        let localName = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? ""
        let name = !localName.isEmpty ? localName : (peripheral.name ?? "")
        guard matchesTarget(name: name, identifier: peripheral.identifier) else { return }
        guard active == nil else { return }
        deviceName = name.isEmpty ? (peripheral.name ?? "WirelessKeyboard") : name
        central.stopScan()
        scanTimer?.invalidate()
        connect(peripheral)
    }

    private func connect(_ p: CBPeripheral) {
        active = p
        p.delegate = self
        armTimeout(8.0, "Timed out connecting to \(deviceName).")
        central.connect(p, options: nil)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        armTimeout(6.0, "Timed out discovering FF00/180A services.")
        peripheral.discoverServices([ff00UUID, disUUID])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        fail("Connection failed: \(error?.localizedDescription ?? "unknown")")
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        if rollbackPhase == .waitingReboot {
            if active == nil || peripheral === active {
                beginRollbackReconnect()
            }
            return
        }
        // Ignore stale disconnect callbacks from the pre-reboot peripheral
        if let cur = active, peripheral !== cur {
            return
        }
        if active == nil && rollbackPhase == .reconnecting {
            return
        }
        if !done {
            fail("Disconnected unexpectedly: \(error?.localizedDescription ?? "none")")
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard error == nil, let services = peripheral.services else {
            fail("Service discovery failed: \(error?.localizedDescription ?? "none")")
            return
        }
        guard let ff00 = services.first(where: { $0.uuid == ff00UUID }) else {
            fail("Service FF00 not found.")
            return
        }
        peripheral.discoverCharacteristics([ff01UUID], for: ff00)
        if let dis = services.first(where: { $0.uuid == disUUID }) {
            pendingDisRead = true
            peripheral.discoverCharacteristics([swRevUUID], for: dis)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        if service.uuid == disUUID {
            if let sw = service.characteristics?.first(where: { $0.uuid == swRevUUID }) {
                peripheral.readValue(for: sw)
            } else {
                pendingDisRead = false
                maybeStart(peripheral)
            }
            return
        }
        guard service.uuid == ff00UUID,
              let c = service.characteristics?.first(where: { $0.uuid == ff01UUID }) else {
            fail("Characteristic FF01 not found.")
            return
        }
        ff01 = c
        maybeStart(peripheral)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        if characteristic.uuid == swRevUUID {
            pendingDisRead = false
            if let d = characteristic.value, let s = String(data: d, encoding: .utf8) {
                swRev = s.trimmingCharacters(in: .controlCharacters)
            }
            maybeStart(peripheral)
            return
        }
        guard characteristic.uuid == ff01UUID else { return }
        cmdTimer?.invalidate()
        if let error = error {
            fail("FF01 read error: \(error.localizedDescription)")
            return
        }
        let bytes = [UInt8](characteristic.value ?? Data())
        if let h = readHandler {
            readHandler = nil
            h(bytes)
        }
    }

    private func maybeStart(_ peripheral: CBPeripheral) {
        guard !startedCommands, !pendingDisRead, let c = ff01 else { return }
        startedCommands = true
        // Unlock FF01 session (required by OTA dispatcher gate 0x2000390C)
        query(peripheral, c, cmd: [0x10, 0x00]) { [weak self] r10 in
            guard let self = self else { return }
            guard r10 == [0x0E, 0x02, 0x10, 0x00] else {
                self.fail("Unexpected 0x10 unlock reply: \(hex(r10))")
                return
            }
            self.dispatchMode(peripheral, c)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        guard characteristic.uuid == ff01UUID else { return }
        if let error = error {
            cmdTimer?.invalidate()
            pendingReadChar = nil
            fail("FF01 write error: \(error.localizedDescription)")
            return
        }
        if let c = pendingReadChar {
            pendingReadChar = nil
            peripheral.readValue(for: c)
        }
    }

    private func query(_ peripheral: CBPeripheral, _ c: CBCharacteristic, cmd: [UInt8], completion: @escaping ([UInt8]) -> Void) {
        readHandler = completion
        pendingReadChar = c
        armTimeout(4.0, "Timed out waiting for reply to opcode 0x\(String(format: "%02x", cmd.first ?? 0)).")
        peripheral.writeValue(Data(cmd), for: c, type: .withResponse)
    }

    private func dispatchMode(_ peripheral: CBPeripheral, _ c: CBCharacteristic) {
        switch mode {
        case .watchGestures:
            guard swRev.hasPrefix("K31_MOD_v") else {
                fail("Expected full K31_MOD_v* firmware (got \(swRev)).")
                return
            }
            let statusPage: UInt8 = (swRev.hasPrefix("K31_MOD_v7") || swRev.hasPrefix("K31_MOD_v8")) ? 4 : 6
            print("Gesture monitor armed for 90 seconds (status page \(statusPage)).")
            fflush(stdout)
            watchGestures(peripheral, c, statusPage: statusPage, deadline: .now() + 90, lastCount: nil)
        case .rates(let seconds):
            guard let version = Int(swRev.replacingOccurrences(of: "K31_MOD_v", with: "")), version >= 11 else {
                fail("Rates need K31_MOD_v11 or later (got \(swRev)).")
                return
            }
            print("Keep one finger moving on the trackpad for \(Int(seconds)) seconds.")
            fflush(stdout)
            watchRates(peripheral, c, deadline: .now() + seconds, last: nil, samples: [])
        case .readAll:
            readPages(peripheral, c, page: 0, totalConfigPages: 6)
        case .writeConfig(let bodyBytes):
            writeChunks(peripheral, c, bytes: bodyBytes, offset: 0)
        case .save:
            query(peripheral, c, cmd: [0x32]) { [weak self] r in
                guard let self = self else { return }
                guard r.count >= 6, r[0] == 0x0E, r[2] == 0x32, r[3] == 0x00 else {
                    self.fail("Save failed (reply \(hex(r))). Is the custom firmware installed?")
                    return
                }
                let crc = UInt16(r[4]) | (UInt16(r[5]) << 8)
                self.done = true
                self.central.cancelPeripheralConnection(peripheral)
                emitJSON([
                    "ok": true,
                    "crc16": String(format: "0x%04X", crc),
                    "device": self.deviceName,
                    "sw_rev": self.swRev,
                ])
            }
        case .reset:
            query(peripheral, c, cmd: [0x33]) { [weak self] r in
                guard let self = self else { return }
                guard r.count >= 4, r[0] == 0x0E, r[2] == 0x33, r[3] == 0x00 else {
                    self.fail("Reset failed (reply \(hex(r))). Is the custom firmware installed?")
                    return
                }
                self.done = true
                self.central.cancelPeripheralConnection(peripheral)
                emitJSON(["ok": true, "device": self.deviceName, "sw_rev": self.swRev])
            }
        case .channel(let ch):
            query(peripheral, c, cmd: [0x34, ch]) { [weak self] r in
                guard let self = self else { return }
                guard r.count >= 5, r[0] == 0x0E, r[2] == 0x34, r[3] == 0x00 else {
                    self.fail("Channel switch failed (reply \(hex(r))).")
                    return
                }
                self.done = true
                self.central.cancelPeripheralConnection(peripheral)
                emitJSON(["ok": true, "channel": Int(ch)])
            }
        case .rollback:
            if rollbackPhase == .reconnecting {
                query(peripheral, c, cmd: [0x23, 0x00]) { [weak self] r23 in
                    guard let self = self else { return }
                    guard let info = parseFwInfo23(r23) else {
                        self.fail("Rollback reconnected, but 0x23 info reply was invalid (\(hex(r23))).")
                        return
                    }
                    let afterSwRev = self.swRev
                    let afterSumHex = String(format: "0x%04X", info.sum16)
                    let beforeSumHex = String(format: "0x%04X", self.beforeSum16)
                    let verified = verifyRollbackResult(
                        beforeSwRev: self.beforeSwRev,
                        beforeSum16: self.beforeSum16,
                        afterSwRev: afterSwRev,
                        afterSum16: info.sum16,
                        expectedRev: self.expectedRev,
                        expectedSum16: self.expectedSum16
                    )
                    guard verified else {
                        self.fail("Rollback verification failed: running firmware did not boot expected target (before: \(self.beforeSwRev)/\(beforeSumHex), after: \(afterSwRev)/\(afterSumHex)).")
                        return
                    }
                    self.done = true
                    self.cmdTimer?.invalidate()
                    self.central.cancelPeripheralConnection(peripheral)
                    emitJSON([
                        "ok": true,
                        "rolled_back": true,
                        "verified": true,
                        "device": self.deviceName,
                        "uuid": peripheral.identifier.uuidString,
                        "before_sw_rev": self.beforeSwRev,
                        "after_sw_rev": afterSwRev,
                        "before_fw_ver": self.beforeFwVer,
                        "after_fw_ver": info.ver,
                        "before_sum16": beforeSumHex,
                        "after_sum16": afterSumHex,
                    ])
                }
                return
            }

            guard !self.swRev.isEmpty else {
                self.fail("Cannot verify rollback without reading pre-rollback 0x2A28 software revision.")
                return
            }
            // Capture current revision, checksum, and exact peripheral UUID before committing rollback
            query(peripheral, c, cmd: [0x23, 0x00]) { [weak self] r23 in
                guard let self = self else { return }
                guard let info = parseFwInfo23(r23) else {
                    self.fail("Failed to read current firmware info (0x23 reply \(hex(r23))) before rollback.")
                    return
                }
                self.rollbackTargetUUID = peripheral.identifier
                self.beforeSwRev = self.swRev
                self.beforeFwVer = info.ver
                self.beforeSum16 = info.sum16
                self.query(peripheral, c, cmd: [0x35, 0xA5, 0x5A]) { [weak self] r in
                    guard let self = self else { return }
                    guard r.count >= 4, r[0] == 0x0E, r[2] == 0x35, r[3] == 0x00 else {
                        self.fail("Rollback rejected (reply \(hex(r))). Inactive bank checksum failed or custom firmware not flashed.")
                        return
                    }
                    self.rollbackCommitted = true
                    self.rollbackPhase = .waitingReboot
                    self.cmdTimer?.invalidate()
                    // Direct MCU reset via [0x35, 0x5A, 0xA5] — bypasses stock 0x22 queue (which has 0 slots without 0x27)
                    peripheral.writeValue(Data([0x35, 0x5A, 0xA5]), for: c, type: .withoutResponse)
                    self.rebootTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: false) { [weak self] _ in
                        guard let self = self, self.rollbackPhase == .waitingReboot else { return }
                        self.active = nil
                        self.central.cancelPeripheralConnection(peripheral)
                        self.beginRollbackReconnect()
                    }
                }
            }
        }
    }

    private func watchGestures(_ peripheral: CBPeripheral, _ c: CBCharacteristic,
                               statusPage: UInt8, deadline: DispatchTime, lastCount: UInt16?) {
        guard .now() < deadline else {
            done = true
            central.cancelPeripheralConnection(peripheral)
            emitJSON(["ok": true, "capture": "complete"])
        }
        query(peripheral, c, cmd: [0x30, statusPage]) { [weak self] r in
            guard let self else { return }
            guard r.count == 19, r[0] == 0x0E, r[2] == 0x30 else {
                self.fail("Unexpected gesture status reply: \(hex(r)).")
                return
            }
            let count = UInt16(r[9]) | (UInt16(r[10]) << 8)
            if count != lastCount {
                let slot = r.count > 14 ? r[14] : 0xFF
                print(String(format: "time=%.2f count=%u gid=0x%02X sub=0x%02X slot=0x%02X flags=0x%02X os=%u",
                             Date().timeIntervalSince1970, count, r[7], r[8], slot, r[11], r[4]))
                fflush(stdout)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.005) { [weak self] in
                self?.watchGestures(peripheral, c, statusPage: statusPage, deadline: deadline, lastCount: count)
            }
        }
    }

    private func watchRates(_ peripheral: CBPeripheral, _ c: CBCharacteristic, deadline: DispatchTime,
                            last: (count: UInt8, time: DispatchTime)?, samples: [Double]) {
        query(peripheral, c, cmd: [0x30, 6]) { [weak self] r in
            guard let self else { return }
            guard r.count == 19, r[0] == 0x0E, r[2] == 0x30 else {
                self.fail("Unexpected status reply: \(hex(r)).")
                return
            }
            let now = DispatchTime.now()
            let interval = Double(UInt16(r[15]) | UInt16(r[16]) << 8) * 1.25
            var samples = samples
            if let last {
                // The counter is one byte: 0.5 s apart it can't wrap below 512 reports per second.
                let seconds = Double(now.uptimeNanoseconds - last.time.uptimeNanoseconds) / 1e9
                let rate = Double(r[18] &- last.count) / seconds
                samples.append(rate)
                print(String(format: "bluetooth=%.2f ms (%.0f/s) latency=%u trackpad=%.0f reports/s",
                             interval, interval > 0 ? 1000 / interval : 0, r[17], rate))
                fflush(stdout)
            }
            guard now < deadline else {
                self.done = true
                self.central.cancelPeripheralConnection(peripheral)
                let moving = samples.filter { $0 > 0 }.sorted()
                emitJSON([
                    "ok": true,
                    "bluetooth_interval_ms": interval,
                    "latency": Int(r[17]),
                    "trackpad_reports_per_s_max": moving.last ?? 0,
                    "trackpad_reports_per_s_median": moving.isEmpty ? 0 : moving[moving.count / 2],
                ])
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                self?.watchRates(peripheral, c, deadline: deadline, last: (r[18], now), samples: samples)
            }
        }
    }

    private func readPages(_ peripheral: CBPeripheral, _ c: CBCharacteristic, page: UInt8, totalConfigPages: UInt8) {
        query(peripheral, c, cmd: [0x30, page]) { [weak self] r in
            guard let self = self else { return }
            guard r.count == 19, r[0] == 0x0E, r[2] == 0x30 else {
                self.fail("Config read (page \(page)) returned unexpected reply (\(hex(r))). Is the custom firmware installed?")
                return
            }
            let payload = Array(r[3..<19])
            var expectedPages = totalConfigPages
            if page == 0 {
                // Schema <= 6 uses 4 config pages (64 B) + status page 4; Schema >= 7 uses 6 config pages (96 B) + status page 6.
                expectedPages = (payload[4] >= 7) ? 6 : 4
            }
            if page < expectedPages {
                self.configBytes.append(contentsOf: payload)
                self.readPages(peripheral, c, page: page + 1, totalConfigPages: expectedPages)
            } else {
                self.statusBytes = payload
                self.finishReadAll(peripheral)
            }
        }
    }

    private func finishReadAll(_ peripheral: CBPeripheral) {
        guard (configBytes.count == 96 || configBytes.count == 64), statusBytes.count == 16 else {
            fail("Incomplete config/status payload (\(configBytes.count) B).")
            return
        }
        let bodyLen = configBytes.count - 2
        let body = Array(configBytes[0..<bodyLen])
        let storedCRC = UInt16(configBytes[bodyLen]) | (UInt16(configBytes[bodyLen + 1]) << 8)
        let calcCRC = crc16CCITT(body)
        let version = Int(configBytes[4])
        let flags = configBytes[5]
        let latency = Int(configBytes[6])
        let rawGain = Int(configBytes[7])
        let pointerGain = (rawGain >= 4 && rawGain <= 16) ? rawGain : 4
        var gestures: [[String: Int]] = []
        var iosGestures: [[String: Int]] = []
        for slot in 0..<12 {
            let base = 8 + slot * 2
            gestures.append([
                "slot": slot,
                "mod": Int(configBytes[base]),
                "key": Int(configBytes[base + 1]),
            ])
            let iosBase = 32 + slot * 2
            iosGestures.append([
                "slot": slot,
                "mod": Int(configBytes[iosBase]),
                "key": Int(configBytes[iosBase + 1]),
            ])
        }

        let defaultTouchBar: [(Int, Int)] = [
            (0x00, 0x29), (0xFF, 0x02), (0xFE, 0x08), (0x08, 0x2C),
            (0xFF, 0x09), (0xFF, 0x08), (0xFF, 0x00), (0xFF, 0x06),
            (0xFF, 0x07), (0xFF, 0x05), (0xFF, 0x0A), (0xFF, 0x0C), (0xFF, 0x0B),
        ]
        var iosTouchBar: [[String: Int]] = []
        for zone in 0..<13 {
            if configBytes.count >= 96 {
                let base = 0x38 + zone * 2
                iosTouchBar.append([
                    "slot": zone,
                    "mod": Int(configBytes[base]),
                    "key": Int(configBytes[base + 1]),
                ])
            } else {
                iosTouchBar.append([
                    "slot": zone,
                    "mod": defaultTouchBar[zone].0,
                    "key": defaultTouchBar[zone].1,
                ])
            }
        }

        var macPinch: [[String: Int]] = []
        var iosPinch: [[String: Int]] = []
        let defaultPinch = [(0x08, 0x2E), (0x08, 0x2D)]
        for dir in 0..<2 {
            if configBytes.count >= 96 {
                let macBase = 0x52 + dir * 2
                let iosBase = 0x56 + dir * 2
                macPinch.append(["slot": dir, "mod": Int(configBytes[macBase]), "key": Int(configBytes[macBase + 1])])
                iosPinch.append(["slot": dir, "mod": Int(configBytes[iosBase]), "key": Int(configBytes[iosBase + 1])])
            } else {
                macPinch.append(["slot": dir, "mod": defaultPinch[dir].0, "key": defaultPinch[dir].1])
                iosPinch.append(["slot": dir, "mod": defaultPinch[dir].0, "key": defaultPinch[dir].1])
            }
        }

        let sysNames = [0: "Windows", 1: "Android", 2: "iPad", 3: "macOS", 4: "iPhone", 5: "ChromeOS"]
        let sysId = Int(statusBytes[1])
        let gc = Int(UInt16(statusBytes[6]) | (UInt16(statusBytes[7]) << 8))
        let lastSlot = statusBytes.count > 11 ? statusBytes[11] : 0xFF

        done = true
        central.cancelPeripheralConnection(peripheral)
        emitJSON([
            "ok": true,
            "device": deviceName,
            "sw_rev": swRev,
            "config_hex": hex(body),
            "crc_valid": storedCRC == calcCRC,
            "crc16": String(format: "0x%04X", storedCRC),
            "config": [
                "version": version,
                "flags": Int(flags),
                "mac_gestures": (flags & 0x01) != 0,
                "iphone_ipad_mode": (flags & 0x02) != 0,
                "swap_alt_cmd": (flags & 0x04) != 0,
                "ch3_enabled": (flags & 0x08) != 0,
                "ios_gestures_enabled": (flags & 0x10) != 0,
                "ios_touchbar_enabled": version >= 7 ? ((flags & 0x20) != 0) : false,
                "slave_latency": latency,
                "pointer_gain": pointerGain,
                "gestures": gestures,
                "ios_gestures": iosGestures,
                "ios_touchbar": iosTouchBar,
                "mac_pinch": macPinch,
                "ios_pinch": iosPinch,
            ],
            "status": [
                "system_type": sysId,
                "system_name": sysNames[sysId] ?? "Unknown(\(sysId))",
                "channel": Int(statusBytes[2]),
                "battery": Int(statusBytes[3]),
                "last_gid": String(format: "0x%02X", statusBytes[4]),
                "last_gsub": String(format: "0x%02X", statusBytes[5]),
                "last_slot": String(format: "0x%02X", lastSlot),
                "gesture_count": gc,
                "link_interval_ms": Double(UInt16(statusBytes[12]) | UInt16(statusBytes[13]) << 8) * 1.25,
            ],
        ])
    }

    private func writeChunks(_ peripheral: CBPeripheral, _ c: CBCharacteristic, bytes: [UInt8], offset: Int) {
        if offset >= bytes.count {
            done = true
            central.cancelPeripheralConnection(peripheral)
            emitJSON(["ok": true, "written": bytes.count])
        }
        let end = min(offset + 12, bytes.count)
        let chunk = Array(bytes[offset..<end])
        let cmd: [UInt8] = [0x31, UInt8(offset), UInt8(chunk.count)] + chunk
        query(peripheral, c, cmd: cmd) { [weak self] r in
            guard let self = self else { return }
            guard r.count >= 4, r[0] == 0x0E, r[2] == 0x31, r[3] == 0x00 else {
                self.fail("Write chunk offset \(offset) failed (reply \(hex(r))).")
                return
            }
            self.writeChunks(peripheral, c, bytes: bytes, offset: end)
        }
    }
}

let rawArgs = Array(CommandLine.arguments.dropFirst())
var filterUUID: UUID?
var filterName: String?
var expectedRev: String?
var expectedSum16: UInt16?
var args: [String] = []
var idx = 0
while idx < rawArgs.count {
    let a = rawArgs[idx]
    if a == "--uuid" {
        guard idx + 1 < rawArgs.count, let u = UUID(uuidString: rawArgs[idx + 1]) else {
            emitJSON(["ok": false, "error": "Missing or invalid --uuid value."], exitCode: 2)
        }
        filterUUID = u
        idx += 2
    } else if a == "--name" {
        guard idx + 1 < rawArgs.count, !rawArgs[idx + 1].isEmpty else {
            emitJSON(["ok": false, "error": "Missing --name value."], exitCode: 2)
        }
        filterName = rawArgs[idx + 1]
        idx += 2
    } else if a == "--expected-rev" {
        guard idx + 1 < rawArgs.count, !rawArgs[idx + 1].isEmpty else {
            emitJSON(["ok": false, "error": "Missing --expected-rev value."], exitCode: 2)
        }
        expectedRev = rawArgs[idx + 1]
        idx += 2
    } else if a == "--expected-sum16" {
        guard idx + 1 < rawArgs.count else {
            emitJSON(["ok": false, "error": "Missing --expected-sum16 value."], exitCode: 2)
        }
        let clean = rawArgs[idx + 1].lowercased().replacingOccurrences(of: "0x", with: "")
        guard let s = UInt16(clean, radix: 16) else {
            emitJSON(["ok": false, "error": "Invalid --expected-sum16 hex value."], exitCode: 2)
        }
        expectedSum16 = s
        idx += 2
    } else {
        args.append(a)
        idx += 1
    }
}

if args == ["--self-test"] {
    runSelfTests()
}

let mode: BridgeMode
if args == ["--watch-gestures"], filterUUID != nil {
    mode = .watchGestures
} else if args.first == "--rates", args.count == 1 || (args.count == 2 && (Double(args[1]) ?? 0) >= 1) {
    mode = .rates(args.count == 2 ? Double(args[1])! : 20)
} else if args == ["--read-all"] {
    mode = .readAll
} else if args.count == 2, args[0] == "--write-config", let b = parseHex(args[1]), (b.count == 94 || b.count == 62) {
    mode = .writeConfig(b)
} else if args == ["--save"] {
    mode = .save
} else if args == ["--reset"] {
    mode = .reset
} else if args == ["--rollback"] {
    mode = .rollback
} else if args.count == 2, args[0] == "--channel", let ch = UInt8(args[1]), ch <= 2 {
    mode = .channel(ch)
} else {
    emitJSON([
        "ok": false,
        "error": "Usage: k31_ble_bridge [--uuid <UUID>|--name <substr>] --read-all | --write-config <94-byte-hex> | --save | --rates [seconds] | --reset | --channel <0|1|2> | --rollback [--expected-rev <str>] [--expected-sum16 <hex>] | --self-test",
    ], exitCode: 2)
}

let bridge = K31Bridge(
    mode: mode,
    filterUUID: filterUUID,
    filterName: filterName,
    expectedRev: expectedRev,
    expectedSum16: expectedSum16
)
bridge.start()
RunLoop.main.run()
