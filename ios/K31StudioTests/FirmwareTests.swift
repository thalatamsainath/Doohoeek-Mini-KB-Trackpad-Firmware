import Foundation
import Testing
@testable import K31Studio

/// Feeds the app's commands to the compiled firmware source (`firmware/src/k31_mod.c`).
@MainActor
private final class FirmwareTransport: KeyboardTransport {
    var onDisconnect: (() -> Void)?
    var commands: [[UInt8]] = []
    /// Simulates a reset command that never takes effect.
    var ignoresRestart = false
    private var bootedStock = false

    init() { k31_harness_reset() }

    private var identity: DeviceIdentity {
        DeviceIdentity(name: "WirelessKeyboard", softwareRevision: bootedStock ? "K31_DEUK_02" : "K31_MOD_v11")
    }

    func connect() async throws -> DeviceIdentity { identity }
    func disconnect() {}

    func exchange(_ command: [UInt8]) async throws -> [UInt8] {
        commands.append(command)
        await Task.yield()
        switch command[0] {
        case 0x10: return [0x0E, 0x02, 0x10, 0x00]
        case 0x23: return [0x0E, 0x09, 0x23, 0x00] + Array("1.0.1".utf8) + [0xF3, 0xD0]
        default:
            var reply = [UInt8](repeating: 0, count: 32)
            let length = k31_harness_command(command, UInt32(command.count), &reply)
            guard length > 0 else { throw KeyboardError.timedOut }
            return Array(reply[..<Int(length)])
        }
    }

    func restart(with command: [UInt8]) async throws -> DeviceIdentity {
        if !ignoresRestart {
            var reply = [UInt8](repeating: 0, count: 32)
            _ = k31_harness_command(command, UInt32(command.count), &reply)
            bootedStock = k31_harness_reset_count() == 1
        }
        return identity
    }
}

@MainActor
@Suite(.serialized)
struct FirmwareTests {
    private let transport = FirmwareTransport()
    private var client: KeyboardClient { KeyboardClient(transport: transport) }

    private var editedConfig: KeyboardConfig {
        var config = KeyboardConfig()
        config.flags = [.iPhoneGestures, .iPhoneTouchBar]
        config.slaveLatency = 9
        config.pointerGain = 13
        config[scroll: .iPhoneSideways] = .four
        config[.iPhone, .swipeLeft] = GestureAction(0xFE, 0x08)
        config[.mac, .altSwipeDown] = GestureAction(0x0C, 0x14)
        config[.iPhone, .pinchOut] = GestureAction(0x0C, 0x2E) // iOS Screen Zoom In (⌥⌘=)
        config[.iPhone, .pinchIn] = GestureAction(0x0C, 0x2D)  // iOS Screen Zoom Out (⌥⌘-)
        config[.f2] = GestureAction(0xFF, 0x0D)                // F2 -> Globe Key
        config[.f12] = GestureAction(0x0A, 0x20)               // F12 -> Screenshot
        return config
    }

    @Test func appDefaultsMatchFirmwareDefaults() async throws {
        let config = try await client.readConfig()
        #expect(config == KeyboardConfig())
    }

    /// Fails when the firmware adds or retires a flag the app doesn't know about.
    @Test func appKnowsEveryFlagTheFirmwareAccepts() async throws {
        var config = KeyboardConfig()
        config.flags = FeatureFlags(rawValue: 0xFF)
        #expect(try await client.apply(config).flags == .defaults)
    }

    @Test func applyChangesRAMOnly() async throws {
        let result = try await client.apply(editedConfig)
        #expect(result == editedConfig)
        #expect(k31_harness_save_count() == 0)
    }

    @Test func saveWritesTheSameBytesToFlash() async throws {
        let client = client
        _ = try await client.apply(editedConfig)
        try await client.save()
        var stored = [UInt8](repeating: 0, count: KeyboardConfig.byteCount)
        k31_harness_stored_config(&stored)
        #expect(stored == editedConfig.bytes)
    }

    @Test(arguments: [(ScrollStep.one, Int8(1)), (.two, 2), (.three, 3), (.four, 4)])
    func scrollSendsEvenSteps(step: ScrollStep, units: Int8) async throws {
        var config = KeyboardConfig()
        for setting in KeyboardConfig.ScrollSetting.allCases { config[scroll: setting] = step }
        #expect(try await client.apply(config) == config)
        for raw: Int8 in [5, 6, 7, 8] {
            #expect(k31_harness_simulate_pan(raw) == units && k31_harness_simulate_pan(-raw) == -units)
            #expect(k31_harness_simulate_wheel(3, raw) == units && k31_harness_simulate_wheel(4, -raw) == -units)
        }
    }

    @Test func eachScrollSettingIsSeparate() async throws {
        var config = KeyboardConfig()
        config[scroll: .iPhoneSideways] = .original
        config[scroll: .mac] = .three
        config[scroll: .iPhoneVertical] = .four
        _ = try await client.apply(config)
        #expect(k31_harness_simulate_pan(7) == 7 && k31_harness_simulate_pan(-93) == -93)
        #expect(k31_harness_simulate_wheel(3, 2) == 3 && k31_harness_simulate_wheel(4, 2) == 4)
    }

    @Test func scrollDefaultsMatchTheFirmware() async throws {
        let config = try await client.apply(KeyboardConfig())
        #expect(config[scroll: .mac] == .one && k31_harness_simulate_wheel(3, 4) == 1)
        #expect(config[scroll: .iPhoneVertical] == .original && k31_harness_simulate_wheel(4, 4) == 4)
        #expect(config[scroll: .iPhoneSideways] == .two && k31_harness_simulate_pan(7) == 2)
    }

    @Test func statusReportsTheBluetoothIntervalAndReportCount() async throws {
        let before = try await client.readStatus()
        #expect(before.bluetoothInterval == .milliseconds(15))
        for _ in 0..<5 { _ = k31_harness_simulate_wheel(3, 1) }
        #expect(try await client.readStatus().reportCount == before.reportCount &+ 5)
    }

    @Test func resetRestoresDefaults() async throws {
        let client = client
        _ = try await client.apply(editedConfig)
        #expect(try await client.resetToDefaults() == KeyboardConfig())
    }

    @Test func statusAndLiveGestureDetectorDecodePinchAndTouchBar() async throws {
        let client = client
        let initial = try await client.readStatus()
        #expect(initial.host == .iPhone)
        #expect(initial.battery == 88)
        #expect(initial.channel == 0)

        // Pinch Out (+2) -> reports slot 0x10 -> decodes to .pinch(.pinchOut)
        k31_harness_simulate_pinch(2)
        let afterPinchOut = try await client.readStatus()
        #expect(ConfigurableInput.decode(
            statusSlot: afterPinchOut.lastSlot,
            gestureID: afterPinchOut.lastGestureID,
            sub: afterPinchOut.lastGestureSub
        ) == .pinch(.pinchOut))

        // Pinch In (-2) -> reports slot 0x11 -> decodes to .pinch(.pinchIn)
        k31_harness_simulate_pinch(-2)
        let afterPinchIn = try await client.readStatus()
        #expect(ConfigurableInput.decode(
            statusSlot: afterPinchIn.lastSlot,
            gestureID: afterPinchIn.lastGestureID,
            sub: afterPinchIn.lastGestureSub
        ) == .pinch(.pinchIn))

        // Capacitive Touch Bar F6 (0x3F) -> zone 6 -> decodes to .touchBar(.f6)
        k31_harness_simulate_touchbar(0x3F)
        let afterTouchBar = try await client.readStatus()
        #expect(ConfigurableInput.decode(
            statusSlot: afterTouchBar.lastSlot,
            gestureID: afterTouchBar.lastGestureID,
            sub: afterTouchBar.lastGestureSub
        ) == .touchBar(.f6))
    }

    @Test func channel3IsRefusedWhenTurnedOff() async throws {
        let client = client
        try await client.switchChannel(to: 2)
        #expect(k31_harness_selected_channel() == 2)
        var config = KeyboardConfig()
        config.flags.remove(.channel3)
        _ = try await client.apply(config)
        await #expect(throws: KeyboardError.rejected(opcode: 0x34)) { try await client.switchChannel(to: 2) }
    }

    @Test func pollingNeverSplitsAWrite() async throws {
        let client = client
        async let write = client.apply(editedConfig)
        async let status = client.readStatus()
        _ = try await (write, status)
        let opcodes = transport.commands.map { $0[0] }
        let first = try #require(opcodes.firstIndex(of: 0x31))
        let chunkCount = (KeyboardConfig.bodyCount + KeyboardClient.writeChunk - 1) / KeyboardClient.writeChunk
        #expect(opcodes[first..<first + chunkCount].allSatisfy { $0 == 0x31 })
    }

    @Test func preflightKeepsTheUnsavedReminder() async throws {
        let access = KeyboardAccess()
        let transport = transport
        let model = KeyboardModel(
            access: access,
            makeTransport: { transport },
            makeOtaSession: { DemoOtaSession() }
        )
        await model.connect()
        model.draft.pointerGain = 9
        await model.apply()
        #expect(model.needsSave && access.hasUnsavedChanges)

        await model.runOtaPreflight(image: try FirmwareImage.loadBundled())
        #expect(model.preflightReport != nil && model.phase == .connected)
        #expect(model.needsSave && access.hasUnsavedChanges)

        await model.save()
        #expect(!model.needsSave && !access.hasUnsavedChanges)
    }

    @Test func rollbackVerifiesStockAfterRestart() async throws {
        let identity = try await client.rollBackToStock()
        #expect(identity.softwareRevision == "K31_DEUK_02")
        #expect(k31_harness_reset_count() == 1)
    }

    @Test func rollbackFailsWhenTheKeyboardDoesNotRestart() async throws {
        transport.ignoresRestart = true
        await #expect(throws: KeyboardError.rollbackUnverified(running: "K31_MOD_v11")) {
            try await client.rollBackToStock()
        }
    }

    @Test func rollbackStopsWhenTheOtherBankIsBad() async throws {
        k31_harness_fail_bank_verification()
        await #expect(throws: KeyboardError.noStockFirmware) { try await client.rollBackToStock() }
        #expect(k31_harness_reset_count() == 0)
    }
}

struct ConfigTests {
    @Test func rejectsCorruptAndOldConfigs() {
        var corrupt = KeyboardConfig().bytes
        corrupt[7] ^= 1
        #expect(throws: ConfigError.badChecksum) { try KeyboardConfig(bytes: corrupt) }
        var old = KeyboardConfig().bytes
        old[4] = 6
        #expect(throws: ConfigError.unsupportedVersion(6)) { try KeyboardConfig(bytes: old) }
    }

    @Test func shortcutAndZoomPresets() {
        #expect(HIDKey.shortcutText(for: GestureAction(0x0A, 0x20)) == "⇧⌘3")
        #expect(HIDKey.shortcutText(for: GestureAction(0x08, 0x2E)) == "⌘=")
        #expect(HIDKey.shortcutText(for: GestureAction(0x0C, 0x2D)) == "⌥⌘-")
        #expect(ActionCatalog.preset(for: GestureAction(0xFF, 0x02))?.symbol == "house")
        #expect(TouchBarZone.esc.keyLabel == "Esc")
        #expect(TouchBarZone.f12.keyLabel == "F12")
    }
}

@MainActor
struct ModelTests {
    @Test func editTrySaveAndLiveDetector() async {
        let model = KeyboardModel()
        await model.connect(demo: true)
        #expect(model.phase == .connected)
        model.draft.pointerGain = 9
        model.draft[.f1] = GestureAction(0xFF, 0x0D)
        model.draft[.iPhone, .pinchOut] = GestureAction(0x0C, 0x2E)
        #expect(model.hasEdits && !model.needsSave)
        await model.apply()
        #expect(!model.hasEdits && model.needsSave)
        await model.save()
        #expect(!model.needsSave && model.live.pointerGain == 9 && model.live[.f1] == GestureAction(0xFF, 0x0D))

        model.isDetectingGesture = true
        model.simulateDetectedInput(.touchBar(.f8))
        #expect(model.detectedInput == .touchBar(.f8))
        #expect(model.detectedEventCount == 1)
        #expect(model.errorMessage == nil)
    }

    @Test func rollbackLeavesTheUnsupportedScreen() async {
        let model = KeyboardModel()
        await model.connect(demo: true)
        await model.rollBackToStock()
        #expect(model.phase == .unsupported(revision: "K31_DEUK_02"))
        #expect(model.isDemo)
        #expect(model.errorMessage == nil)
    }

    @Test func endingTheDemoEndsSimulatedInstalls() async throws {
        var realSessions = 0
        let model = KeyboardModel(access: KeyboardAccess(), makeOtaSession: {
            realSessions += 1
            return DemoOtaSession()
        })
        await model.connect(demo: true)
        await model.runOtaPreflight(image: try FirmwareImage.loadBundled())
        #expect(realSessions == 0)
        model.disconnect()
        #expect(!model.isDemo)
        await model.runOtaPreflight(image: try FirmwareImage.loadBundled())
        #expect(realSessions == 1)
    }

    @Test func shortcutsAndFirmwareWorkExcludeEachOther() async throws {
        let access = KeyboardAccess()
        try access.beginFirmwareWork()
        #expect(throws: KeyboardAccess.AccessError.updatingFirmware) { try access.beginShortcut() }
        access.endFirmwareWork()

        try access.beginShortcut()
        let model = KeyboardModel(access: access, makeOtaSession: { DemoOtaSession() })
        await model.performOtaFlash(image: try FirmwareImage.loadBundled())
        #expect(model.errorMessage != nil && model.activity == nil && model.otaStep == .idle)
        access.endShortcut()

        access.hasUnsavedChanges = true
        #expect(throws: KeyboardAccess.AccessError.unsavedChanges) { try access.beginShortcut(savesSettings: true) }
        try access.beginShortcut()
    }

    @Test func touchBarShortcutToggles() {
        #expect(SetTouchBarModeIntent().mode == .toggle)
        #expect(!TouchBarModeOption.toggle.isEnabled(currently: true))
        #expect(TouchBarModeOption.toggle.isEnabled(currently: false))
        #expect(TouchBarModeOption.on.isEnabled(currently: true) && !TouchBarModeOption.off.isEnabled(currently: true))
    }
}

extension FirmwareTests {
    /// Runs whole updates against the compiled firmware source, which starts each connection with
    /// whatever settings the test left on it. Nested so it never overlaps the tests above: they share
    /// the firmware's global state.
    @MainActor
    @Suite(.serialized)
    final class SettingsBackupTests {
        private let suiteName = "SettingsBackupTests-\(UUID().uuidString)"
        private let defaults: UserDefaults
        private let store: SettingsBackupStore
        private let transport = FirmwareTransport()

        init() throws {
            defaults = try #require(UserDefaults(suiteName: suiteName))
            store = SettingsBackupStore(defaults: defaults)
        }

        deinit { UserDefaults.standard.removePersistentDomain(forName: suiteName) }

        private var custom: KeyboardConfig {
            var config = KeyboardConfig()
            config.slaveLatency = 11
            config[scroll: .mac] = .three
            config[.f3] = GestureAction(0x08, 0x10)
            return config
        }

        /// A model whose firmware install resets the keyboard's settings when `losesSettings` is on.
        private func makeModel(losesSettings: Bool = true) -> KeyboardModel {
            KeyboardModel(
                access: KeyboardAccess(saveDuration: .zero),
                backupStore: store,
                makeTransport: { [transport] in transport },
                makeOtaSession: {
                    if losesSettings { k31_harness_reset() }
                    return DemoOtaSession()
                }
            )
        }

        private func storedOnKeyboard() -> [UInt8] {
            var stored = [UInt8](repeating: 0, count: KeyboardConfig.byteCount)
            k31_harness_stored_config(&stored)
            return stored
        }

        @Test func updateRestoresAndSavesLostSettings() async throws {
            let model = makeModel()
            await model.connect()
            model.draft = custom
            await model.apply() // Tried, but never saved: only the backup can bring these back.
            await model.performOtaFlash(image: try FirmwareImage.loadBundled())
            #expect(model.errorMessage == nil)
            #expect(model.phase == .connected && model.live == custom && model.draft == custom)
            #expect(model.settingsOutcome == .restored && !model.needsSave)
            #expect(storedOnKeyboard() == custom.bytes)
            #expect(store.pendingRestore == nil)
        }

        @Test func updateLeavesSurvivingSettingsAlone() async throws {
            let model = makeModel(losesSettings: false)
            await model.connect()
            model.draft = custom
            await model.save()
            let saves = k31_harness_save_count()
            await model.performOtaFlash(image: try FirmwareImage.loadBundled())
            #expect(model.settingsOutcome == .unchanged && model.live == custom)
            #expect(k31_harness_save_count() == saves)
        }

        @Test func settingsAreReadFirstWhenNotConnected() async throws {
            _ = try await KeyboardClient(transport: transport).apply(custom)
            let model = makeModel()
            await model.performOtaFlash(image: try FirmwareImage.loadBundled())
            #expect(model.settingsOutcome == .restored && model.live == custom)
        }

        @Test func turningItOffLeavesTheKeyboardAlone() async throws {
            let model = makeModel()
            await model.connect()
            model.draft = custom
            await model.save()
            model.keepsSettingsOnUpdate = false
            await model.performOtaFlash(image: try FirmwareImage.loadBundled())
            #expect(model.live == KeyboardConfig() && model.settingsOutcome == nil && store.backups.isEmpty)
        }

        /// The app may be closed between losing the settings and reconnecting.
        @Test func anInterruptedRestoreFinishesOnTheNextConnection() async throws {
            try store.store(SettingsBackup(kind: .beforeUpdate, config: custom))
            store.pendingRestore = .beforeUpdate
            let model = makeModel()
            await model.connect()
            #expect(model.live == custom && storedOnKeyboard() == custom.bytes)
            #expect(store.pendingRestore == nil)
        }

        @Test func anOldBackupOnlyReplacesDefaultSettings() throws {
            try store.store(SettingsBackup(kind: .manual, config: custom))
            store.pendingRestore = .ifReset
            #expect(store.settingsOwed(to: KeyboardConfig()) == custom)
            var other = KeyboardConfig()
            other.pointerGain = 8
            #expect(store.settingsOwed(to: other) == nil)
            store.pendingRestore = nil
            #expect(store.settingsOwed(to: KeyboardConfig()) == nil)
        }

        @Test func backUpAndRestoreByHand() async throws {
            let model = makeModel()
            await model.connect()
            model.draft = custom
            await model.save()
            model.backUpSettings()
            await model.resetToDefaults()
            #expect(model.live == KeyboardConfig())
            let backup = try #require(model.backups.first)
            await model.restore(backup)
            #expect(model.live == custom && !model.hasEdits && !model.needsSave)
            #expect(storedOnKeyboard() == custom.bytes)
            // A new launch still has it.
            #expect(SettingsBackupStore(defaults: defaults).backups == [backup])
        }

        @Test func theDemoNeverTouchesBackups() async throws {
            let model = makeModel()
            await model.connect(demo: true)
            model.backUpSettings()
            await model.performOtaFlash(image: try FirmwareImage.loadBundled())
            #expect(store.backups.isEmpty && store.pendingRestore == nil)
        }

        @Test func restartsWaitForARecentSave() async {
            let access = KeyboardAccess(saveDuration: .milliseconds(80))
            let clock = ContinuousClock()
            #expect(await clock.measure { await access.waitForSaveToFinish() } < .milliseconds(40))
            access.settingsWereSaved()
            #expect(await clock.measure { await access.waitForSaveToFinish() } >= .milliseconds(70))
        }
    }
}
