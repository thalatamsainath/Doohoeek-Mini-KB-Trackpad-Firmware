import Foundation
import Testing
@testable import K31Studio

/// Full dual-bank PixArt PAR2860 BLE OTA hardware simulator with deterministic fault injection.
@MainActor
private final class SimulatedPixArtHardware: OtaRadioSession {
    struct Bank {
        var revision: String
        var checksum: UInt16
        var bytes: [UInt8]
    }

    let uuid = UUID(uuidString: "12345678-9ABC-4DEF-8000-00805F9B34FB")!
    var activeBank: Int
    var banks: [Bank]
    var batteryPercent: Int? = 85
    var hostWnrLimit = 180 // Simulates iOS BLE MTU (< 244 device MTU) to exercise fragmented 0x17 handling!
    var deviceMtu: UInt16 = 244
    var specResult: UInt8 = 1
    var resumeObjectOffset: UInt16 = 0
    var resumeChecksum: UInt16 = 0

    // Fault-injection switches
    var rejectRollback = false
    var rollbackFailsToReboot = false
    var corruptFragmentAtCounter: Int?
    var customCommitAck: [UInt8]?
    var suppressCommitAck = false
    var suppressResetDisconnect = false
    var ignoreRebootBankSwitch = false

    // Telemetry inspected by tests
    private(set) var dispatchCounter = 0
    private(set) var wroteObjectCount = 0
    private(set) var sentCommit18 = false
    private(set) var sentReset22 = false
    private(set) var sentRollback35 = false
    private(set) var sentAbort28 = false
    /// The real session refuses to use a link after a reset whose disconnect never arrived.
    private var linkIsDead = false
    var hidesBatteryInStock = false

    private var pendingReply: [UInt8] = []
    private var notifications: [([UInt8], Int)] = []
    private var transferBuffer: [UInt8] = []
    private var pendingBootBank: Int?
    private var rollbackArmed = false

    init(startInStock: Bool = true) {
        let stockBank = Bank(revision: KeyboardClient.stockRevision, checksum: KeyboardClient.stockChecksum, bytes: [])
        let oldModBank = Bank(revision: "K31_MOD_v8D", checksum: 0xAC32, bytes: [])
        self.banks = [oldModBank, stockBank] // Bank 0 = custom slot, Bank 1 = factory stock K31_DEUK_02
        self.activeBank = startInStock ? 1 : 0
    }

    func openTarget(pinnedUUID: UUID?) async throws -> OtaPeripheralSnapshot {
        if let pinnedUUID, pinnedUUID != uuid {
            throw OtaUpdateError.keyboardNotFound
        }
        return snapshot()
    }

    func enableNotifications() async throws {
        if linkIsDead { throw OtaUpdateError.disconnectedDuringTransfer("not connected") }
    }

    func writeControl(_ bytes: [UInt8], timeout: Double) async throws {
        guard let op = bytes.first else { return }
        switch op {
        case 0x10:
            pendingReply = [0x0E, 0x02, 0x10, 0x00]
        case 0x23:
            let headerBank = pendingBootBank ?? activeBank
            let sum = banks[headerBank].checksum
            pendingReply = [0x0E, 0x09, 0x23, 0x00] + Array("1.0.1".utf8) + [UInt8(sum & 0xFF), UInt8(sum >> 8)]
        case 0x27:
            let resumeEnd = Int(resumeObjectOffset) * 4096
            if resumeEnd == 0 {
                transferBuffer.removeAll()
            }
            pendingReply = [
                0x0E, 0x10, 0x27,
                0x00, 0x01,
                UInt8(resumeObjectOffset & 0xFF), UInt8(resumeObjectOffset >> 8),
                UInt8(resumeChecksum & 0xFF), UInt8(resumeChecksum >> 8),
                0x00, 0x10, 0x00, 0x00, // 4096 B maxObjectSize
                UInt8(deviceMtu & 0xFF), UInt8(deviceMtu >> 8),
                0x10, 0x00,
                specResult,
            ]
        case 0x25:
            let addr = Int(UInt32(bytes[1]) | (UInt32(bytes[2]) << 8) | (UInt32(bytes[3]) << 16) | (UInt32(bytes[4]) << 24))
            if addr < transferBuffer.count {
                transferBuffer.removeSubrange(addr..<transferBuffer.count)
            }
            wroteObjectCount += 1
            // Also inject a stale 0x17 before 0x25 to verify `ignoreStale17` hardening!
            notifications.append(([0x17, 0x00, 0xAA, 0xBB], dispatchCounter))
            notifications.append(([0x25, 0x00], dispatchCounter))
        case 0x28:
            sentAbort28 = true
        case 0x18:
            sentCommit18 = true
            if suppressCommitAck { return }
            if let customCommitAck {
                notifications.append((customCommitAck, dispatchCounter))
                return
            }
            let expectedSize = Int(UInt32(bytes[1]) | (UInt32(bytes[2]) << 8) | (UInt32(bytes[3]) << 16) | (UInt32(bytes[4]) << 24))
            let expectedSum = UInt16(bytes[5]) | (UInt16(bytes[6]) << 8)
            let actualSum = FirmwareImage.computeSum16(transferBuffer[...])
            guard transferBuffer.count == expectedSize, actualSum == expectedSum else {
                notifications.append(([0x18, 0xFF, 0x00, 0x00], dispatchCounter))
                return
            }
            let revSlice = transferBuffer[FirmwareImage.softwareRevisionOffset..<(FirmwareImage.softwareRevisionOffset + FirmwareImage.softwareRevisionLength)]
            let rev = String(bytes: revSlice, encoding: .ascii) ?? ""
            let inactiveBank = activeBank ^ 1
            banks[inactiveBank] = Bank(revision: rev, checksum: actualSum, bytes: transferBuffer)
            pendingBootBank = inactiveBank
            notifications.append(([0x18, 0x00, 0x00, 0x00], dispatchCounter))
        case 0x35 where bytes.count >= 3 && bytes[1] == 0xA5 && bytes[2] == 0x5A:
            sentRollback35 = true
            if rejectRollback {
                pendingReply = [0x0E, 0x02, 0x35, 0xFF]
            } else {
                rollbackArmed = true
                pendingBootBank = activeBank ^ 1
                pendingReply = [0x0E, 0x02, 0x35, 0x00]
            }
        default:
            pendingReply = [0x0E, 0x02, op, 0x00]
        }
    }

    func readControl(timeout: Double) async throws -> [UInt8] { pendingReply }
    func drainNotifications() { notifications.removeAll() }

    func writePayloadFragment(_ bytes: [UInt8]) async throws {
        dispatchCounter += 1
        var chunk = bytes
        if corruptFragmentAtCounter == dispatchCounter, !chunk.isEmpty {
            chunk[0] ^= 0xFF
        }
        transferBuffer.append(contentsOf: chunk)
        let running = FirmwareImage.computeSum16(transferBuffer[...])
        // Emit running 0x17 ACK on every device-MTU boundary or object boundary
        notifications.append(([0x17, 0x00, UInt8(running & 0xFF), UInt8(running >> 8)], dispatchCounter))
    }

    func nextNotification(timeout: Double) async throws -> (frame: [UInt8], counter: Int) {
        if !notifications.isEmpty { return notifications.removeFirst() }
        throw OtaUpdateError.linkError("notify_timeout")
    }

    func triggerResetAndReconnect(
        resetCommand: [UInt8],
        pinnedUUID: UUID
    ) async throws -> (snapshot: OtaPeripheralSnapshot, observedDisconnect: Bool) {
        if resetCommand == [0x22, 0x00] { sentReset22 = true }
        if suppressResetDisconnect {
            linkIsDead = true
            return (snapshot(), false)
        }
        if resetCommand == [0x35, 0x5A, 0xA5] {
            if !rollbackFailsToReboot && rollbackArmed, let next = pendingBootBank {
                activeBank = next
                pendingBootBank = nil
            }
            rollbackArmed = false
        } else if resetCommand == [0x22, 0x00] {
            if !ignoreRebootBankSwitch, let next = pendingBootBank {
                activeBank = next
                pendingBootBank = nil
            }
        }
        return (snapshot(), true)
    }

    func close() {}

    func preloadResumePrefix(from image: FirmwareImage, objects: Int) {
        let count = objects * 4096
        transferBuffer = Array(image.bytes[0..<count])
        resumeObjectOffset = UInt16(objects)
        resumeChecksum = FirmwareImage.computeSum16(transferBuffer[...])
    }

    private func snapshot() -> OtaPeripheralSnapshot {
        OtaPeripheralSnapshot(
            uuid: uuid,
            name: "WirelessKeyboard",
            modelNumber: "PAR2801",
            softwareRevision: banks[activeBank].revision,
            batteryPercent: hidesBatteryInStock && activeBank == 1 ? nil : batteryPercent,
            maxWriteWithoutResponseLength: hostWnrLimit
        )
    }
}

@MainActor
struct OtaTests {
    // MARK: - 1. Offline Cryptographic & Binary Integrity Gates

    @Test func bundledReleaseImagePassesAllSixSafetyGates() throws {
        let image = try FirmwareImage.loadBundled()
        #expect(image.bytes.count == FirmwareImage.bundledSize)
        #expect(image.sum16 == FirmwareImage.bundledSum16)
        #expect(image.softwareRevision == "K31_MOD_v11")
        #expect(ProjectInfo.license?.hasPrefix("# PolyForm Noncommercial License 1.0.0") == true)
        #expect(image.sha256Hex == FirmwareImage.bundledSHA256)
    }

    @Test func tamperingWithAnyStockOtaRegionIsBlockedOffline() throws {
        let valid = try FirmwareImage.loadBundled()
        let otaProbeOffsets = [0x4264, 0x4480, 0x4EAA, 0x6C00, 0x9CCA, 0xA050, 0xA9B8]
        for offset in otaProbeOffsets {
            var tampered = valid.bytes
            tampered[offset] ^= 0x01
            #expect(throws: FirmwareImageError.self) {
                _ = try FirmwareImage(data: Data(tampered), fileName: "tampered.bin")
            }
        }
    }

    @Test func corruptingOtaTrampolineOrVectorsOrStockRevisionIsBlockedOffline() throws {
        let valid = try FirmwareImage.loadBundled()

        // Corrupt 0x9D76 BL hook target prologue/epilogue
        var badHook = valid.bytes
        badHook[0x9D76] = 0x00
        badHook[0x9D77] = 0x20 // movs r0, #0 instead of BL
        #expect(throws: FirmwareImageError.unsafeOtaDispatcherHook) {
            _ = try FirmwareImage(data: Data(badHook))
        }

        // Corrupt Cortex-M0 boot vector
        var badVec = valid.bytes
        badVec[0] ^= 0x04
        #expect(throws: FirmwareImageError.invalidVectorTable) {
            _ = try FirmwareImage(data: Data(badVec))
        }

        // Unaligned image size
        let unaligned = valid.bytes + [0xFF, 0xFF]
        #expect(throws: FirmwareImageError.unalignedSize(unaligned.count)) {
            _ = try FirmwareImage(data: Data(unaligned))
        }

        // Stock revision string "K31_DEUK_02" rejected for OTA target
        var stockNamed = valid.bytes
        let stockBytes = Array("K31_DEUK_02".utf8)
        stockNamed.replaceSubrange(
            FirmwareImage.softwareRevisionOffset..<(FirmwareImage.softwareRevisionOffset + stockBytes.count),
            with: stockBytes
        )
        #expect(throws: FirmwareImageError.stockRevisionDisallowed) {
            _ = try FirmwareImage(data: Data(stockNamed))
        }
    }

    // MARK: - 2. End-to-End Dual-Bank BLE OTA Flows

    @Test func preflightDryRunVerifiesTransportWithoutWritingFlash() async throws {
        let image = try FirmwareImage.loadBundled()
        let hw = SimulatedPixArtHardware(startInStock: false) // Running K31_MOD_v8D
        let updater = FirmwareUpdater(pacingMilliseconds: 0) { hw }

        let report = try await updater.runPreflightTest(image: image)
        #expect(report.runningRevision == "K31_MOD_v8D")
        #expect(report.requiresAutoRollbackFirst == true)
        #expect(report.physicalFragmentSize == 180)
        #expect(report.objectSize == 4096)
        #expect(report.objectCount == 19)
        #expect(report.targetRevision == "K31_MOD_v11")
        #expect(report.targetChecksum == 0x2C4E)
        // Zero flash blocks written, zero commits, zero resets!
        #expect(hw.wroteObjectCount == 0 && !hw.sentCommit18 && !hw.sentReset22 && !hw.sentRollback35)
        // The keyboard must not be left waiting for an update that never comes.
        #expect(hw.sentAbort28)
    }

    @Test func fullFlashFromStockWritesInactiveBank0AndPreservesStockBank1() async throws {
        let image = try FirmwareImage.loadBundled()
        let hw = SimulatedPixArtHardware(startInStock: true)
        let updater = FirmwareUpdater(pacingMilliseconds: 0) { hw }

        let rebooted = try await updater.flashFirmware(image: image)
        #expect(rebooted.softwareRevision == "K31_MOD_v11")
        #expect(hw.activeBank == 0)
        #expect(hw.wroteObjectCount == 19)
        #expect(hw.banks[0].bytes == image.bytes)
        #expect(hw.banks[0].checksum == 0x2C4E)
        // Stock Bank 1 MUST remain 100% untouched!
        #expect(hw.banks[1].revision == "K31_DEUK_02")
        #expect(hw.banks[1].checksum == 0xD0F3)
    }

    @Test func upgradeFromOlderModAutoRollsBackToStockFirstToProtectBank1() async throws {
        let image = try FirmwareImage.loadBundled()
        let hw = SimulatedPixArtHardware(startInStock: false) // Booted in Bank 0 (K31_MOD_v8D)
        let updater = FirmwareUpdater(pacingMilliseconds: 0) { hw }

        var observedSteps: [FirmwareUpdater.Step] = []
        let rebooted = try await updater.flashFirmware(image: image) { step in
            observedSteps.append(step)
        }

        #expect(hw.sentRollback35 == true)
        #expect(observedSteps.contains(.rollingBackToProtectStock))
        #expect(rebooted.softwareRevision == "K31_MOD_v11")
        #expect(hw.activeBank == 0)
        #expect(hw.banks[0].bytes == image.bytes)
        // Factory Stock Bank 1 was NEVER overwritten!
        #expect(hw.banks[1].revision == "K31_DEUK_02")
        #expect(hw.banks[1].checksum == 0xD0F3)
    }

    @Test func validResumeCheckpointResumesCleanlyWhileMismatchedCheckpointRestartsAtZero() async throws {
        let image = try FirmwareImage.loadBundled()

        // Valid 5-object checkpoint -> transfers only remaining 14 objects and passes 0x18 full-image verification!
        let hwValid = SimulatedPixArtHardware(startInStock: true)
        hwValid.preloadResumePrefix(from: image, objects: 5)
        let updaterValid = FirmwareUpdater(pacingMilliseconds: 0) { hwValid }
        let snap1 = try await updaterValid.flashFirmware(image: image)
        #expect(snap1.softwareRevision == "K31_MOD_v11")
        #expect(hwValid.wroteObjectCount == 14)
        #expect(hwValid.banks[0].bytes == image.bytes)

        // Mismatched checkpoint checksum -> restarts cleanly from object 0 (all 19 objects)
        let hwMismatch = SimulatedPixArtHardware(startInStock: true)
        hwMismatch.preloadResumePrefix(from: image, objects: 5)
        hwMismatch.resumeChecksum ^= 0x1234
        let updaterMismatch = FirmwareUpdater(pacingMilliseconds: 0) { hwMismatch }
        let snap2 = try await updaterMismatch.flashFirmware(image: image)
        #expect(snap2.softwareRevision == "K31_MOD_v11")
        #expect(hwMismatch.wroteObjectCount == 19)
        #expect(hwMismatch.banks[0].bytes == image.bytes)
    }

    // MARK: - 3. Fail-Closed Hardware Safety & Fault-Injection Tests

    @Test func corruptedFragmentAbortsBeforeCommitAndLeavesStockUntouched() async throws {
        let image = try FirmwareImage.loadBundled()
        let hw = SimulatedPixArtHardware(startInStock: true)
        hw.corruptFragmentAtCounter = 40 // Mid-transfer bit flip
        let updater = FirmwareUpdater(pacingMilliseconds: 0) { hw }

        await #expect(throws: OtaUpdateError.self) {
            try await updater.flashFirmware(image: image)
        }
        // CRITICAL: Neither 0x18 commit nor 0x22 reset was sent; keyboard stays in Stock Bank 1!
        #expect(!hw.sentCommit18 && !hw.sentReset22)
        #expect(hw.sentAbort28)
        #expect(hw.activeBank == 1 && hw.banks[1].revision == "K31_DEUK_02")
    }

    @Test func rejectedOrMalformedCommitBlocksReset() async throws {
        let image = try FirmwareImage.loadBundled()

        for badAck in [[0x18, 0xFF, 0x00, 0x00], [0x18, 0x00, 0x00]] as [[UInt8]] {
            let hw = SimulatedPixArtHardware(startInStock: true)
            hw.customCommitAck = badAck
            let updater = FirmwareUpdater(pacingMilliseconds: 0) { hw }

            await #expect(throws: OtaUpdateError.commitRejected(badAck)) {
                try await updater.flashFirmware(image: image)
            }
            #expect(hw.sentCommit18 && !hw.sentReset22 && !hw.sentAbort28)
            #expect(hw.activeBank == 1)
        }
    }

    @Test func lowBatteryAndFailedAutoRollbackBlockBeforeAnyWrite() async throws {
        let image = try FirmwareImage.loadBundled()

        // 1. Low battery (18%) -> blocked before 0x27 / 0x25
        let hwLowBat = SimulatedPixArtHardware(startInStock: true)
        hwLowBat.batteryPercent = 18
        let updaterLowBat = FirmwareUpdater(pacingMilliseconds: 0) { hwLowBat }
        await #expect(throws: OtaUpdateError.lowBattery(18)) {
            try await updaterLowBat.flashFirmware(image: image)
        }
        #expect(hwLowBat.wroteObjectCount == 0 && !hwLowBat.sentCommit18)

        // 2. Auto-rollback fails to boot Stock: 0x23 already reports pending Bank 1 checksum 0xD0F3,
        // while running 0x2A28 stays "K31_MOD_v8D" -> MUST be blocked BEFORE 0x27 / 0x25 so Bank 1 is NEVER written!
        let hwStuckMod = SimulatedPixArtHardware(startInStock: false)
        hwStuckMod.rollbackFailsToReboot = true
        let updaterStuck = FirmwareUpdater(pacingMilliseconds: 0) { hwStuckMod }
        await #expect(throws: OtaUpdateError.autoRollbackFailedVerification(revision: "K31_MOD_v8D", checksum: 0xD0F3)) {
            try await updaterStuck.flashFirmware(image: image)
        }
        #expect(hwStuckMod.wroteObjectCount == 0 && !hwStuckMod.sentCommit18 && !hwStuckMod.sentReset22)
        #expect(hwStuckMod.banks[1].revision == "K31_DEUK_02" && hwStuckMod.banks[1].checksum == 0xD0F3)
    }

    @Test func unknownBatteryBlocksBeforeAnyWrite() async throws {
        let image = try FirmwareImage.loadBundled()
        let hw = SimulatedPixArtHardware(startInStock: true)
        hw.batteryPercent = nil
        await #expect(throws: OtaUpdateError.batteryUnknown) {
            try await FirmwareUpdater(pacingMilliseconds: 0) { hw }.flashFirmware(image: image)
        }
        #expect(hw.wroteObjectCount == 0 && !hw.sentCommit18)
    }

    @Test func batteryReadBeforeTheStockRestartStillCounts() async throws {
        let image = try FirmwareImage.loadBundled()
        let hw = SimulatedPixArtHardware(startInStock: false)
        hw.hidesBatteryInStock = true
        let rebooted = try await FirmwareUpdater(pacingMilliseconds: 0) { hw }.flashFirmware(image: image)
        #expect(rebooted.softwareRevision == "K31_MOD_v11")
    }

    @Test func postFlashVerificationRejectsMissingDisconnectOrUnrebootedFirmware() async throws {
        let image = try FirmwareImage.loadBundled()

        // Missing BLE disconnect after 0x22
        let hwNoDrop = SimulatedPixArtHardware(startInStock: true)
        hwNoDrop.suppressResetDisconnect = true
        let updaterNoDrop = FirmwareUpdater(pacingMilliseconds: 0) { hwNoDrop }
        await #expect(throws: OtaUpdateError.rebootNotObserved) {
            try await updaterNoDrop.flashFirmware(image: image)
        }

        // Disconnect occurred, but MCU stayed on K31_DEUK_02 even though 0x23 header already changed to 0x2C4E!
        let hwNoSwitch = SimulatedPixArtHardware(startInStock: true)
        hwNoSwitch.ignoreRebootBankSwitch = true
        let updaterNoSwitch = FirmwareUpdater(pacingMilliseconds: 0) { hwNoSwitch }
        await #expect(throws: OtaUpdateError.postFlashVerificationFailed(
            runningRevision: "K31_DEUK_02",
            checksum: 0x2C4E,
            expectedRevision: "K31_MOD_v11",
            expectedChecksum: 0x2C4E
        )) {
            try await updaterNoSwitch.flashFirmware(image: image)
        }
    }
}
