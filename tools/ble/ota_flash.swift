import CoreBluetooth
import Foundation

// Native macOS CoreBluetooth OTA updater for PixArt PAR28xx (service FF00, char FF01).
// Implements the vendor OTA protocol flow:
//   0x10 -> 0x23 -> 0x27 -> [0x25, WNR payload, 0x17]* -> 0x18 -> 0x22
// Defaults to --dry-run (read-only verification) unless --confirm-flash is passed.

private let disServiceUUID = CBUUID(string: "180A")
private let batServiceUUID = CBUUID(string: "180F")
private let ff00ServiceUUID = CBUUID(string: "FF00")
private let ff01CharUUID = CBUUID(string: "FF01")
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

private let otaNotifyOpcodes: Set<UInt8> = [0x17, 0x18, 0x25]

private func hex(_ data: Data) -> String {
    data.map { String(format: "%02x", $0) }.joined(separator: " ")
}

private func hex(_ bytes: [UInt8]) -> String {
    bytes.map { String(format: "%02x", $0) }.joined(separator: " ")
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

private func putU16le(_ v: UInt16) -> [UInt8] {
    [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF)]
}

private func putU32le(_ v: UInt32) -> [UInt8] {
    [
        UInt8(v & 0xFF),
        UInt8((v >> 8) & 0xFF),
        UInt8((v >> 16) & 0xFF),
        UInt8((v >> 24) & 0xFF),
    ]
}

private func sum16(_ bytes: ArraySlice<UInt8>) -> UInt16 {
    var acc: UInt32 = 0
    for b in bytes {
        acc = (acc + UInt32(b)) & 0xFFFF
    }
    return UInt16(acc)
}

private func sum16(_ data: [UInt8]) -> UInt16 {
    sum16(data[...])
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

struct OtaState {
    let status: UInt8
    let newFlow: UInt8
    let offset: UInt16
    let checksum: UInt16
    let maxObjectSize: UInt32
    let mtuSize: UInt16
    let prnThreshold: UInt16
    let specResult: UInt8
}

struct Config {
    let imagePath: String
    let confirmFlash: Bool
    let targetUUID: UUID?
    let expectedCurrentSum16: UInt16?
    let expectedCurrentRev: String?
    let expectedTargetRev: String?
    let version: String
    let pacingMs: Int
    let allowAny: Bool
}

private func isCommitAckSuccess(_ frame: [UInt8]) -> Bool {
    return frame.count == 4 && frame[0] == 0x18 && frame[1] == 0x00
}

private func verifyPostFlashBoot(
    beforeSwRev: String,
    afterSwRev: String,
    afterSum16: UInt16,
    expectedTargetSum16: UInt16,
    expectedTargetRev: String?,
    observedDisconnect: Bool
) -> Bool {
    guard observedDisconnect else { return false }
    guard !beforeSwRev.isEmpty, beforeSwRev != "<missing>" else { return false }
    guard !afterSwRev.isEmpty, afterSwRev != "<missing>" else { return false }
    // Always require running revision to change: 0x23 alone can reflect a pending flash header before reboot.
    guard afterSwRev != beforeSwRev else { return false }
    guard afterSum16 == expectedTargetSum16 else { return false }
    if let expRev = expectedTargetRev {
        return afterSwRev == expRev
    }
    return true
}

private func runSelfTests() -> Never {
    assert(!isCommitAckSuccess([0x18, 0x00, 0x00]))
    assert(!isCommitAckSuccess([0x18, 0xFF, 0x00, 0x00]))
    assert(isCommitAckSuccess([0x18, 0x00, 0x00, 0x00]))
    // Same-revision update MUST NOT pass (even when expectedTargetRev == beforeSwRev and sum16 matches!)
    assert(!verifyPostFlashBoot(
        beforeSwRev: "K31_DEUK_02", afterSwRev: "K31_DEUK_02",
        afterSum16: 0x7CF3, expectedTargetSum16: 0x7CF3, expectedTargetRev: "K31_DEUK_02",
        observedDisconnect: true
    ))
    assert(!verifyPostFlashBoot(
        beforeSwRev: "K31_DEUK_02", afterSwRev: "K31_DEUK_02",
        afterSum16: 0x7CF3, expectedTargetSum16: 0x7CF3, expectedTargetRev: nil,
        observedDisconnect: true
    ))
    // Missing disconnect MUST NOT pass
    assert(!verifyPostFlashBoot(
        beforeSwRev: "K31_DEUK_02", afterSwRev: "K31_STG1_07",
        afterSum16: 0x7CF3, expectedTargetSum16: 0x7CF3, expectedTargetRev: "K31_STG1_07",
        observedDisconnect: false
    ))
    // Empty revision or mismatched sum16 MUST NOT pass
    assert(!verifyPostFlashBoot(
        beforeSwRev: "K31_DEUK_02", afterSwRev: "",
        afterSum16: 0x7CF3, expectedTargetSum16: 0x7CF3, expectedTargetRev: nil,
        observedDisconnect: true
    ))
    assert(!verifyPostFlashBoot(
        beforeSwRev: "K31_DEUK_02", afterSwRev: "K31_STG1_07",
        afterSum16: 0xD0F3, expectedTargetSum16: 0x7CF3, expectedTargetRev: "K31_STG1_07",
        observedDisconnect: true
    ))
    // Valid reboot with disconnect + changed/matching rev + matching sum16 -> PASS
    assert(verifyPostFlashBoot(
        beforeSwRev: "K31_DEUK_02", afterSwRev: "K31_STG1_07",
        afterSum16: 0x7CF3, expectedTargetSum16: 0x7CF3, expectedTargetRev: "K31_STG1_07",
        observedDisconnect: true
    ))
    print("ota_flash self-test: PASS")
    exit(0)
}

private func printUsage() {
    print("""
    Usage: ota_flash <image.bin> [options]

    Options:
      --dry-run                         Read-only check: runs 0x10/0x23/0x27 and prints plan (default)
      --confirm-flash                   Perform OTA update, reset, and verify reboot (requires --uuid, --expected-current-rev, --expected-current-sum16)
      --uuid <UUID>                     Pin target CoreBluetooth peripheral UUID (required for --confirm-flash)
      --expected-current-sum16 <hex>    Require current 0x23 sum16 match (e.g. d0f3; required for --confirm-flash)
      --expected-current-rev <str>      Require current running 0x2A28 Software Rev match (e.g. K31_DEUK_02; required for --confirm-flash)
      --expected-target-rev <str>       Require post-reboot 0x2A28 Software Rev match (must differ from current rev)
      --version <str>                   Target version string for 0x18 (default: 1.0.1, max 5 ASCII)
      --pacing-ms <int>                 Delay between WNR payload fragments in ms (default: 10)
      --allow-any                       Allow matching FF00 peripherals without PAR2801/K31/B077T DIS
      --self-test                       Run offline commit/boot verification self-tests and exit
      -h, --help                        Show this help text and exit
    """)
}

private func parseArgs() -> Config {
    let args = Array(CommandLine.arguments.dropFirst())
    if args == ["--self-test"] {
        runSelfTests()
    }
    if args.isEmpty || args.contains("-h") || args.contains("--help") {
        printUsage()
        exit(args.isEmpty ? 1 : 0)
    }

    var imagePath: String?
    var confirmFlash = false
    var explicitDryRun = false
    var targetUUID: UUID?
    var expectedSum: UInt16?
    var expectedCurrentRev: String?
    var expectedTargetRev: String?
    var version = "1.0.1"
    var pacingMs = 10
    var allowAny = false

    var i = 0
    while i < args.count {
        let a = args[i]
        switch a {
        case "--dry-run":
            explicitDryRun = true
        case "--confirm-flash":
            confirmFlash = true
        case "--allow-any":
            allowAny = true
        case "--uuid":
            i += 1
            guard i < args.count, let u = UUID(uuidString: args[i]) else {
                fputs("ERROR: --uuid requires a valid CoreBluetooth UUID\n", stderr)
                exit(1)
            }
            targetUUID = u
        case "--expected-current-sum16":
            i += 1
            guard i < args.count else {
                fputs("ERROR: --expected-current-sum16 requires a value\n", stderr)
                exit(1)
            }
            var s = args[i].trimmingCharacters(in: .whitespacesAndNewlines)
            if s.lowercased().hasPrefix("0x") { s = String(s.dropFirst(2)) }
            guard let v = UInt16(s, radix: 16) else {
                fputs("ERROR: invalid hex sum16: \(args[i])\n", stderr)
                exit(1)
            }
            expectedSum = v
        case "--expected-current-rev":
            i += 1
            guard i < args.count, !args[i].isEmpty else {
                fputs("ERROR: --expected-current-rev requires a value\n", stderr)
                exit(1)
            }
            expectedCurrentRev = args[i]
        case "--expected-target-rev":
            i += 1
            guard i < args.count, !args[i].isEmpty else {
                fputs("ERROR: --expected-target-rev requires a value\n", stderr)
                exit(1)
            }
            expectedTargetRev = args[i]
        case "--version":
            i += 1
            guard i < args.count else {
                fputs("ERROR: --version requires a value\n", stderr)
                exit(1)
            }
            version = args[i]
        case "--pacing-ms":
            i += 1
            guard i < args.count, let v = Int(args[i]), v >= 0 else {
                fputs("ERROR: --pacing-ms requires a non-negative integer\n", stderr)
                exit(1)
            }
            pacingMs = v
        default:
            if a.hasPrefix("-") {
                fputs("ERROR: unknown option: \(a)\n", stderr)
                printUsage()
                exit(1)
            }
            if imagePath != nil {
                fputs("ERROR: unexpected extra positional argument: \(a)\n", stderr)
                exit(1)
            }
            imagePath = a
        }
        i += 1
    }

    guard let path = imagePath else {
        fputs("ERROR: missing <image.bin> path\n", stderr)
        printUsage()
        exit(1)
    }
    if confirmFlash && explicitDryRun {
        fputs("ERROR: cannot combine --dry-run and --confirm-flash\n", stderr)
        exit(1)
    }
    if confirmFlash {
        guard targetUUID != nil else {
            fputs("ERROR: --confirm-flash requires --uuid <UUID> to pin the intended keyboard.\n", stderr)
            exit(1)
        }
        guard expectedCurrentRev != nil else {
            fputs("ERROR: --confirm-flash requires --expected-current-rev (e.g. K31_DEUK_02) to protect Bank 1.\n", stderr)
            exit(1)
        }
        guard expectedSum != nil else {
            fputs("ERROR: --confirm-flash requires --expected-current-sum16 (e.g. 0xd0f3) to protect Bank 1.\n", stderr)
            exit(1)
        }
    }
    if let cur = expectedCurrentRev, let tgt = expectedTargetRev, cur == tgt {
        fputs("ERROR: --expected-target-rev (\"\(tgt)\") must differ from --expected-current-rev so reboot can be verified.\n", stderr)
        exit(1)
    }
    guard let vData = version.data(using: .ascii), vData.count <= 5 else {
        fputs("ERROR: --version must be at most 5 ASCII characters\n", stderr)
        exit(1)
    }

    return Config(
        imagePath: path,
        confirmFlash: confirmFlash,
        targetUUID: targetUUID,
        expectedCurrentSum16: expectedSum,
        expectedCurrentRev: expectedCurrentRev,
        expectedTargetRev: expectedTargetRev,
        version: version,
        pacingMs: pacingMs,
        allowAny: allowAny
    )
}

private enum OtaError: Error, CustomStringConvertible {
    case message(String)
    var description: String {
        switch self {
        case .message(let s): return s
        }
    }
}

final class BleOtaClient: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    private let config: Config
    private let firmware: [UInt8]
    private let fwSum16: UInt16

    private var central: CBCentralManager!
    private var candidateQueue: [CBPeripheral] = []
    private var seenIDs: Set<UUID> = []
    private var current: CBPeripheral?
    private var ff01: CBCharacteristic?
    private var pendingDisReads = 0
    private var disValues: [CBUUID: Data] = [:]
    private var batteryLevel: UInt8?
    private var foundTarget = false
    private var startedFlow = false
    private var exiting = false

    private enum VerifyPhase { case none, waitingReboot, reconnecting }
    private var verifyPhase: VerifyPhase = .none
    private var verifyTargetUUID: UUID?
    private var beforeSwRev: String = ""
    private var observedDisconnect = false
    private var rebootFallbackTimer: Timer?

    private var scanTimer: Timer?
    private var activeTimeout: Timer?

    // Separate waiters for GATT responses vs async OTA notifications (0x17, 0x18, 0x25).
    private var writeRespHandler: ((Result<Void, Error>) -> Void)?
    private var readRespHandler: ((Result<[UInt8], Error>) -> Void)?
    private var notifyEnabledHandler: ((Result<Void, Error>) -> Void)?
    private var wnrReadyHandler: (() -> Void)?

    private var notifyQueue: [([UInt8], Int)] = []
    private var notifyWaiter: (([UInt8], Int) -> Void)?
    private var payloadDispatchCounter = 0

    init(config: Config, firmware: [UInt8]) {
        self.config = config
        self.firmware = firmware
        self.fwSum16 = sum16(firmware)
        super.init()
    }

    func start() {
        let mode = config.confirmFlash ? "FLASH (writes firmware!)" : "DRY-RUN (read-only)"
        print("PixArt PAR28xx CoreBluetooth OTA tool — mode: \(mode)")
        print(String(format: "Image: %@ (%d B, sum16=0x%04X, version=\"%@\", pacing=%d ms)",
                     config.imagePath, firmware.count, fwSum16, config.version, config.pacingMs))
        if let u = config.targetUUID {
            print("Safety gate: pinned peripheral UUID == \(u.uuidString)")
        }
        if let exp = config.expectedCurrentSum16 {
            print(String(format: "Safety gate: require current device sum16 == 0x%04X", exp))
        }
        if let expRev = config.expectedCurrentRev {
            print("Safety gate: require current running 0x2A28 Software Rev == \"\(expRev)\"")
        }
        if let expTgt = config.expectedTargetRev {
            print("Post-flash gate: require rebooted 0x2A28 Software Rev == \"\(expTgt)\"")
        }
        central = CBCentralManager(delegate: self, queue: .main)
    }

    private func finish(_ code: Int32) {
        guard !exiting else { return }
        exiting = true
        scanTimer?.invalidate()
        activeTimeout?.invalidate()
        rebootFallbackTimer?.invalidate()
        if let p = current {
            central.cancelPeripheralConnection(p)
        }
        fflush(stdout)
        exit(code)
    }

    private func fail(_ message: String, code: Int32 = 1) {
        fputs("ERROR: \(message)\n", stderr)
        fflush(stderr)
        finish(code)
    }

    private func armTimeout(_ seconds: TimeInterval, label: String, onTimeout: @escaping () -> Void) {
        activeTimeout?.invalidate()
        activeTimeout = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
            guard self != nil else { return }
            onTimeout()
        }
        _ = label
    }

    private func clearTimeout() {
        activeTimeout?.invalidate()
        activeTimeout = nil
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            break
        case .unauthorized:
            fail("Bluetooth permission denied. Allow Terminal in System Settings -> Privacy & Security -> Bluetooth.", code: 2)
            return
        case .poweredOff:
            fail("Bluetooth is turned off.", code: 2)
            return
        default:
            print("Bluetooth state: \(central.state.rawValue) (waiting...)")
            return
        }

        let connected = central.retrieveConnectedPeripherals(withServices: [ff00ServiceUUID])
        if !connected.isEmpty {
            print("Found \(connected.count) connected peripheral(s) exposing FF00:")
            for p in connected {
                print("  - \(p.name ?? "<unnamed>") [\(p.identifier.uuidString)]")
                enqueue(p)
            }
        } else {
            print("No already-connected FF00 peripheral found; scanning (10s)...")
        }

        central.scanForPeripherals(withServices: [ff00ServiceUUID], options: nil)
        scanTimer = Timer.scheduledTimer(withTimeInterval: 10.0, repeats: false) { [weak self] _ in
            guard let self = self else { return }
            self.central.stopScan()
            if !self.foundTarget && self.current == nil && self.candidateQueue.isEmpty {
                self.fail("No matching FF00 peripheral found.", code: 3)
            }
        }
        connectNextIfIdle()
    }

    private func enqueue(_ p: CBPeripheral) {
        if let pinned = config.targetUUID, p.identifier != pinned {
            return
        }
        guard !seenIDs.contains(p.identifier) else { return }
        seenIDs.insert(p.identifier)
        candidateQueue.append(p)
    }

    private func connectNextIfIdle() {
        guard current == nil, !foundTarget, !candidateQueue.isEmpty else { return }
        let p = candidateQueue.removeFirst()
        current = p
        p.delegate = self
        disValues.removeAll()
        pendingDisReads = 0
        batteryLevel = nil
        ff01 = nil
        print("\nConnecting to \(p.name ?? "<unnamed>") [\(p.identifier.uuidString)]...")
        central.connect(p, options: nil)
    }

    func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        if verifyPhase == .reconnecting {
            guard peripheral.identifier == verifyTargetUUID, current == nil else { return }
            print("Re-discovered target [\(peripheral.identifier.uuidString)] after reboot; reconnecting...")
            central.stopScan()
            scanTimer?.invalidate()
            connectForVerify(peripheral)
            return
        }
        guard !seenIDs.contains(peripheral.identifier) else { return }
        print("Discovered FF00 advertiser: \(peripheral.name ?? "<unnamed>") [\(peripheral.identifier.uuidString)] RSSI=\(RSSI)")
        enqueue(peripheral)
        connectNextIfIdle()
    }

    private func connectForVerify(_ p: CBPeripheral) {
        current = p
        p.delegate = self
        disValues.removeAll()
        pendingDisReads = 0
        batteryLevel = nil
        ff01 = nil
        startedFlow = false
        armTimeout(10.0, label: "verify connect") { [weak self] in
            self?.fail("Timed out reconnecting to verify rebooted firmware.")
        }
        central.connect(p, options: nil)
    }

    private func beginPostFlashReconnect() {
        guard verifyPhase == .waitingReboot, !exiting else { return }
        verifyPhase = .reconnecting
        rebootFallbackTimer?.invalidate()
        clearTimeout()
        current = nil
        ff01 = nil
        startedFlow = false
        print("  Waiting 1.5s for reboot, then reconnecting to [\(verifyTargetUUID?.uuidString ?? "?")] to verify boot...")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self = self, !self.exiting, self.verifyPhase == .reconnecting, let targetID = self.verifyTargetUUID else { return }
            let connected = self.central.retrieveConnectedPeripherals(withServices: [ff00ServiceUUID])
            if let p = connected.first(where: { $0.identifier == targetID }) {
                self.connectForVerify(p)
                return
            }
            self.central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
            self.scanTimer?.invalidate()
            self.scanTimer = Timer.scheduledTimer(withTimeInterval: 15.0, repeats: false) { [weak self] _ in
                guard let self = self, self.current == nil else { return }
                self.central.stopScan()
                self.fail("Upgrade committed, but target keyboard did not reappear within 15s to verify boot.")
            }
        }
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
        guard !exiting else { return }
        if verifyPhase == .waitingReboot {
            if current == nil || peripheral === current {
                observedDisconnect = true
                beginPostFlashReconnect()
            }
            return
        }
        if verifyPhase == .reconnecting {
            if current == nil || peripheral !== current {
                return
            }
            fail("Disconnected during post-flash boot verification: \(error?.localizedDescription ?? "no error")", code: 4)
            return
        }
        if startedFlow {
            fail("BLE link disconnected during OTA: \(error?.localizedDescription ?? "no error")", code: 4)
            return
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
            print("Peripheral lacks FF00; skipping.")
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
                pendingDisReads += 1
                peripheral.readValue(for: c)
            } else if service.uuid == ff00ServiceUUID && c.uuid == ff01CharUUID {
                ff01 = c
            }
        }
        maybeStartOta(peripheral)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard characteristic.uuid == ff01CharUUID, let h = notifyEnabledHandler else { return }
        notifyEnabledHandler = nil
        clearTimeout()
        if let error = error {
            h(.failure(error))
        } else {
            h(.success(()))
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        guard characteristic.uuid == ff01CharUUID, let h = writeRespHandler else { return }
        writeRespHandler = nil
        clearTimeout()
        if let error = error {
            h(.failure(error))
        } else {
            h(.success(()))
        }
    }

    func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        if let h = wnrReadyHandler {
            wnrReadyHandler = nil
            clearTimeout()
            h()
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        if characteristic.service?.uuid == disServiceUUID {
            if error == nil, let d = characteristic.value { disValues[characteristic.uuid] = d }
            pendingDisReads = max(0, pendingDisReads - 1)
            maybeStartOta(peripheral)
            return
        }
        if characteristic.uuid == batLevelUUID {
            if error == nil, let d = characteristic.value { batteryLevel = d.first }
            pendingDisReads = max(0, pendingDisReads - 1)
            maybeStartOta(peripheral)
            return
        }
        guard characteristic.uuid == ff01CharUUID else { return }

        if let error = error {
            if let h = readRespHandler {
                readRespHandler = nil
                clearTimeout()
                h(.failure(error))
            }
            return
        }

        let bytes = [UInt8](characteristic.value ?? Data())
        guard let first = bytes.first else {
            if let h = readRespHandler {
                readRespHandler = nil
                clearTimeout()
                h(.success(bytes))
            }
            return
        }

        // Route asynchronous OTA notifications (0x17, 0x18, 0x25) to the notification queue;
        // route 0x0E GATT command replies to the explicit read waiter.
        if otaNotifyOpcodes.contains(first) {
            if let w = notifyWaiter {
                notifyWaiter = nil
                clearTimeout()
                w(bytes, payloadDispatchCounter)
            } else {
                notifyQueue.append((bytes, payloadDispatchCounter))
            }
        } else if first == 0x0E {
            if let h = readRespHandler {
                readRespHandler = nil
                clearTimeout()
                h(.success(bytes))
            }
        } else {
            if let h = readRespHandler {
                readRespHandler = nil
                clearTimeout()
                h(.success(bytes))
            }
        }
    }

    private func disString(_ uuid: CBUUID) -> String {
        guard let d = disValues[uuid] else { return "<missing>" }
        if uuid == CBUUID(string: "2A50") { return hex(d) }
        return String(data: d, encoding: .utf8)?.trimmingCharacters(in: .controlCharacters) ?? hex(d)
    }

    private func maybeStartOta(_ peripheral: CBPeripheral) {
        guard !startedFlow, pendingDisReads == 0, let ff01 = ff01 else { return }

        print("\n=== Device Information (180A) ===")
        for (uuid, label) in disChars {
            print("  \(label) (\(uuid.uuidString)): \(disString(uuid))")
        }
        if let bat = batteryLevel {
            print("  Battery (2A19): \(bat)%")
        }

        let model = disString(CBUUID(string: "2A24"))
        let swRev = disString(CBUUID(string: "2A28"))

        if verifyPhase == .reconnecting {
            startedFlow = true
            runPostFlashVerify(peripheral, ff01: ff01, afterSwRev: swRev)
            return
        }

        let matches = model.contains("PAR2801") || swRev.contains("K31") || swRev.contains("B077T")
        if !matches && !config.allowAny {
            print("Skipping non-matching peripheral (model=\(model), sw=\(swRev)). Use --allow-any to override.")
            central.cancelPeripheralConnection(peripheral)
            return
        }
        if let expRev = config.expectedCurrentRev, swRev != expRev {
            fail("Current running 0x2A28 Software Rev \"\(swRev)\" does not match --expected-current-rev \"\(expRev)\".")
            return
        }

        beforeSwRev = swRev
        foundTarget = true
        startedFlow = true
        central.stopScan()
        scanTimer?.invalidate()

        enableNotifications(peripheral, char: ff01) { [weak self] in
            guard let self = self else { return }
            self.runPreflight(peripheral, ff01: ff01)
        }
    }

    private func runPostFlashVerify(_ peripheral: CBPeripheral, ff01: CBCharacteristic, afterSwRev: String) {
        print("\n=== Post-Flash Boot Verification ===")
        writeWithResponse(peripheral, char: ff01, bytes: [0x10, 0x00]) { [weak self] in
            guard let self = self else { return }
            self.readControl(peripheral, char: ff01) { [weak self] r10 in
                guard let self = self else { return }
                guard r10 == [0x0E, 0x02, 0x10, 0x00] else {
                    self.fail("Post-flash 0x10 unlock failed: \(hex(r10))")
                    return
                }
                self.writeWithResponse(peripheral, char: ff01, bytes: [0x23, 0x00]) { [weak self] in
                    guard let self = self else { return }
                    self.readControl(peripheral, char: ff01) { [weak self] r23 in
                        guard let self = self else { return }
                        guard r23.count == 11, r23[0] == 0x0E, r23[1] == 0x09, r23[2] == 0x23, r23[3] == 0x00 else {
                            self.fail("Post-flash 0x23 reply invalid: \(hex(r23))")
                            return
                        }
                        let afterSum = u16le(r23, 9)
                        print(String(format: "  Rebooted FW: 0x2A28=\"%@\" (was \"%@\"), 0x23 sum16=0x%04X (expected 0x%04X)",
                                     afterSwRev, self.beforeSwRev, afterSum, self.fwSum16))
                        guard verifyPostFlashBoot(
                            beforeSwRev: self.beforeSwRev,
                            afterSwRev: afterSwRev,
                            afterSum16: afterSum,
                            expectedTargetSum16: self.fwSum16,
                            expectedTargetRev: self.config.expectedTargetRev,
                            observedDisconnect: self.observedDisconnect
                        ) else {
                            self.fail("Post-flash verification failed: device did not boot expected firmware.")
                            return
                        }
                        print("  BOOT VERIFIED OK!")
                        self.finish(0)
                    }
                }
            }
        }
    }

    private func enableNotifications(_ peripheral: CBPeripheral, char: CBCharacteristic, completion: @escaping () -> Void) {
        if !char.properties.contains(.notify) {
            fail("FF01 does not advertise Notify property.")
            return
        }
        notifyEnabledHandler = { [weak self] res in
            guard let self = self else { return }
            switch res {
            case .success:
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: completion)
            case .failure(let err):
                self.fail("Failed to enable FF01 notifications: \(err.localizedDescription)")
            }
        }
        armTimeout(5.0, label: "enable notify") { [weak self] in
            self?.notifyEnabledHandler = nil
            self?.fail("Timed out enabling notifications on FF01.")
        }
        peripheral.setNotifyValue(true, for: char)
    }

    private func writeWithResponse(_ peripheral: CBPeripheral, char: CBCharacteristic, bytes: [UInt8], timeout: TimeInterval = 5.0, completion: @escaping () -> Void) {
        writeRespHandler = { [weak self] res in
            guard let self = self else { return }
            switch res {
            case .success:
                completion()
            case .failure(let err):
                self.fail("Write with response failed (\(hex(bytes))): \(err.localizedDescription)")
            }
        }
        armTimeout(timeout, label: "writeWithResponse") { [weak self] in
            self?.writeRespHandler = nil
            self?.fail("Write with response timed out for \(hex(bytes)).")
        }
        peripheral.writeValue(Data(bytes), for: char, type: .withResponse)
    }

    private func readControl(_ peripheral: CBPeripheral, char: CBCharacteristic, timeout: TimeInterval = 5.0, completion: @escaping ([UInt8]) -> Void) {
        readRespHandler = { [weak self] res in
            guard let self = self else { return }
            switch res {
            case .success(let data):
                completion(data)
            case .failure(let err):
                self.fail("FF01 read failed: \(err.localizedDescription)")
            }
        }
        armTimeout(timeout, label: "readControl") { [weak self] in
            self?.readRespHandler = nil
            self?.fail("FF01 read timed out.")
        }
        peripheral.readValue(for: char)
    }

    private func drainNotifications() {
        notifyQueue.removeAll()
    }

    private func waitNotification(
        expectedOpcode: UInt8,
        ignoreStale17: Bool,
        timeout: TimeInterval,
        completion: @escaping ([UInt8]) -> Void
    ) {
        let deadline = Date().addingTimeInterval(timeout)
        func step() {
            let remaining = deadline.timeIntervalSinceNow
            if remaining <= 0 {
                if expectedOpcode == 0x18 {
                    self.fail("Upgrade ACK 0x18 timed out; payload transfer completed; finalization outcome unknown; reset NOT sent; power-cycle and inspect 0x23 read-only.")
                } else {
                    self.fail(String(format: "Timed out waiting for OTA notification 0x%02X.", expectedOpcode))
                }
                return
            }

            let consume: ([UInt8], Int) -> Void = { [weak self] frame, _ in
                guard let self = self else { return }
                guard let op = frame.first else {
                    self.fail("Received empty OTA notification frame.")
                    return
                }
                if ignoreStale17 && op == 0x17 && (frame.count == 3 || frame.count == 4) {
                    step()
                    return
                }
                if op != expectedOpcode {
                    self.fail(String(format: "Unexpected notification opcode 0x%02X (expected 0x%02X): %@", op, expectedOpcode, hex(frame)))
                    return
                }
                completion(frame)
            }

            if !self.notifyQueue.isEmpty {
                let item = self.notifyQueue.removeFirst()
                consume(item.0, item.1)
                return
            }

            self.notifyWaiter = consume
            self.armTimeout(remaining, label: "waitNotification") { [weak self] in
                guard let self = self else { return }
                self.notifyWaiter = nil
                step()
            }
        }
        step()
    }

    private func waitChecksumNotification(
        expectedChecksum: UInt16,
        minDispatchCounter: Int,
        allowSkipIntermediate: Bool,
        timeout: TimeInterval,
        completion: @escaping ([UInt8]) -> Void
    ) {
        let deadline = Date().addingTimeInterval(timeout)
        var lastMismatch: String?

        func step() {
            let remaining = deadline.timeIntervalSinceNow
            if remaining <= 0 {
                let detail = lastMismatch.map { "; \($0)" } ?? ""
                self.fail(String(format: "ACK 0x17 timed out waiting for checksum 0x%04X%@", expectedChecksum, detail))
                return
            }

            let consume: ([UInt8], Int) -> Void = { [weak self] frame, dispatchCounter in
                guard let self = self else { return }
                guard frame.first == 0x17 else {
                    self.fail("Unexpected ACK while waiting for 0x17: \(hex(frame))")
                    return
                }
                let got: UInt16
                if frame.count == 3 {
                    got = u16le(frame, 1)
                } else if frame.count == 4 {
                    got = u16le(frame, 2)
                } else {
                    self.fail("Malformed 0x17 checksum ACK: \(hex(frame))")
                    return
                }
                if got != expectedChecksum {
                    if allowSkipIntermediate {
                        lastMismatch = String(format: "last mismatch expected=0x%04X got=0x%04X raw=%@", expectedChecksum, got, hex(frame))
                        step()
                        return
                    }
                    self.fail(String(format: "Running checksum ACK mismatch: expected=0x%04X got=0x%04X raw=%@", expectedChecksum, got, hex(frame)))
                    return
                }
                if dispatchCounter < minDispatchCounter {
                    step()
                    return
                }
                completion(frame)
            }

            if !self.notifyQueue.isEmpty {
                let item = self.notifyQueue.removeFirst()
                consume(item.0, item.1)
                return
            }

            self.notifyWaiter = consume
            self.armTimeout(remaining, label: "waitChecksum17") { [weak self] in
                guard let self = self else { return }
                self.notifyWaiter = nil
                step()
            }
        }
        step()
    }

    private func waitWnrReady(_ peripheral: CBPeripheral, timeout: TimeInterval = 5.0, completion: @escaping () -> Void) {
        if peripheral.canSendWriteWithoutResponse {
            completion()
            return
        }
        wnrReadyHandler = completion
        armTimeout(timeout, label: "wnrReady") { [weak self] in
            self?.wnrReadyHandler = nil
            self?.fail("Timed out waiting for CoreBluetooth canSendWriteWithoutResponse.")
        }
    }

    private func runPreflight(_ peripheral: CBPeripheral, ff01: CBCharacteristic) {
        print("\n=== OTA Preflight ===")
        writeWithResponse(peripheral, char: ff01, bytes: [0x10, 0x00]) { [weak self] in
            guard let self = self else { return }
            self.readControl(peripheral, char: ff01) { [weak self] r10 in
                guard let self = self else { return }
                print("  0x10 reply (\(r10.count) B): \(hex(r10))")
                guard r10 == [0x0E, 0x02, 0x10, 0x00] else {
                    self.fail("Unexpected 0x10 reply: \(hex(r10))")
                    return
                }

                self.writeWithResponse(peripheral, char: ff01, bytes: [0x23, 0x00]) { [weak self] in
                    guard let self = self else { return }
                    self.readControl(peripheral, char: ff01) { [weak self] r23 in
                        guard let self = self else { return }
                        print("  0x23 reply (\(r23.count) B): \(hex(r23))")
                        guard r23.count == 11, r23[0] == 0x0E, r23[1] == 0x09, r23[2] == 0x23, r23[3] == 0x00 else {
                            self.fail("Unexpected 0x23 reply: \(hex(r23))")
                            return
                        }
                        let verBytes = r23[4..<9].filter { $0 != 0 }
                        let ver = String(bytes: verBytes, encoding: .ascii) ?? "<non-ascii>"
                        let curSum = u16le(r23, 9)
                        print(String(format: "  Current FW: version=\"%@\", sum16=0x%04X (%u)", ver, curSum, curSum))

                        if let expected = self.config.expectedCurrentSum16, curSum != expected {
                            self.fail(String(format: "Current device sum16 0x%04X does not match --expected-current-sum16 0x%04X.", curSum, expected))
                            return
                        }

                        var cmd27: [UInt8] = [0x27]
                        cmd27.append(contentsOf: putU32le(UInt32(self.firmware.count)))
                        cmd27.append(0x00)
                        self.writeWithResponse(peripheral, char: ff01, bytes: cmd27) { [weak self] in
                            guard let self = self else { return }
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                                guard let self = self else { return }
                                self.readControl(peripheral, char: ff01) { [weak self] r27 in
                                    self?.handleInitNewReply(peripheral, ff01: ff01, r27: r27)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func handleInitNewReply(_ peripheral: CBPeripheral, ff01: CBCharacteristic, r27: [UInt8]) {
        print("  0x27 reply (\(r27.count) B): \(hex(r27))")
        guard r27.count == 18, r27[0] == 0x0E, r27[1] == 0x10, r27[2] == 0x27 else {
            fail("Invalid 0x27 envelope: \(hex(r27))")
            return
        }
        let state = OtaState(
            status: r27[3],
            newFlow: r27[4],
            offset: u16le(r27, 5),
            checksum: u16le(r27, 7),
            maxObjectSize: u32le(r27, 9),
            mtuSize: u16le(r27, 13),
            prnThreshold: u16le(r27, 15),
            specResult: r27[17]
        )

        print("  OtaState: status=\(state.status), new_flow=\(state.newFlow), offset=\(state.offset), "
              + String(format: "checksum=0x%04X, max_obj=%u, mtu=%u, prn=%u, spec=%u (%@)",
                       state.checksum, state.maxObjectSize, state.mtuSize, state.prnThreshold,
                       state.specResult, specCheckName(state.specResult)))

        guard state.status == 0 else { fail("0x27 status is non-zero (\(state.status))."); return }
        guard state.newFlow == 1 else { fail("0x27 did not select new flow (new_flow=\(state.newFlow))."); return }
        guard state.specResult == 1 else { fail("0x27 spec check failed: \(specCheckName(state.specResult))."); return }
        guard state.maxObjectSize >= 1 && state.maxObjectSize <= 4096 && state.maxObjectSize % 4 == 0 else {
            fail("Invalid max_object_size: \(state.maxObjectSize)")
            return
        }
        guard state.mtuSize > 0 && state.mtuSize % 4 == 0 else {
            fail("Invalid mtu_size: \(state.mtuSize)")
            return
        }
        guard state.prnThreshold > 0 else {
            fail("Invalid prn_threshold: \(state.prnThreshold)")
            return
        }

        let hostWnrLimit = peripheral.maximumWriteValueLength(for: .withoutResponse)
        let physFrag = min(Int(state.mtuSize), hostWnrLimit) & ~3
        guard physFrag >= 4 else {
            fail("Aligned physical fragment size is below 4 bytes (mtu=\(state.mtuSize), hostWnrLimit=\(hostWnrLimit)).")
            return
        }

        let objSize = Int(state.maxObjectSize)
        let objCount = (firmware.count + objSize - 1) / objSize
        var resumeObj = Int(state.offset)
        if resumeObj < 0 || resumeObj > objCount { resumeObj = 0 }
        let resumeEnd = min(resumeObj * objSize, firmware.count)
        let resumePrefixSum = sum16(firmware[0..<resumeEnd])
        if resumeObj > 0 && resumePrefixSum != state.checksum {
            print(String(format: "  Resume checkpoint checksum mismatch (device=0x%04X, local=0x%04X); starting from object 0.",
                         state.checksum, resumePrefixSum))
            resumeObj = 0
        }

        print("\n=== Transfer Plan ===")
        print("  host WNR limit:         \(hostWnrLimit) B")
        print("  physical fragment size: \(physFrag) B (fragmented vs device MTU: \(physFrag < Int(state.mtuSize)))")
        print("  objects:                \(objCount) × \(objSize) B (starting at object \(resumeObj))")
        print("  WNR pacing:             \(config.pacingMs) ms")
        print(String(format: "  0x18 commit:            fw_size=%d, sum16=0x%04X, version=\"%@\"",
                     firmware.count, fwSum16, config.version))

        if !config.confirmFlash {
            print("\nDRY-RUN COMPLETE: device accepted the image and transport parameters. Nothing was flashed.")
            print("Re-run with --confirm-flash to write the firmware.")
            finish(0)
            return
        }

        print("\n=== Starting OTA Transfer ===")
        let startTime = Date()
        transferObject(
            peripheral,
            ff01: ff01,
            state: state,
            physFrag: physFrag,
            objIndex: resumeObj,
            objCount: objCount,
            startTime: startTime
        )
    }

    private func transferObject(
        _ peripheral: CBPeripheral,
        ff01: CBCharacteristic,
        state: OtaState,
        physFrag: Int,
        objIndex: Int,
        objCount: Int,
        startTime: Date
    ) {
        let objSize = Int(state.maxObjectSize)
        if objIndex >= objCount {
            commitUpgrade(peripheral, ff01: ff01, startTime: startTime)
            return
        }

        let addr = objIndex * objSize
        let end = min(addr + objSize, firmware.count)
        let expectedSum = sum16(firmware[0..<end])

        drainNotifications()
        var createCmd: [UInt8] = [0x25]
        createCmd.append(contentsOf: putU32le(UInt32(addr)))
        createCmd.append(contentsOf: putU32le(state.maxObjectSize)) // 4096 even on final partial object

        writeWithResponse(peripheral, char: ff01, bytes: createCmd) { [weak self] in
            guard let self = self else { return }
            self.waitNotification(expectedOpcode: 0x25, ignoreStale17: true, timeout: 10.0) { [weak self] _ in
                guard let self = self else { return }
                let minCounter = self.payloadDispatchCounter + 1
                self.drainNotifications()
                self.streamFragments(
                    peripheral,
                    ff01: ff01,
                    start: addr,
                    end: end,
                    physFrag: physFrag
                ) { [weak self] in
                    guard let self = self else { return }
                    let fragmented = physFrag < Int(state.mtuSize)
                    self.waitChecksumNotification(
                        expectedChecksum: expectedSum,
                        minDispatchCounter: minCounter,
                        allowSkipIntermediate: fragmented,
                        timeout: 10.0
                    ) { [weak self] _ in
                        guard let self = self else { return }
                        let elapsed = Date().timeIntervalSince(startTime)
                        print(String(format: "  [%2d/%2d] addr=0x%05X len=%4d  sum16=0x%04X  OK  (%.1fs)",
                                     objIndex + 1, objCount, addr, end - addr, expectedSum, elapsed))
                        fflush(stdout)
                        self.transferObject(
                            peripheral,
                            ff01: ff01,
                            state: state,
                            physFrag: physFrag,
                            objIndex: objIndex + 1,
                            objCount: objCount,
                            startTime: startTime
                        )
                    }
                }
            }
        }
    }

    private func streamFragments(
        _ peripheral: CBPeripheral,
        ff01: CBCharacteristic,
        start: Int,
        end: Int,
        physFrag: Int,
        completion: @escaping () -> Void
    ) {
        if start >= end {
            completion()
            return
        }
        let nextEnd = min(start + physFrag, end)
        let chunk = Array(firmware[start..<nextEnd])
        waitWnrReady(peripheral) { [weak self] in
            guard let self = self else { return }
            self.payloadDispatchCounter += 1
            peripheral.writeValue(Data(chunk), for: ff01, type: .withoutResponse)
            let delay = Double(self.config.pacingMs) / 1000.0
            if delay > 0 {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                    self?.streamFragments(peripheral, ff01: ff01, start: nextEnd, end: end, physFrag: physFrag, completion: completion)
                }
            } else {
                DispatchQueue.main.async { [weak self] in
                    self?.streamFragments(peripheral, ff01: ff01, start: nextEnd, end: end, physFrag: physFrag, completion: completion)
                }
            }
        }
    }

    private func commitUpgrade(_ peripheral: CBPeripheral, ff01: CBCharacteristic, startTime: Date) {
        print("\n=== Committing Upgrade (0x18) ===")
        var cmd18: [UInt8] = [0x18]
        cmd18.append(contentsOf: putU32le(UInt32(firmware.count)))
        cmd18.append(contentsOf: putU16le(fwSum16))
        var verBytes = Array(config.version.utf8)
        while verBytes.count < 5 { verBytes.append(0x00) }
        cmd18.append(contentsOf: verBytes.prefix(5))

        drainNotifications()
        writeWithResponse(peripheral, char: ff01, bytes: cmd18, timeout: 10.0) { [weak self] in
            guard let self = self else { return }
            self.waitNotification(expectedOpcode: 0x18, ignoreStale17: true, timeout: 30.0) { [weak self] frame in
                guard let self = self else { return }
                print("  0x18 ACK (\(frame.count) B): \(hex(frame))")
                guard isCommitAckSuccess(frame) else {
                    self.fail("0x18 upgrade rejected or malformed (require 4-byte [18 00 ..]): \(hex(frame)). Reset NOT sent.")
                    return
                }
                let elapsed = Date().timeIntervalSince(startTime)
                print(String(format: "  Upgrade committed OK in %.1fs! Sending reset (0x22 00) and verifying boot...", elapsed))
                self.verifyTargetUUID = peripheral.identifier
                self.observedDisconnect = false
                self.verifyPhase = .waitingReboot
                self.waitWnrReady(peripheral) { [weak self] in
                    guard let self = self else { return }
                    peripheral.writeValue(Data([0x22, 0x00]), for: ff01, type: .withoutResponse)
                    self.rebootFallbackTimer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: false) { [weak self] _ in
                        guard let self = self, self.verifyPhase == .waitingReboot else { return }
                        self.fail("Upgrade committed, but device did not disconnect within 5s after 0x22 reset — cannot confirm reboot.")
                    }
                }
            }
        }
    }
}

let cfg = parseArgs()
let fwData: Data
do {
    fwData = try Data(contentsOf: URL(fileURLWithPath: cfg.imagePath))
} catch {
    fputs("ERROR: could not read \(cfg.imagePath): \(error.localizedDescription)\n", stderr)
    exit(1)
}
guard !fwData.isEmpty else {
    fputs("ERROR: firmware image is empty\n", stderr)
    exit(1)
}

let client = BleOtaClient(config: cfg, firmware: [UInt8](fwData))
client.start()
RunLoop.main.run()
