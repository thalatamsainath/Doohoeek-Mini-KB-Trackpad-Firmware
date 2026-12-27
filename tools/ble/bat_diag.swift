import CoreBluetooth
import Foundation

// Diagnostic CoreBluetooth utility for PAR28xx BLE keyboards.
// Connects directly to FF00/FF01, queries battery ADC state and bank metadata.

private let ff00UUID = CBUUID(string: "FF00")
private let ff01UUID = CBUUID(string: "FF01")
// Set K31_UUID=<CoreBluetooth-UUID> in environment to target a specific peripheral.
private let knownPeripheralUUID = UUID(uuidString: ProcessInfo.processInfo.environment["K31_UUID"] ?? "00000000-0000-0000-0000-000000000000")!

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

private func putU32le(_ v: UInt32) -> [UInt8] {
    [
        UInt8(v & 0xFF),
        UInt8((v >> 8) & 0xFF),
        UInt8((v >> 16) & 0xFF),
        UInt8((v >> 24) & 0xFF),
    ]
}

private func asciiField(_ bytes: [UInt8], _ start: Int, _ len: Int) -> String {
    let slice = bytes[start..<min(bytes.count, start + len)]
    let trimmed = slice.prefix { $0 != 0 }
    return String(bytes: trimmed, encoding: .ascii) ?? hex(Array(slice))
}

struct QueryJob {
    let label: String
    let cmd: [UInt8]
    let tag: String
}

final class BatDiagClient: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    private var central: CBCentralManager!
    private var seen: Set<UUID> = []
    private var active: CBPeripheral?
    private var ff01: CBCharacteristic?
    private var connectAt: Date?
    private var scanTimer: Timer?
    private var cmdTimer: Timer?
    private var done = false

    private var jobs: [QueryJob] = []
    private var currentJob: QueryJob?

    private var tablePtr: UInt32 = 0
    private var tableBytes: [UInt8] = []
    private var bootHdrAddr: UInt32 = 0
    private var bootHdrBytes: [UInt8] = []
    private var announcedStable = false
    private var announcedVoltage = false
    private let logPath = "./bat_diag.log"
    private var logHandle: FileHandle?

    private func log(_ s: String) {
        print(s)
        fflush(stdout)
        let line = s + "\n"
        if let d = line.data(using: .utf8) {
            logHandle?.write(d)
            try? logHandle?.synchronize()
        }
    }

    private func chime(_ msg: String) {
        log("\u{07}\(msg)")
        DispatchQueue.global(qos: .userInitiated).async {
            let af = Process()
            af.executableURL = URL(fileURLWithPath: "/usr/bin/afplay")
            af.arguments = ["/System/Library/Sounds/Glass.aiff"]
            try? af.run()
            let say = Process()
            say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
            say.arguments = ["Found G P I O 4"]
            try? say.run()
        }
    }

    func start() {
        let fm = FileManager.default
        if !fm.fileExists(atPath: logPath) {
            fm.createFile(atPath: logPath, contents: nil)
        } else {
            try? Data().write(to: URL(fileURLWithPath: logPath))
        }
        logHandle = FileHandle(forWritingAtPath: logPath)
        log("PAR28xx battery & dual-bank diagnostic (FF00/FF01) — logging to \(logPath)")
        central = CBCentralManager(delegate: self, queue: .main)
    }

    private func ms() -> Int {
        guard let t = connectAt else { return -1 }
        return Int(Date().timeIntervalSince(t) * 1000.0)
    }

    private func finish(_ code: Int32) {
        guard !done else { return }
        done = true
        scanTimer?.invalidate()
        cmdTimer?.invalidate()
        if let p = active {
            central.cancelPeripheralConnection(p)
        }
        fflush(stdout)
        exit(code)
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            if CommandLine.arguments.contains("--check-bt") {
                log("BT_OK")
                finish(0)
                return
            }
            break
        case .unauthorized:
            log("ERROR: Bluetooth permission denied for Terminal.")
            finish(2)
            return
        case .poweredOff:
            log("ERROR: Bluetooth is off.")
            finish(2)
            return
        default:
            return
        }

        let connected = central.retrieveConnectedPeripherals(withServices: [ff00UUID])
        if let p = connected.first {
            print("Found connected FF00 device: \(p.name ?? "<unnamed>") [\(p.identifier.uuidString)]")
            connect(p)
            return
        }

        if !CommandLine.arguments.contains("--scan"),
           let known = central.retrievePeripherals(withIdentifiers: [knownPeripheralUUID]).first {
            log("Pre-armed auto-loop connect to Cube Pocket Keyboard 2 [\(known.identifier.uuidString)].")
            log("Waiting indefinitely (Ctrl+C to stop). Will chime ONLY on real sampled voltage (batInit=1) or link stable past 3.5s.")
            connect(known)
            return
        }

        print("Scanning for Cube / Keyboard / PAR28 peripheral (12s)...")
        central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        scanTimer = Timer.scheduledTimer(withTimeInterval: 12.0, repeats: false) { [weak self] _ in
            guard let self = self else { return }
            self.central.stopScan()
            if self.active == nil {
                print("ERROR: No matching peripheral found within 12s.")
                self.finish(3)
            }
        }
    }

    func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        let localName = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? ""
        let name = !localName.isEmpty ? localName : (peripheral.name ?? "")
        let lower = name.lowercased()
        guard lower.contains("cube") || lower.contains("keyboard") || lower.contains("par28") else { return }
        guard active == nil, !seen.contains(peripheral.identifier) else { return }
        seen.insert(peripheral.identifier)

        print("Discovered \"\(name)\" [\(peripheral.identifier.uuidString)] RSSI=\(RSSI)")
        central.stopScan()
        scanTimer?.invalidate()
        connect(peripheral)
    }

    private func connect(_ p: CBPeripheral) {
        active = p
        p.delegate = self
        print("Connecting...")
        fflush(stdout)
        central.connect(p, options: nil)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        scanTimer?.invalidate()
        connectAt = Date()
        log("didConnect at +\(ms()) ms; discovering FF00...")
        peripheral.discoverServices([ff00UUID])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        log("didFailToConnect at +\(ms()) ms: \(error?.localizedDescription ?? "unknown")")
        finish(4)
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        let elapsed = ms()
        cmdTimer?.invalidate()
        log("didDisconnectPeripheral at +\(elapsed) ms (job=\(currentJob?.tag ?? "none")): \(error?.localizedDescription ?? "none")")
        if done {
            finish(0)
            return
        }
        connectAt = nil
        ff01 = nil
        jobs = []
        currentJob = nil
        announcedStable = false
        announcedVoltage = false
        log("--- Disconnected (wrong pad / GPIO 4 still 0 V). Re-arming for next OFF -> ON... ---\n")
        connect(peripheral)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard error == nil, let s = peripheral.services?.first(where: { $0.uuid == ff00UUID }) else {
            print("FF00 service not found.")
            finish(5)
            return
        }
        peripheral.discoverCharacteristics([ff01UUID], for: s)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard error == nil, let c = service.characteristics?.first(where: { $0.uuid == ff01UUID }) else {
            print("FF01 characteristic not found.")
            finish(5)
            return
        }
        ff01 = c
        print("FF01 ready at +\(ms()) ms; unlocking with 10 00 (WNR) and reading bat0/bank/bat1/info23 immediately...")
        fflush(stdout)

        // Unlock FF01 (0x200038A0 = 1) in 0 round-trips with no delay.
        peripheral.writeValue(Data([0x10, 0x00]), for: c, type: .withoutResponse)

        jobs = [
            QueryJob(label: "bat_state @ 0x20003030", cmd: [0x2B] + putU32le(0x20003030), tag: "bat1"),
        ]

        runNextJob(peripheral)
    }

    private func runNextJob(_ peripheral: CBPeripheral) {
        guard let c = ff01 else { return }
        if jobs.isEmpty {
            print("\n=== Diagnostic Complete ===")
            finish(0)
            return
        }
        let job = jobs.removeFirst()
        currentJob = job
        peripheral.writeValue(Data(job.cmd), for: c, type: .withoutResponse)
        peripheral.readValue(for: c)
        cmdTimer?.invalidate()
        cmdTimer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: false) { [weak self] _ in
            guard let self = self else { return }
            print("TIMEOUT on \(job.label) at +\(self.ms()) ms")
            self.finish(6)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        guard characteristic.uuid == ff01UUID else { return }
        if let error = error {
            print("Write error on \(currentJob?.tag ?? "?"): \(error.localizedDescription)")
            finish(6)
            return
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard characteristic.uuid == ff01UUID, let job = currentJob else { return }
        cmdTimer?.invalidate()
        if let error = error {
            print("Read error on \(job.tag): \(error.localizedDescription)")
            finish(6)
            return
        }

        let bytes = [UInt8](characteristic.value ?? Data())
        print("[+\(ms()) ms] \(job.label) -> (\(bytes.count) B) \(hex(bytes))")

        switch job.tag {
        case "init10":
            if bytes != [0x0E, 0x02, 0x10, 0x00] {
                print("Unexpected 0x10 reply; stopping.")
                finish(7)
                return
            }

        case "info23":
            if bytes.count == 11, bytes[0] == 0x0E, bytes[2] == 0x23 {
                let ver = asciiField(bytes, 4, 5)
                let csum = u16le(bytes, 9)
                print(String(format: "  -> Active FW: version=\"%@\", sum16=0x%04X (%u)", ver, csum, csum))
            }

        case "tbl_fast":
            if bytes.count == 19, bytes[0] == 0x0E, bytes[2] == 0x2B {
                let p = Array(bytes[3..<19])
                bootHdrAddr = u32le(p, 0)
                let bank0 = u32le(p, 6)
                let bank1 = u32le(p, 10)
                print(String(format: "  -> boot_header=0x%08X  bank0=0x%08X  bank1=0x%08X",
                             bootHdrAddr, bank0, bank1))
                for i in 0..<6 {
                    let a = bootHdrAddr + UInt32(i * 16)
                    jobs.append(QueryJob(label: String(format: "boot_hdr+0x%02X @ 0x%08X", i * 16, a),
                                         cmd: [0x2A] + putU32le(a), tag: "hdr\(i)"))
                }
            }

        case "bat0":
            if bytes.count == 19, bytes[0] == 0x0E, bytes[2] == 0x2B {
                let p = Array(bytes[3..<19])
                let q0 = u32le(p, 0)
                let approxV = Double(q0) * 0.00365
                print(String(format: "  -> _bat_queue[0..3] = [%u, %u, %u, %u]  (q0 ≈ %.2f V; threshold 416 ≈ 1.52 V)",
                             q0, u32le(p, 4), u32le(p, 8), u32le(p, 12), approxV))
            }

        case "bat1":
            if bytes.count == 19, bytes[0] == 0x0E, bytes[2] == 0x2B {
                let p = Array(bytes[3..<19])
                let q4 = u32le(p, 0)
                let idx = p[4]
                let avg = u32le(p, 8)
                let tblIdx = p[12]
                let batInit = u16le(p, 14)
                let approxV = Double(avg) * 0.00365
                let extra = (batInit == 0) ? "  (boot default — ignoring until first real ADC sample)" : ""
                log(String(format: "[+%d ms] -> _bat_queue[4]=%u  idx=%u  avg=%u (≈ %.2f V)  tblIdx=%u  batInit=%u%@",
                           ms(), q4, idx, avg, approxV, tblIdx, batInit, extra))
                if batInit != 0 && (q4 > 100 || avg >= 416) && !announcedVoltage {
                    announcedVoltage = true
                    chime(String(format: "\n>>> REAL VOLTAGE DETECTED ON GPIO 4! q4=%u avg=%u batInit=%u <<<\n", q4, avg, batInit))
                }
                if ms() >= 3500 && !announcedStable {
                    announcedStable = true
                    chime(String(format: "\n*** LINK STABLE PAST 3.5s — GPIO 4 FOUND! (avg=%u, q4=%u, batInit=%u) ***\n", avg, q4, batInit))
                }
                jobs.append(QueryJob(label: "bat_state @ 0x20003030", cmd: [0x2B] + putU32le(0x20003030), tag: "bat1"))
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self, weak peripheral] in
                    guard let self = self, !self.done, let p = peripheral else { return }
                    self.runNextJob(p)
                }
                return
            }

        case "b1meta":
            if bytes.count == 19, bytes[0] == 0x0E, bytes[2] == 0x2A {
                let p = Array(bytes[3..<19])
                let ver = asciiField(p, 4, 5)
                let sz = u32le(p, 9)
                let csum = u16le(p, 13)
                print(String(format: "  -> Bank 1 (0x00041000): FwVer=\"%@\"  size=%u  sum16=0x%04X",
                             ver, sz, csum))
            }

        case "sys0":
            if bytes.count == 19, bytes[0] == 0x0E, bytes[2] == 0x2B {
                let p = Array(bytes[3..<19])
                print(String(format: "  -> cur_ch=%u  tgt_ch=%u  pair_key=%u  disc_reason=%u",
                             p[8], p[10], p[11], p[12]))
            }

        case "batpct":
            if bytes.count == 19, bytes[0] == 0x0E, bytes[2] == 0x2B {
                let p = Array(bytes[3..<19])
                print(String(format: "  -> _bat_pct=%u%%", p[0]))
            }

        case "bank":
            if bytes.count == 19, bytes[0] == 0x0E, bytes[2] == 0x2B {
                let p = Array(bytes[3..<19])
                let activeBank = p[7]
                tablePtr = u32le(p, 12)
                print(String(format: "  -> active_bank=%u  table_ptr=0x%08X", activeBank, tablePtr))
                if tablePtr >= 0x10000000 {
                    jobs.append(QueryJob(label: String(format: "table[0..15] @ 0x%08X", tablePtr),
                                         cmd: [0x2B] + putU32le(tablePtr), tag: "tbl0"))
                    jobs.append(QueryJob(label: String(format: "table[16..31] @ 0x%08X", tablePtr + 16),
                                         cmd: [0x2B] + putU32le(tablePtr + 16), tag: "tbl1"))
                    jobs.append(QueryJob(label: String(format: "table[32..47] @ 0x%08X", tablePtr + 32),
                                         cmd: [0x2B] + putU32le(tablePtr + 32), tag: "tbl2"))
                }
            }

        case "tbl0", "tbl1":
            if bytes.count == 19, bytes[0] == 0x0E, bytes[2] == 0x2B {
                tableBytes.append(contentsOf: bytes[3..<19])
            }

        case "tbl2":
            if bytes.count == 19, bytes[0] == 0x0E, bytes[2] == 0x2B {
                tableBytes.append(contentsOf: bytes[3..<19])
                if tableBytes.count >= 40 {
                    bootHdrAddr = u32le(tableBytes, 0x0A)
                    let bank0 = u32le(tableBytes, 0x10)
                    let bank1 = u32le(tableBytes, 0x14)
                    let nvram = u32le(tableBytes, 0x24)
                    print(String(format: "  -> boot_header=0x%08X  bank0=0x%08X  bank1=0x%08X  nvram=0x%08X",
                                 bootHdrAddr, bank0, bank1, nvram))
                    for i in 0..<6 {
                        let a = bootHdrAddr + UInt32(i * 16)
                        jobs.append(QueryJob(label: String(format: "boot_hdr+0x%02X @ 0x%08X", i * 16, a),
                                             cmd: [0x2A] + putU32le(a), tag: "hdr\(i)"))
                    }
                }
            }

        case let t where t.hasPrefix("hdr"):
            if bytes.count == 19, bytes[0] == 0x0E, bytes[2] == 0x2A {
                bootHdrBytes.append(contentsOf: bytes[3..<19])
                if t == "hdr5" && bootHdrBytes.count >= 87 {
                    print("\n=== Decoded Boot Header (87 B) ===")
                    print("  active_bank_byte[0]: \(bootHdrBytes[0])")
                    print("  Bank 0 Desc:  \"\(asciiField(bootHdrBytes, 1, 32))\"")
                    print("  Bank 0 FwVer: \"\(asciiField(bootHdrBytes, 33, 5))\"")
                    print(String(format: "  Bank 0 size=%u  sum16=0x%04X",
                                 u32le(bootHdrBytes, 38), u16le(bootHdrBytes, 42)))
                    print("  Bank 1 Desc:  \"\(asciiField(bootHdrBytes, 44, 32))\"")
                    print("  Bank 1 FwVer: \"\(asciiField(bootHdrBytes, 76, 5))\"")
                    print(String(format: "  Bank 1 size=%u  sum16=0x%04X",
                                 u32le(bootHdrBytes, 81), u16le(bootHdrBytes, 85)))
                }
            }

        default:
            break
        }

        fflush(stdout)
        runNextJob(peripheral)
    }
}

let client = BatDiagClient()
client.start()
RunLoop.main.run()
