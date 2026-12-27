@preconcurrency import CoreBluetooth
import Foundation
#if canImport(UIKit)
import UIKit
#endif

struct OtaPeripheralSnapshot: Equatable, Sendable {
    var uuid: UUID
    var name: String
    var modelNumber: String
    var softwareRevision: String
    var batteryPercent: Int?
    var maxWriteWithoutResponseLength: Int
}

struct OtaNegotiatedState: Equatable, Sendable {
    var status: UInt8
    var newFlow: UInt8
    var resumeObjectOffset: UInt16
    var resumeChecksum: UInt16
    var maxObjectSize: UInt32
    var mtuSize: UInt16
    var prnThreshold: UInt16
    var specResult: UInt8
}

struct OtaPreflightReport: Equatable, Sendable {
    var deviceUUID: UUID
    var deviceName: String
    var runningRevision: String
    var runningChecksum: UInt16
    var requiresAutoRollbackFirst: Bool
    var batteryPercent: Int?
    var physicalFragmentSize: Int
    var objectSize: Int
    var objectCount: Int
    var resumeObject: Int
    var targetRevision: String
    var targetSize: Int
    var targetChecksum: UInt16
}

enum OtaUpdateError: LocalizedError, Equatable {
    case bluetoothOff, bluetoothDenied, bluetoothUnsupported
    case keyboardNotFound
    case nonMatchingDevice(model: String, revision: String)
    case lowBattery(Int)
    case batteryUnknown
    case unverifiedStockState(revision: String, checksum: UInt16)
    case autoRollbackRejected
    case autoRollbackFailedVerification(revision: String, checksum: UInt16)
    case unlockFailed([UInt8])
    case invalidFirmwareInfoReply([UInt8])
    case invalidInitReply([UInt8])
    case deviceRejectedSpec(code: UInt8, reason: String)
    case invalidTransportParameters(String)
    case createObjectTimeout(Int)
    case runningChecksumMismatch(object: Int, expected: UInt16, actual: UInt16)
    case checksumAckTimeout(object: Int)
    case commitRejected([UInt8])
    case commitTimeout
    case rebootNotObserved
    case reconnectTimeout
    case postFlashVerificationFailed(runningRevision: String, checksum: UInt16, expectedRevision: String, expectedChecksum: UInt16)
    case disconnectedDuringTransfer(String)
    case linkError(String)

    var errorDescription: String? {
        switch self {
        case .bluetoothOff:
            String(localized: "Bluetooth is turned off. Turn it on in Settings, then try again.")
        case .bluetoothDenied:
            String(localized: "Bluetooth permission is denied for K31 Studio. Enable it in Settings > Privacy & Security > Bluetooth.")
        case .bluetoothUnsupported:
            String(localized: "This device does not support Bluetooth Low Energy.")
        case .keyboardNotFound:
            String(localized: "No K31 keyboard found. Unfold the keyboard, press a key to wake it, and make sure it is paired.")
        case .nonMatchingDevice(let model, let rev):
            String(localized: "Refusing to flash unrecognized device (model \(model), revision \(rev)).")
        case .lowBattery(let pct):
            String(localized: "Battery is \(pct)%. Charge the keyboard to at least 25% before updating firmware.")
        case .batteryUnknown:
            String(localized: "Couldn’t read the keyboard’s battery level, so nothing was written. Wake the keyboard, make sure it’s charged to at least 25%, then try again.")
        case .unverifiedStockState(let rev, let sum):
            String(localized: "Safety block: active firmware bank state is inconsistent (revision \(rev), checksum \(String(format: "0x%04X", sum))). Power-cycle the keyboard with its side switch and try again.")
        case .autoRollbackRejected:
            String(localized: "Safety block: the keyboard refused to switch back to Stock Bank 1 before flashing, so nothing was written. Stock firmware was protected.")
        case .autoRollbackFailedVerification(let rev, let sum):
            String(localized: "Safety block: after restarting to protect Stock Bank 1, the keyboard reported \(rev) (\(String(format: "0x%04X", sum))) instead of K31_DEUK_02 (0xD0F3). Flashing was cancelled before any erase or write.")
        case .unlockFailed:
            String(localized: "Could not unlock the keyboard’s FF01 update channel (0x10).")
        case .invalidFirmwareInfoReply:
            String(localized: "The keyboard returned an unreadable firmware header reply (0x23).")
        case .invalidInitReply:
            String(localized: "The keyboard returned an invalid OTA negotiation frame (0x27).")
        case .deviceRejectedSpec(_, let reason):
            String(localized: "The keyboard rejected the firmware image during pre-flight check (\(reason)). Nothing was written.")
        case .invalidTransportParameters(let detail):
            String(localized: "Unsafe BLE OTA transport parameters (\(detail)). Nothing was written.")
        case .createObjectTimeout(let idx):
            String(localized: "Timed out creating 4 KB flash block \(idx + 1) (0x25). Do not reset; active Stock Bank 1 remains untouched.")
        case .runningChecksumMismatch(let obj, let exp, let got):
            String(localized: "Block \(obj + 1) running checksum mismatch (expected \(String(format: "0x%04X", exp)), got \(String(format: "0x%04X", got))). Commit was blocked to protect your keyboard.")
        case .checksumAckTimeout(let obj):
            String(localized: "Timed out waiting for block \(obj + 1) checksum confirmation (0x17). Commit was blocked; active Stock Bank 1 remains bootable.")
        case .commitRejected(let frame):
            String(localized: "The keyboard rejected final image verification (0x18 reply \(Self.hex(frame))). Reset was NOT sent; active Stock Bank 1 remains untouched.")
        case .commitTimeout:
            String(localized: "Timed out waiting for final commit confirmation (0x18). Reset was NOT sent; power-cycle the keyboard and run Pre-Flight Test first.")
        case .rebootNotObserved:
            String(localized: "The update committed, but the keyboard did not disconnect to reboot within 6 seconds. Turn the keyboard off and back on to complete startup.")
        case .reconnectTimeout:
            String(localized: "The keyboard restarted, but did not reconnect within 18 seconds. Press a key on the keyboard to wake it, then tap Connect.")
        case .postFlashVerificationFailed(let rev, let sum, let expRev, let expSum):
            String(localized: "Post-flash verification failed: keyboard booted \(rev) (\(String(format: "0x%04X", sum))) instead of \(expRev) (\(String(format: "0x%04X", expSum))).")
        case .disconnectedDuringTransfer(let detail):
            String(localized: "Bluetooth disconnected during transfer (\(detail)). Active Stock Bank 1 was not altered; wake the keyboard and try again.")
        case .linkError(let detail):
            String(localized: "Bluetooth error: \(detail)")
        }
    }

    fileprivate static func hex(_ bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02X", $0) }.joined(separator: " ")
    }
}

/// Abstract BLE OTA radio transport so the exact same `FirmwareUpdater` state machine
/// runs against real CoreBluetooth hardware and deterministic fault-injecting unit tests.
@MainActor
protocol OtaRadioSession: AnyObject {
    var dispatchCounter: Int { get }
    func openTarget(pinnedUUID: UUID?) async throws -> OtaPeripheralSnapshot
    func enableNotifications() async throws
    func writeControl(_ bytes: [UInt8], timeout: Double) async throws
    func readControl(timeout: Double) async throws -> [UInt8]
    func drainNotifications()
    func writePayloadFragment(_ bytes: [UInt8]) async throws
    func nextNotification(timeout: Double) async throws -> (frame: [UInt8], counter: Int)
    func triggerResetAndReconnect(resetCommand: [UInt8], pinnedUUID: UUID) async throws -> (snapshot: OtaPeripheralSnapshot, observedDisconnect: Bool)
    func close()
}

/// Hardened PixArt PAR2860 Dual-Bank BLE OTA Updater.
///
/// Safety invariants:
/// 1. Offline `FirmwareImage` verification must pass all 6 gates (including SHA-256 parity on all 7 stock OTA regions).
/// 2. Battery must be known and >= 25% before any write.
/// 3. **Bank 1 Stock Protection**: Refuses to send `0x25` object writes unless the keyboard is CURRENTLY booted into
///    verified Stock `K31_DEUK_02` (`0x2A28 == "K31_DEUK_02"` AND `0x23 sum16 == 0xD0F3`). When upgrading from an
///    older `K31_MOD_v*` build, automatically performs `0x35` rollback to Stock and verifies the reboot first!
/// 4. Every 4 KB object requires a matching `0x17` running `sum16` ACK before advancing.
/// 5. `0x22` reset is NEVER sent unless `0x18` returns a 4-byte `[0x18, 0x00, .., ..]` success frame.
/// 6. Post-flash boot requires an observed BLE disconnect, reconnect to the pinned UUID, changed `0x2A28` matching
///    `image.softwareRevision`, and `0x23 sum16` matching `image.sum16`.
@MainActor
final class FirmwareUpdater {
    static let minimumBatteryPercent = 25

    enum Step: Equatable, Sendable {
        case idle
        case connecting
        case verifyingPreflight
        case rollingBackToProtectStock
        case transferring(completedObjects: Int, totalObjects: Int, fraction: Double)
        case committing
        case rebootingAndVerifying
        case preflightPassed(OtaPreflightReport)
        case completed(revision: String, checksum: UInt16)
    }

    private let makeSession: @MainActor () -> any OtaRadioSession
    private let fragmentPacingNanoseconds: UInt64
    /// `0x27` was sent and neither `0x18` nor `0x28` has followed. The stock firmware treats this
    /// as an update in progress, which holds off sleep until it is aborted or the keyboard restarts.
    private var hasOpenOtaState = false

    init(
        pacingMilliseconds: UInt64 = 10,
        makeSession: @escaping @MainActor () -> any OtaRadioSession
    ) {
        self.fragmentPacingNanoseconds = pacingMilliseconds * 1_000_000
        self.makeSession = makeSession
    }

    /// Runs a 100% read-only / non-destructive hardware & transport readiness test (`0x10` -> `0x23` -> `0x27` or bank check).
    /// Zero flash sectors are erased or written.
    func runPreflightTest(
        image: FirmwareImage,
        pinnedUUID: UUID? = nil,
        onStep: @escaping @MainActor (Step) -> Void = { _ in }
    ) async throws -> OtaPreflightReport {
        let session = makeSession()
        defer { session.close() }
        do {
            let report = try await inspect(image: image, pinnedUUID: pinnedUUID, session: session, onStep: onStep)
            await abortOpenOtaState(session)
            return report
        } catch {
            await abortOpenOtaState(session)
            throw error
        }
    }

    private func inspect(
        image: FirmwareImage,
        pinnedUUID: UUID?,
        session: any OtaRadioSession,
        onStep: @escaping @MainActor (Step) -> Void
    ) async throws -> OtaPreflightReport {
        onStep(.connecting)
        let snap = try await session.openTarget(pinnedUUID: pinnedUUID)
        try validateDeviceIdentity(snap)
        try await session.enableNotifications()

        onStep(.verifyingPreflight)
        let (runningSum, battery) = try await inspectDeviceAndBattery(session: session, snapshot: snap)
        let needsRollback: Bool
        if snap.softwareRevision == KeyboardClient.stockRevision {
            guard runningSum == KeyboardClient.stockChecksum else {
                throw OtaUpdateError.unverifiedStockState(revision: snap.softwareRevision, checksum: runningSum)
            }
            needsRollback = false
        } else if snap.softwareRevision.hasPrefix("K31_MOD_v") || snap.softwareRevision.hasPrefix("K31_STG1_") {
            needsRollback = true
        } else {
            throw OtaUpdateError.nonMatchingDevice(model: snap.modelNumber, revision: snap.softwareRevision)
        }

        let (_, plan) = try await negotiate0x27(
            session: session,
            snapshot: snap,
            image: image,
            runningChecksum: runningSum,
            batteryPercent: battery,
            requiresAutoRollbackFirst: needsRollback
        )
        onStep(.preflightPassed(plan))
        return plan
    }

    /// Ends an update that was negotiated but not committed (`0x28`). This only clears state in
    /// the keyboard's RAM; finished blocks stay resumable. It also locks FF01 again.
    private func abortOpenOtaState(_ session: any OtaRadioSession) async {
        guard hasOpenOtaState else { return }
        hasOpenOtaState = false
        try? await session.writeControl([0x28, 0x00], timeout: 3)
    }

    /// Performs a full, Bank-1-preserving BLE OTA flash + post-reboot verification.
    @discardableResult
    func flashFirmware(
        image: FirmwareImage,
        pinnedUUID: UUID? = nil,
        onStep: @escaping @MainActor (Step) -> Void = { _ in }
    ) async throws -> OtaPeripheralSnapshot {
        #if canImport(UIKit)
        let previousIdleTimer = UIApplication.shared.isIdleTimerDisabled
        UIApplication.shared.isIdleTimerDisabled = true
        // Keeps the transfer running for a while if the person leaves the app. If the time runs
        // out before the commit, nothing is activated and the next attempt resumes.
        var backgroundTask = UIBackgroundTaskIdentifier.invalid
        func endBackgroundTask() {
            guard backgroundTask != .invalid else { return }
            UIApplication.shared.endBackgroundTask(backgroundTask)
            backgroundTask = .invalid
        }
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "K31 firmware update") {
            endBackgroundTask()
        }
        defer {
            UIApplication.shared.isIdleTimerDisabled = previousIdleTimer
            endBackgroundTask()
        }
        #endif

        let session = makeSession()
        defer { session.close() }
        do {
            return try await transferAndVerify(image: image, pinnedUUID: pinnedUUID, session: session, onStep: onStep)
        } catch {
            await abortOpenOtaState(session)
            throw error
        }
    }

    private func transferAndVerify(
        image: FirmwareImage,
        pinnedUUID: UUID?,
        session: any OtaRadioSession,
        onStep: @escaping @MainActor (Step) -> Void
    ) async throws -> OtaPeripheralSnapshot {
        onStep(.connecting)
        var snap = try await session.openTarget(pinnedUUID: pinnedUUID)
        let targetUUID = snap.uuid
        try validateDeviceIdentity(snap)
        try await session.enableNotifications()

        onStep(.verifyingPreflight)
        var (runningSum, battery) = try await inspectDeviceAndBattery(session: session, snapshot: snap)

        // CRITICAL HARDENING: If currently running custom firmware in Bank 0, roll back to
        // Stock Bank 1 (K31_DEUK_02 / 0xD0F3) first so normal OTA writes to Bank 0 and NEVER touches Stock Bank 1!
        if snap.softwareRevision != KeyboardClient.stockRevision {
            guard snap.softwareRevision.hasPrefix("K31_MOD_v") || snap.softwareRevision.hasPrefix("K31_STG1_") else {
                throw OtaUpdateError.nonMatchingDevice(model: snap.modelNumber, revision: snap.softwareRevision)
            }
            onStep(.rollingBackToProtectStock)
            try await session.writeControl([0x35, 0xA5, 0x5A], timeout: 5)
            let armReply = try await session.readControl(timeout: 5)
            guard armReply.count >= 4, armReply[0] == 0x0E, armReply[2] == 0x35, armReply[3] == 0x00 else {
                throw OtaUpdateError.autoRollbackRejected
            }
            let rebooted = try await session.triggerResetAndReconnect(
                resetCommand: [0x35, 0x5A, 0xA5],
                pinnedUUID: targetUUID
            )
            guard rebooted.observedDisconnect else {
                throw OtaUpdateError.rebootNotObserved
            }
            snap = rebooted.snapshot
            try await session.enableNotifications()
            let (afterRollbackSum, batteryAfterRollback) = try await inspectDeviceAndBattery(
                session: session,
                snapshot: snap,
                lastKnownBattery: battery
            )
            guard snap.softwareRevision == KeyboardClient.stockRevision,
                  afterRollbackSum == KeyboardClient.stockChecksum
            else {
                throw OtaUpdateError.autoRollbackFailedVerification(
                    revision: snap.softwareRevision,
                    checksum: afterRollbackSum
                )
            }
            runningSum = afterRollbackSum
            battery = batteryAfterRollback
        } else {
            guard runningSum == KeyboardClient.stockChecksum else {
                throw OtaUpdateError.unverifiedStockState(revision: snap.softwareRevision, checksum: runningSum)
            }
        }

        // Now we are 100% verified running Stock K31_DEUK_02 (0xD0F3) in Bank 1; inactive Bank 0 is our target!
        let beforeSwRev = snap.softwareRevision
        let (state, plan) = try await negotiate0x27(
            session: session,
            snapshot: snap,
            image: image,
            runningChecksum: runningSum,
            batteryPercent: battery,
            requiresAutoRollbackFirst: false
        )

        let fragmented = plan.physicalFragmentSize < Int(state.mtuSize)
        for objIndex in plan.resumeObject..<plan.objectCount {
            let start = objIndex * plan.objectSize
            let end = min(start + plan.objectSize, image.bytes.count)
            let expectedRunningSum = FirmwareImage.computeSum16(image.bytes[0..<end])

            let fraction = Double(objIndex) / Double(max(1, plan.objectCount))
            onStep(.transferring(completedObjects: objIndex, totalObjects: plan.objectCount, fraction: fraction))

            session.drainNotifications()
            var createCmd: [UInt8] = [0x25]
            createCmd += Self.putU32le(UInt32(start))
            createCmd += Self.putU32le(state.maxObjectSize) // 4096 even on final partial object
            try await session.writeControl(createCmd, timeout: 6)
            _ = try await waitNotification(
                session: session,
                expectedOpcode: 0x25,
                ignoreStale17: true,
                timeout: 10,
                onTimeoutError: .createObjectTimeout(objIndex)
            )

            let minCounter = session.dispatchCounter + 1
            session.drainNotifications()

            var cursor = start
            while cursor < end {
                let nextEnd = min(cursor + plan.physicalFragmentSize, end)
                try await session.writePayloadFragment(Array(image.bytes[cursor..<nextEnd]))
                cursor = nextEnd
                if fragmentPacingNanoseconds > 0 && cursor < end {
                    try await Task.sleep(nanoseconds: fragmentPacingNanoseconds)
                }
            }

            try await waitChecksum17(
                session: session,
                objectIndex: objIndex,
                expectedChecksum: expectedRunningSum,
                minCounter: minCounter,
                allowSkipIntermediate: fragmented,
                timeout: 10
            )
            let doneFraction = Double(objIndex + 1) / Double(max(1, plan.objectCount))
            onStep(.transferring(completedObjects: objIndex + 1, totalObjects: plan.objectCount, fraction: doneFraction))
        }

        // Finalize & commit (0x18) — fail-closed before reset!
        onStep(.committing)
        var cmd18: [UInt8] = [0x18]
        cmd18 += Self.putU32le(UInt32(image.bytes.count))
        cmd18 += Self.putU16le(image.sum16)
        cmd18 += Array("1.0.1".utf8)
        session.drainNotifications()
        // From here the outcome belongs to the keyboard, so never follow up with an abort.
        hasOpenOtaState = false
        try await session.writeControl(cmd18, timeout: 10)
        let ack18 = try await waitNotification(
            session: session,
            expectedOpcode: 0x18,
            ignoreStale17: true,
            timeout: 30,
            onTimeoutError: .commitTimeout
        )
        guard Self.isCommitAckSuccess(ack18) else {
            throw OtaUpdateError.commitRejected(ack18)
        }

        // Send 0x22 reset and verify reboot into target image on the pinned UUID
        onStep(.rebootingAndVerifying)
        let rebooted = try await session.triggerResetAndReconnect(
            resetCommand: [0x22, 0x00],
            pinnedUUID: targetUUID
        )
        // Without a disconnect the session has no usable link, so report this before using it.
        guard rebooted.observedDisconnect else {
            throw OtaUpdateError.rebootNotObserved
        }
        try await session.enableNotifications()
        let afterSum = try await unlockAndReadChecksum(session: session)
        guard Self.verifyPostFlashBoot(
            beforeSwRev: beforeSwRev,
            afterSwRev: rebooted.snapshot.softwareRevision,
            afterSum16: afterSum,
            expectedTargetSum16: image.sum16,
            expectedTargetRev: image.softwareRevision,
            observedDisconnect: rebooted.observedDisconnect
        ) else {
            throw OtaUpdateError.postFlashVerificationFailed(
                runningRevision: rebooted.snapshot.softwareRevision,
                checksum: afterSum,
                expectedRevision: image.softwareRevision,
                expectedChecksum: image.sum16
            )
        }

        onStep(.completed(revision: rebooted.snapshot.softwareRevision, checksum: afterSum))
        return rebooted.snapshot
    }

    // MARK: - Helpers & Protocol Verification

    static func isCommitAckSuccess(_ frame: [UInt8]) -> Bool {
        frame.count == 4 && frame[0] == 0x18 && frame[1] == 0x00
    }

    static func verifyPostFlashBoot(
        beforeSwRev: String,
        afterSwRev: String,
        afterSum16: UInt16,
        expectedTargetSum16: UInt16,
        expectedTargetRev: String,
        observedDisconnect: Bool
    ) -> Bool {
        guard observedDisconnect else { return false }
        guard !beforeSwRev.isEmpty, !afterSwRev.isEmpty else { return false }
        guard afterSwRev != beforeSwRev else { return false }
        guard afterSwRev == expectedTargetRev else { return false }
        guard afterSum16 == expectedTargetSum16 else { return false }
        return true
    }

    private func validateDeviceIdentity(_ snap: OtaPeripheralSnapshot) throws {
        let matches = snap.modelNumber.contains("PAR2801")
            || snap.softwareRevision.contains("K31")
            || snap.softwareRevision.contains("B077T")
            || snap.name.localizedCaseInsensitiveContains("wirelesskeyboard")
        guard matches, !snap.softwareRevision.isEmpty else {
            throw OtaUpdateError.nonMatchingDevice(model: snap.modelNumber, revision: snap.softwareRevision)
        }
    }

    private func unlockAndReadChecksum(session: any OtaRadioSession) async throws -> UInt16 {
        try await session.writeControl([0x10, 0x00], timeout: 5)
        let r10 = try await session.readControl(timeout: 5)
        guard r10 == [0x0E, 0x02, 0x10, 0x00] else {
            throw OtaUpdateError.unlockFailed(r10)
        }
        try await session.writeControl([0x23, 0x00], timeout: 5)
        let r23 = try await session.readControl(timeout: 5)
        guard r23.count == 11, r23[0] == 0x0E, r23[1] == 0x09, r23[2] == 0x23, r23[3] == 0x00 else {
            throw OtaUpdateError.invalidFirmwareInfoReply(r23)
        }
        return Self.u16le(r23, 9)
    }

    private func inspectDeviceAndBattery(
        session: any OtaRadioSession,
        snapshot: OtaPeripheralSnapshot,
        lastKnownBattery: Int? = nil
    ) async throws -> (checksum: UInt16, battery: Int) {
        let sum = try await unlockAndReadChecksum(session: session)
        var battery = snapshot.batteryPercent
        if battery == nil && snapshot.softwareRevision.hasPrefix("K31_MOD_v") {
            let statusPage: UInt8 = (snapshot.softwareRevision.hasPrefix("K31_MOD_v7") || snapshot.softwareRevision.hasPrefix("K31_MOD_v8")) ? 4 : 6
            try? await session.writeControl([0x30, statusPage], timeout: 3)
            if let page = try? await session.readControl(timeout: 3), page.count == 19, page[0] == 0x0E, page[2] == 0x30 {
                battery = Int(page[6]) // reply[3 + 3] = REG_BAT_PCT
            }
        }
        guard let level = battery ?? lastKnownBattery else {
            throw OtaUpdateError.batteryUnknown
        }
        guard level >= Self.minimumBatteryPercent else {
            throw OtaUpdateError.lowBattery(level)
        }
        return (sum, level)
    }

    private func negotiate0x27(
        session: any OtaRadioSession,
        snapshot: OtaPeripheralSnapshot,
        image: FirmwareImage,
        runningChecksum: UInt16,
        batteryPercent: Int?,
        requiresAutoRollbackFirst: Bool
    ) async throws -> (OtaNegotiatedState, OtaPreflightReport) {
        var cmd27: [UInt8] = [0x27]
        cmd27 += Self.putU32le(UInt32(image.bytes.count))
        cmd27.append(0x00)
        hasOpenOtaState = true
        try await session.writeControl(cmd27, timeout: 5)
        try await Task.sleep(for: .milliseconds(50))
        let r27 = try await session.readControl(timeout: 5)
        guard r27.count == 18, r27[0] == 0x0E, r27[1] == 0x10, r27[2] == 0x27 else {
            throw OtaUpdateError.invalidInitReply(r27)
        }

        let state = OtaNegotiatedState(
            status: r27[3],
            newFlow: r27[4],
            resumeObjectOffset: Self.u16le(r27, 5),
            resumeChecksum: Self.u16le(r27, 7),
            maxObjectSize: Self.u32le(r27, 9),
            mtuSize: Self.u16le(r27, 13),
            prnThreshold: Self.u16le(r27, 15),
            specResult: r27[17]
        )

        guard state.status == 0 else {
            throw OtaUpdateError.invalidTransportParameters("0x27 status \(state.status)")
        }
        guard state.newFlow == 1 else {
            throw OtaUpdateError.invalidTransportParameters("new_flow=\(state.newFlow)")
        }
        guard state.specResult == 1 else {
            throw OtaUpdateError.deviceRejectedSpec(code: state.specResult, reason: Self.specReason(state.specResult))
        }
        guard state.maxObjectSize >= 4 && state.maxObjectSize <= 4096 && state.maxObjectSize % 4 == 0 else {
            throw OtaUpdateError.invalidTransportParameters("max_object_size=\(state.maxObjectSize)")
        }
        guard state.mtuSize >= 4 && state.mtuSize % 4 == 0 else {
            throw OtaUpdateError.invalidTransportParameters("mtu_size=\(state.mtuSize)")
        }
        guard state.prnThreshold > 0 else {
            throw OtaUpdateError.invalidTransportParameters("prn_threshold=0")
        }

        let physFrag = min(Int(state.mtuSize), snapshot.maxWriteWithoutResponseLength) & ~3
        guard physFrag >= 4 else {
            throw OtaUpdateError.invalidTransportParameters("fragment_size=\(physFrag)")
        }

        let objSize = Int(state.maxObjectSize)
        let objCount = (image.bytes.count + objSize - 1) / objSize
        var resumeObj = Int(state.resumeObjectOffset)
        if resumeObj < 0 || resumeObj > objCount { resumeObj = 0 }
        if resumeObj > 0 {
            let resumeEnd = min(resumeObj * objSize, image.bytes.count)
            if FirmwareImage.computeSum16(image.bytes[0..<resumeEnd]) != state.resumeChecksum {
                resumeObj = 0
            }
        }

        let report = OtaPreflightReport(
            deviceUUID: snapshot.uuid,
            deviceName: snapshot.name,
            runningRevision: snapshot.softwareRevision,
            runningChecksum: runningChecksum,
            requiresAutoRollbackFirst: requiresAutoRollbackFirst,
            batteryPercent: batteryPercent,
            physicalFragmentSize: physFrag,
            objectSize: objSize,
            objectCount: objCount,
            resumeObject: resumeObj,
            targetRevision: image.softwareRevision,
            targetSize: image.bytes.count,
            targetChecksum: image.sum16
        )
        return (state, report)
    }

    private func waitNotification(
        session: any OtaRadioSession,
        expectedOpcode: UInt8,
        ignoreStale17: Bool,
        timeout: Double,
        onTimeoutError: OtaUpdateError
    ) async throws -> [UInt8] {
        let deadline = ContinuousClock.now + .seconds(timeout)
        while true {
            let now = ContinuousClock.now
            guard now < deadline else { throw onTimeoutError }
            let remaining = max(0.1, Double((deadline - now).components.seconds) + Double((deadline - now).components.attoseconds) / 1e18)
            do {
                let (frame, _) = try await session.nextNotification(timeout: remaining)
                guard let op = frame.first else {
                    throw OtaUpdateError.linkError("Empty OTA notification")
                }
                if ignoreStale17 && op == 0x17 && (frame.count == 3 || frame.count == 4) {
                    continue
                }
                guard op == expectedOpcode else {
                    throw OtaUpdateError.linkError("Unexpected OTA notification \(OtaUpdateError.hex(frame))")
                }
                return frame
            } catch OtaUpdateError.linkError(let msg) where msg == "notify_timeout" {
                throw onTimeoutError
            }
        }
    }

    private func waitChecksum17(
        session: any OtaRadioSession,
        objectIndex: Int,
        expectedChecksum: UInt16,
        minCounter: Int,
        allowSkipIntermediate: Bool,
        timeout: Double
    ) async throws {
        let deadline = ContinuousClock.now + .seconds(timeout)
        var lastMismatch: UInt16?
        while true {
            let now = ContinuousClock.now
            guard now < deadline else {
                if let bad = lastMismatch {
                    throw OtaUpdateError.runningChecksumMismatch(object: objectIndex, expected: expectedChecksum, actual: bad)
                }
                throw OtaUpdateError.checksumAckTimeout(object: objectIndex)
            }
            let remaining = max(0.1, Double((deadline - now).components.seconds) + Double((deadline - now).components.attoseconds) / 1e18)
            let item: (frame: [UInt8], counter: Int)
            do {
                item = try await session.nextNotification(timeout: remaining)
            } catch OtaUpdateError.linkError(let msg) where msg == "notify_timeout" {
                if let bad = lastMismatch {
                    throw OtaUpdateError.runningChecksumMismatch(object: objectIndex, expected: expectedChecksum, actual: bad)
                }
                throw OtaUpdateError.checksumAckTimeout(object: objectIndex)
            }

            let frame = item.frame
            guard frame.first == 0x17, (frame.count == 3 || frame.count == 4) else {
                throw OtaUpdateError.linkError("Malformed 0x17 ACK \(OtaUpdateError.hex(frame))")
            }
            let got = frame.count == 3 ? Self.u16le(frame, 1) : Self.u16le(frame, 2)
            if item.counter < minCounter { continue }
            if got != expectedChecksum {
                if allowSkipIntermediate {
                    lastMismatch = got
                    continue
                }
                throw OtaUpdateError.runningChecksumMismatch(object: objectIndex, expected: expectedChecksum, actual: got)
            }
            return
        }
    }

    private static func specReason(_ code: UInt8) -> String {
        switch code {
        case 1: "OK"
        case 2: "FW_OUT_OF_BOUNDS"
        case 3: "PROCESS_ILLEGAL"
        case 4: "RECONNECT"
        case 5: "FW_IMG_VERSION_ERROR"
        case 6: "LOW_BATTERY"
        default: "CODE_\(code)"
        }
    }

    private static func u16le(_ bytes: [UInt8], _ off: Int) -> UInt16 {
        UInt16(bytes[off]) | (UInt16(bytes[off + 1]) << 8)
    }

    private static func u32le(_ bytes: [UInt8], _ off: Int) -> UInt32 {
        UInt32(bytes[off])
            | (UInt32(bytes[off + 1]) << 8)
            | (UInt32(bytes[off + 2]) << 16)
            | (UInt32(bytes[off + 3]) << 24)
    }

    private static func putU16le(_ v: UInt16) -> [UInt8] {
        [UInt8(v & 0xFF), UInt8(v >> 8)]
    }

    private static func putU32le(_ v: UInt32) -> [UInt8] {
        [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 24) & 0xFF)]
    }
}

// MARK: - Live CoreBluetooth Radio Session

@MainActor
final class CoreBluetoothOtaSession: NSObject, OtaRadioSession {
    private static let ff00UUID = CBUUID(string: "FF00")
    private static let ff01UUID = CBUUID(string: "FF01")
    private static let disUUID = CBUUID(string: "180A")
    private static let modelUUID = CBUUID(string: "2A24")
    private static let swRevUUID = CBUUID(string: "2A28")
    private static let batServiceUUID = CBUUID(string: "180F")
    private static let batLevelUUID = CBUUID(string: "2A19")
    private static let hidUUID = CBUUID(string: "1812")
    private static let notifyOpcodes: Set<UInt8> = [0x17, 0x18, 0x25]

    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var ff01: CBCharacteristic?
    private var pinnedTarget: UUID?
    private var expectingResetDisconnect = false
    private var isLinked = false

    private(set) var dispatchCounter = 0
    private var notifyQueue: [([UInt8], Int)] = []

    private let powerWaiter = OtaWaiter<Void>()
    private let scanWaiter = OtaWaiter<CBPeripheral>()
    private let connectWaiter = OtaWaiter<Void>()
    private let servicesWaiter = OtaWaiter<Void>()
    private let charsWaiter = OtaWaiter<Void>()
    private let notifyStateWaiter = OtaWaiter<Void>()
    private let writeWaiter = OtaWaiter<Void>()
    private let readWaiter = OtaWaiter<[UInt8]>()
    private let notifyWaiter = OtaWaiter<([UInt8], Int)>()
    private let wnrWaiter = OtaWaiter<Void>()
    private let disconnectWaiter = OtaWaiter<Void>()

    func openTarget(pinnedUUID: UUID?) async throws -> OtaPeripheralSnapshot {
        let central = try await ensurePoweredOn()
        let target = try await locatePeripheral(central: central, pinnedUUID: pinnedUUID, scanSeconds: 10)
        return try await connectAndInspect(peripheral: target, central: central, connectSeconds: 10, timeoutError: .keyboardNotFound)
    }

    func enableNotifications() async throws {
        guard isLinked, let peripheral, let ff01 else { throw OtaUpdateError.disconnectedDuringTransfer("not connected") }
        try await notifyStateWaiter.wait(seconds: 5, timeoutError: .linkError("Timed out enabling FF01 notifications")) {
            peripheral.setNotifyValue(true, for: ff01)
        }
        try await Task.sleep(for: .milliseconds(120))
    }

    func writeControl(_ bytes: [UInt8], timeout: Double) async throws {
        guard isLinked, let peripheral, let ff01 else { throw OtaUpdateError.disconnectedDuringTransfer("not connected") }
        try await writeWaiter.wait(seconds: timeout, timeoutError: .linkError("Timed out writing \(OtaUpdateError.hex(bytes))")) {
            peripheral.writeValue(Data(bytes), for: ff01, type: .withResponse)
        }
    }

    func readControl(timeout: Double) async throws -> [UInt8] {
        guard isLinked, let peripheral, let ff01 else { throw OtaUpdateError.disconnectedDuringTransfer("not connected") }
        return try await readWaiter.wait(seconds: timeout, timeoutError: .linkError("Timed out reading FF01")) {
            peripheral.readValue(for: ff01)
        }
    }

    func drainNotifications() {
        notifyQueue.removeAll()
    }

    func writePayloadFragment(_ bytes: [UInt8]) async throws {
        guard isLinked, let peripheral, let ff01 else { throw OtaUpdateError.disconnectedDuringTransfer("not connected") }
        if !peripheral.canSendWriteWithoutResponse {
            try await wnrWaiter.wait(seconds: 5, timeoutError: .linkError("Timed out waiting for BLE write buffer")) {}
        }
        guard isLinked else { throw OtaUpdateError.disconnectedDuringTransfer("link dropped") }
        dispatchCounter += 1
        peripheral.writeValue(Data(bytes), for: ff01, type: .withoutResponse)
    }

    func nextNotification(timeout: Double) async throws -> (frame: [UInt8], counter: Int) {
        if !notifyQueue.isEmpty {
            return notifyQueue.removeFirst()
        }
        return try await notifyWaiter.wait(seconds: timeout, timeoutError: .linkError("notify_timeout")) {}
    }

    func triggerResetAndReconnect(
        resetCommand: [UInt8],
        pinnedUUID: UUID
    ) async throws -> (snapshot: OtaPeripheralSnapshot, observedDisconnect: Bool) {
        guard isLinked, let peripheral, let ff01, let central else {
            throw OtaUpdateError.disconnectedDuringTransfer("not connected")
        }
        if !peripheral.canSendWriteWithoutResponse {
            try? await wnrWaiter.wait(seconds: 3, timeoutError: .linkError("wnr_timeout")) {}
        }
        expectingResetDisconnect = true
        var sawDisconnect = false
        do {
            try await disconnectWaiter.wait(seconds: 6, timeoutError: .rebootNotObserved) {
                peripheral.writeValue(Data(resetCommand), for: ff01, type: .withoutResponse)
            }
            sawDisconnect = true
        } catch {
            sawDisconnect = false
        }
        expectingResetDisconnect = false
        isLinked = false
        self.ff01 = nil
        notifyQueue.removeAll()
        if !sawDisconnect {
            return (
                OtaPeripheralSnapshot(
                    uuid: pinnedUUID,
                    name: peripheral.name ?? "WirelessKeyboard",
                    modelNumber: "",
                    softwareRevision: "",
                    batteryPercent: nil,
                    maxWriteWithoutResponseLength: 20
                ),
                false
            )
        }

        try await Task.sleep(for: .milliseconds(1500))
        // Connect to the known peripheral instead of scanning: the system usually reconnects its
        // paired keyboard first, and a connected keyboard may no longer advertise.
        let snap = try await connectAndInspect(
            peripheral: peripheral,
            central: central,
            connectSeconds: 18,
            timeoutError: .reconnectTimeout
        )
        return (snap, true)
    }

    func close() {
        isLinked = false
        expectingResetDisconnect = false
        ff01 = nil
        central?.stopScan()
        if let peripheral { central?.cancelPeripheralConnection(peripheral) }
        peripheral = nil
        failAllWaiters(.disconnectedDuringTransfer("closed"))
    }

    // MARK: - Connection & Discovery

    private func ensurePoweredOn() async throws -> CBCentralManager {
        let central = central ?? CBCentralManager(delegate: self, queue: .main)
        self.central = central
        switch central.state {
        case .poweredOn: return central
        case .poweredOff: throw OtaUpdateError.bluetoothOff
        case .unauthorized: throw OtaUpdateError.bluetoothDenied
        case .unsupported: throw OtaUpdateError.bluetoothUnsupported
        default:
            try await powerWaiter.wait(seconds: 30, timeoutError: .bluetoothOff) {}
            return central
        }
    }

    private static func matchesKeyboard(_ p: CBPeripheral, localName: String? = nil, pinnedUUID: UUID?) -> Bool {
        if let pinnedUUID { return p.identifier == pinnedUUID }
        let label = localName ?? p.name ?? ""
        return label.localizedCaseInsensitiveContains("wirelesskeyboard")
    }

    private func locatePeripheral(
        central: CBCentralManager,
        pinnedUUID: UUID?,
        scanSeconds: Double
    ) async throws -> CBPeripheral {
        pinnedTarget = pinnedUUID
        if let pinnedUUID, let known = central.retrievePeripherals(withIdentifiers: [pinnedUUID]).first,
           known.state == .connected {
            return known
        }
        let connected = central.retrieveConnectedPeripherals(
            withServices: [Self.ff00UUID, Self.hidUUID, Self.disUUID, Self.batServiceUUID]
        )
        if let match = connected.first(where: { Self.matchesKeyboard($0, pinnedUUID: pinnedUUID) }) {
            return match
        }
        defer { central.stopScan() }
        return try await scanWaiter.wait(seconds: scanSeconds, timeoutError: .keyboardNotFound) {
            central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        }
    }

    private func connectAndInspect(
        peripheral target: CBPeripheral,
        central: CBCentralManager,
        connectSeconds: Double,
        timeoutError: OtaUpdateError
    ) async throws -> OtaPeripheralSnapshot {
        self.peripheral = target
        self.ff01 = nil
        target.delegate = self

        try await connectWaiter.wait(seconds: connectSeconds, timeoutError: timeoutError) {
            central.connect(target, options: nil)
        }
        try await servicesWaiter.wait(seconds: 6, timeoutError: .linkError("Service discovery timed out")) {
            target.discoverServices([Self.ff00UUID, Self.disUUID, Self.batServiceUUID])
        }

        guard let ff00 = target.services?.first(where: { $0.uuid == Self.ff00UUID }) else {
            throw OtaUpdateError.linkError("Service FF00 missing")
        }
        try await charsWaiter.wait(seconds: 6, timeoutError: .linkError("FF01 discovery timed out")) {
            target.discoverCharacteristics([Self.ff01UUID], for: ff00)
        }
        guard let ff01Char = ff00.characteristics?.first(where: { $0.uuid == Self.ff01UUID }) else {
            throw OtaUpdateError.linkError("Characteristic FF01 missing")
        }

        var model = ""
        var swRev = ""
        if let dis = target.services?.first(where: { $0.uuid == Self.disUUID }) {
            try await charsWaiter.wait(seconds: 6, timeoutError: .linkError("DIS discovery timed out")) {
                target.discoverCharacteristics([Self.modelUUID, Self.swRevUUID], for: dis)
            }
            if let modelChar = dis.characteristics?.first(where: { $0.uuid == Self.modelUUID }),
               let bytes = try? await readWaiter.wait(seconds: 4, timeoutError: .linkError("Model read timeout"), start: { target.readValue(for: modelChar) }) {
                model = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .controlCharacters)
            }
            if let revChar = dis.characteristics?.first(where: { $0.uuid == Self.swRevUUID }) {
                let bytes = try await readWaiter.wait(seconds: 4, timeoutError: .linkError("Software revision read timeout")) {
                    target.readValue(for: revChar)
                }
                swRev = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .controlCharacters)
            }
        }

        var battery: Int?
        if let batSvc = target.services?.first(where: { $0.uuid == Self.batServiceUUID }) {
            try? await charsWaiter.wait(seconds: 4, timeoutError: .linkError("Battery discovery timeout")) {
                target.discoverCharacteristics([Self.batLevelUUID], for: batSvc)
            }
            if let batChar = batSvc.characteristics?.first(where: { $0.uuid == Self.batLevelUUID }),
               let bytes = try? await readWaiter.wait(seconds: 4, timeoutError: .linkError("Battery read timeout"), start: { target.readValue(for: batChar) }),
               let first = bytes.first {
                battery = Int(first)
            }
        }

        self.ff01 = ff01Char
        self.isLinked = true
        return OtaPeripheralSnapshot(
            uuid: target.identifier,
            name: target.name ?? "WirelessKeyboard",
            modelNumber: model,
            softwareRevision: swRev,
            batteryPercent: battery,
            maxWriteWithoutResponseLength: max(20, target.maximumWriteValueLength(for: .withoutResponse))
        )
    }

    private func failAllWaiters(_ err: OtaUpdateError) {
        connectWaiter.finish(.failure(err))
        servicesWaiter.finish(.failure(err))
        charsWaiter.finish(.failure(err))
        notifyStateWaiter.finish(.failure(err))
        writeWaiter.finish(.failure(err))
        readWaiter.finish(.failure(err))
        notifyWaiter.finish(.failure(err))
        wnrWaiter.finish(.failure(err))
    }
}

extension CoreBluetoothOtaSession: @preconcurrency CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn: powerWaiter.finish(.success(()))
        case .poweredOff: powerWaiter.finish(.failure(OtaUpdateError.bluetoothOff))
        case .unauthorized: powerWaiter.finish(.failure(OtaUpdateError.bluetoothDenied))
        case .unsupported: powerWaiter.finish(.failure(OtaUpdateError.bluetoothUnsupported))
        default: break
        }
    }

    func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        let localName = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        guard Self.matchesKeyboard(peripheral, localName: localName, pinnedUUID: pinnedTarget) else { return }
        scanWaiter.finish(.success(peripheral))
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard peripheral === self.peripheral else { return }
        connectWaiter.finish(.success(()))
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: (any Error)?) {
        guard peripheral === self.peripheral else { return }
        connectWaiter.finish(.failure(OtaUpdateError.linkError(error?.localizedDescription ?? "connect failed")))
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: (any Error)?) {
        guard peripheral === self.peripheral else { return }
        isLinked = false
        if expectingResetDisconnect {
            disconnectWaiter.finish(.success(()))
        } else {
            failAllWaiters(.disconnectedDuringTransfer(error?.localizedDescription ?? "unexpected disconnect"))
        }
    }
}

extension CoreBluetoothOtaSession: @preconcurrency CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: (any Error)?) {
        if let error {
            servicesWaiter.finish(.failure(OtaUpdateError.linkError(error.localizedDescription)))
        } else {
            servicesWaiter.finish(.success(()))
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: (any Error)?) {
        if let error {
            charsWaiter.finish(.failure(OtaUpdateError.linkError(error.localizedDescription)))
        } else {
            charsWaiter.finish(.success(()))
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: (any Error)?) {
        guard characteristic.uuid == Self.ff01UUID else { return }
        if let error {
            notifyStateWaiter.finish(.failure(OtaUpdateError.linkError(error.localizedDescription)))
        } else {
            notifyStateWaiter.finish(.success(()))
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: (any Error)?) {
        guard characteristic.uuid == Self.ff01UUID else { return }
        if let error {
            writeWaiter.finish(.failure(OtaUpdateError.linkError(error.localizedDescription)))
        } else {
            writeWaiter.finish(.success(()))
        }
    }

    func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        wnrWaiter.finish(.success(()))
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: (any Error)?) {
        if characteristic.uuid != Self.ff01UUID {
            if let error {
                readWaiter.finish(.failure(OtaUpdateError.linkError(error.localizedDescription)))
            } else {
                readWaiter.finish(.success([UInt8](characteristic.value ?? Data())))
            }
            return
        }

        if let error {
            readWaiter.finish(.failure(OtaUpdateError.linkError(error.localizedDescription)))
            return
        }

        let bytes = [UInt8](characteristic.value ?? Data())
        if let first = bytes.first, Self.notifyOpcodes.contains(first) {
            if notifyWaiter.isWaiting {
                notifyWaiter.finish(.success((bytes, dispatchCounter)))
            } else {
                notifyQueue.append((bytes, dispatchCounter))
            }
        } else {
            readWaiter.finish(.success(bytes))
        }
    }
}

/// Safe Demo / Simulator PixArt Dual-Bank OTA radio so users can run the full Pre-Flight Test and
/// simulated OTA flow in "Try Without a Keyboard" mode without touching Bluetooth.
@MainActor
final class DemoOtaSession: OtaRadioSession {
    private let uuid = UUID(uuidString: "00000031-0000-1000-8000-00805F9B34FB")!
    private var activeBank = 0 // Bank 0 = custom, Bank 1 = Stock K31_DEUK_02
    private var bankRevisions = ["K31_MOD_v8D", KeyboardClient.stockRevision]
    private var bankChecksums: [UInt16] = [0xAC32, KeyboardClient.stockChecksum]
    private var pendingReply: [UInt8] = []
    private var notifications: [([UInt8], Int)] = []
    private var stagedImage: [UInt8] = []
    private var pendingBootBank: Int?
    private var rollbackArmed = false
    private(set) var dispatchCounter = 0

    init(startingInStock: Bool = false) {
        if startingInStock { activeBank = 1 }
    }

    var activeRevision: String { bankRevisions[activeBank] }
    var stockBankIntact: Bool { bankRevisions[1] == KeyboardClient.stockRevision && bankChecksums[1] == KeyboardClient.stockChecksum }

    func openTarget(pinnedUUID: UUID?) async throws -> OtaPeripheralSnapshot {
        try await Task.sleep(for: .milliseconds(60))
        return snapshot()
    }

    func enableNotifications() async throws {}

    func writeControl(_ bytes: [UInt8], timeout: Double) async throws {
        guard let op = bytes.first else { return }
        switch op {
        case 0x10:
            pendingReply = [0x0E, 0x02, 0x10, 0x00]
        case 0x23:
            let sum = bankChecksums[pendingBootBank ?? activeBank]
            pendingReply = [0x0E, 0x09, 0x23, 0x00] + Array("1.0.1".utf8) + [UInt8(sum & 0xFF), UInt8(sum >> 8)]
        case 0x27:
            stagedImage.removeAll()
            pendingReply = [
                0x0E, 0x10, 0x27,
                0x00, 0x01,
                0x00, 0x00,
                0x00, 0x00,
                0x00, 0x10, 0x00, 0x00, // max_obj = 4096
                0xF4, 0x00,             // mtu = 244
                0x10, 0x00,             // prn = 16
                0x01,                   // specResult = 1 (OK)
            ]
        case 0x25:
            notifications.append(([0x25, 0x00], dispatchCounter))
        case 0x18:
            let expectedSize = Int(UInt32(bytes[1]) | (UInt32(bytes[2]) << 8) | (UInt32(bytes[3]) << 16) | (UInt32(bytes[4]) << 24))
            let expectedSum = UInt16(bytes[5]) | (UInt16(bytes[6]) << 8)
            let actualSum = FirmwareImage.computeSum16(stagedImage[...])
            if stagedImage.count == expectedSize && actualSum == expectedSum,
               stagedImage.count >= FirmwareImage.softwareRevisionOffset + FirmwareImage.softwareRevisionLength,
               let rev = String(bytes: stagedImage[FirmwareImage.softwareRevisionOffset..<(FirmwareImage.softwareRevisionOffset + FirmwareImage.softwareRevisionLength)], encoding: .ascii) {
                let targetBank = activeBank ^ 1
                bankRevisions[targetBank] = rev
                bankChecksums[targetBank] = actualSum
                pendingBootBank = targetBank
                notifications.append(([0x18, 0x00, 0x00, 0x00], dispatchCounter))
            } else {
                notifications.append(([0x18, 0xFF, 0x00, 0x00], dispatchCounter))
            }
        case 0x35 where bytes.count >= 3 && bytes[1] == 0xA5 && bytes[2] == 0x5A:
            rollbackArmed = true
            pendingBootBank = activeBank ^ 1
            pendingReply = [0x0E, 0x02, 0x35, 0x00]
        default:
            pendingReply = [0x0E, 0x02, op, 0x00]
        }
    }

    func readControl(timeout: Double) async throws -> [UInt8] { pendingReply }

    func drainNotifications() { notifications.removeAll() }

    func writePayloadFragment(_ bytes: [UInt8]) async throws {
        dispatchCounter += 1
        stagedImage.append(contentsOf: bytes)
        let running = FirmwareImage.computeSum16(stagedImage[...])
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
        try await Task.sleep(for: .milliseconds(80))
        if resetCommand == [0x35, 0x5A, 0xA5] && rollbackArmed, let next = pendingBootBank {
            activeBank = next
            pendingBootBank = nil
            rollbackArmed = false
        } else if resetCommand == [0x22, 0x00], let next = pendingBootBank {
            activeBank = next
            pendingBootBank = nil
        }
        return (snapshot(), true)
    }

    func close() {}

    private func snapshot() -> OtaPeripheralSnapshot {
        OtaPeripheralSnapshot(
            uuid: uuid,
            name: "WirelessKeyboard",
            modelNumber: "PAR2801",
            softwareRevision: bankRevisions[activeBank],
            batteryPercent: 86,
            maxWriteWithoutResponseLength: 180
        )
    }
}

@MainActor
private final class OtaWaiter<Value: Sendable> {
    private var continuation: CheckedContinuation<Value, any Error>?
    private var timerTask: Task<Void, Never>?

    var isWaiting: Bool { continuation != nil }

    func wait(seconds: Double, timeoutError: OtaUpdateError, start: () -> Void) async throws -> Value {
        finish(.failure(CancellationError()))
        return try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            timerTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(seconds))
                if !Task.isCancelled { self?.finish(.failure(timeoutError)) }
            }
            start()
        }
    }

    func finish(_ result: Result<Value, any Error>) {
        guard let continuation else { return }
        self.continuation = nil
        timerTask?.cancel()
        continuation.resume(with: result)
    }
}
