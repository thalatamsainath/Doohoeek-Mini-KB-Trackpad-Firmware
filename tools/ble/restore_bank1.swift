import CoreBluetooth
import Foundation

// Utility to switch a PAR28xx BLE keyboard back to its stock Bank 1 firmware slot.
// Requires --confirm. Optional --with-init27 sends CMD_FW_OTA_INIT_NEW before CMD_FW_UPGRADE.

private let ff00UUID = CBUUID(string: "FF00")
private let ff01UUID = CBUUID(string: "FF01")
// Set K31_UUID=<CoreBluetooth-UUID> in environment to target a specific peripheral.
private let knownPeripheralUUID = UUID(uuidString: ProcessInfo.processInfo.environment["K31_UUID"] ?? "00000000-0000-0000-0000-000000000000")!

private let cmd10: [UInt8] = [0x10, 0x00]
private let cmd27: [UInt8] = [0x27, 0x54, 0x11, 0x01, 0x00, 0x00]
private let cmd18: [UInt8] = [0x18, 0x54, 0x11, 0x01, 0x00, 0xF3, 0xD0, 0x31, 0x2E, 0x30, 0x2E, 0x31]
private let cmd22: [UInt8] = [0x22, 0x00]

private let logPath = "./restore_bank1.log"

private func hex(_ bytes: [UInt8]) -> String {
    bytes.map { String(format: "%02x", $0) }.joined(separator: " ")
}

final class RestoreBank1Client: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    private let withInit27: Bool
    private var central: CBCentralManager!
    private var active: CBPeripheral?
    private var ff01: CBCharacteristic?
    private var connectAt: Date?
    private var logHandle: FileHandle?
    private var done = false
    private var sent18 = false

    init(withInit27: Bool) {
        self.withInit27 = withInit27
    }

    private func ms() -> Int {
        guard let t = connectAt else { return -1 }
        return Int(Date().timeIntervalSince(t) * 1000.0)
    }

    private func log(_ s: String) {
        print(s)
        fflush(stdout)
        if let d = (s + "\n").data(using: .utf8) {
            logHandle?.write(d)
            try? logHandle?.synchronize()
        }
    }

    private func playSuccessSound() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/afplay")
        p.arguments = ["/System/Library/Sounds/Glass.aiff"]
        try? p.run()
    }

    private func finish(_ code: Int32) {
        guard !done else { exit(code) }
        done = true
        if let p = active {
            central.cancelPeripheralConnection(p)
        }
        fflush(stdout)
        exit(code)
    }

    func start() {
        let fm = FileManager.default
        if !fm.fileExists(atPath: logPath) {
            fm.createFile(atPath: logPath, contents: nil)
        } else {
            try? Data().write(to: URL(fileURLWithPath: logPath))
        }
        logHandle = FileHandle(forWritingAtPath: logPath)
        log("restore_bank1 started (withInit27=\(withInit27))")
        central = CBCentralManager(delegate: self, queue: .main)
    }

    private func connect(_ p: CBPeripheral) {
        active = p
        p.delegate = self
        sent18 = false
        ff01 = nil
        connectAt = nil
        central.connect(p, options: nil)
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            break
        case .unauthorized:
            log("ERROR: Bluetooth permission denied.")
            finish(2)
            return
        case .poweredOff:
            log("ERROR: Bluetooth is turned off.")
            finish(2)
            return
        default:
            return
        }

        if let p = central.retrieveConnectedPeripherals(withServices: [ff00UUID]).first {
            log("Found connected FF00 peripheral [\(p.identifier.uuidString)]")
            connect(p)
            return
        }

        if let known = central.retrievePeripherals(withIdentifiers: [knownPeripheralUUID]).first {
            log("Pre-armed for Cube Pocket Keyboard 2 [\(known.identifier.uuidString)]. Flip keyboard OFF -> ON now.")
            connect(known)
            return
        }

        log("ERROR: Known peripheral \(knownPeripheralUUID.uuidString) not found.")
        finish(3)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        connectAt = Date()
        log("didConnect at +\(ms()) ms; discovering FF00...")
        peripheral.discoverServices([ff00UUID])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        log("didFailToConnect: \(error?.localizedDescription ?? "unknown"); re-arming...")
        connect(peripheral)
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        log("didDisconnectPeripheral at +\(ms()) ms (sent18=\(sent18)): \(error?.localizedDescription ?? "none")")
        if done {
            exit(0)
        }
        log("Re-arming for next OFF -> ON...")
        connect(peripheral)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard error == nil, let svc = peripheral.services?.first(where: { $0.uuid == ff00UUID }) else {
            log("FF00 service missing at +\(ms()) ms: \(error?.localizedDescription ?? "none")")
            finish(5)
            return
        }
        peripheral.discoverCharacteristics([ff01UUID], for: svc)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard error == nil, let c = service.characteristics?.first(where: { $0.uuid == ff01UUID }) else {
            log("FF01 characteristic missing at +\(ms()) ms: \(error?.localizedDescription ?? "none")")
            finish(5)
            return
        }
        ff01 = c
        log("FF01 ready at +\(ms()) ms; sending 0x27 init (WNR) and enabling notifications...")
        peripheral.writeValue(Data(cmd27), for: c, type: .withoutResponse)
        peripheral.setNotifyValue(true, for: c)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard characteristic.uuid == ff01UUID else { return }
        if let error = error {
            log("ERROR enabling notifications at +\(ms()) ms: \(error.localizedDescription)")
            return
        }
        guard characteristic.isNotifying, !sent18 else { return }
        sent18 = true
        log("[\(ms()) ms] Sent 0x18 Bank 1 commit (\(hex(cmd18))); waiting for notification...")
        peripheral.writeValue(Data(cmd18), for: characteristic, type: .withoutResponse)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard characteristic.uuid == ff01UUID else { return }
        if let error = error {
            log("[\(ms()) ms] Value update error: \(error.localizedDescription)")
            return
        }
        let bytes = [UInt8](characteristic.value ?? Data())
        log("[\(ms()) ms] RX (\(bytes.count) B): \(hex(bytes))")

        guard bytes.first == 0x18 else { return }

        if bytes.count == 3 || (bytes.count >= 4 && bytes[1] == 0x00) {
            log("SUCCESS: Bank 1 verified and selected (0x18 ACK). Sending reset (22 00)...")
            done = true
            peripheral.writeValue(Data(cmd22), for: characteristic, type: .withoutResponse)
            playSuccessSound()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                exit(0)
            }
        } else {
            log("REJECTED: 0x18 returned error status. Boot header unchanged; reset NOT sent.")
            done = true
            central.cancelPeripheralConnection(peripheral)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                exit(1)
            }
        }
    }
}

let args = Array(CommandLine.arguments.dropFirst())
guard args.contains("--confirm") else {
    fputs("Usage: restore_bank1 --confirm [--with-init27]\n", stderr)
    exit(1)
}
let withInit27 = args.contains("--with-init27")

let client = RestoreBank1Client(withInit27: withInit27)
client.start()
RunLoop.main.run()
