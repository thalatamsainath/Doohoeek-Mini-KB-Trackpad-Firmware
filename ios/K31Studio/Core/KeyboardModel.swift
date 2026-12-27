import Observation
import SwiftUI

@MainActor
@Observable
final class KeyboardModel {
    enum Phase: Equatable {
        case disconnected
        case connecting
        case connected
        /// Reachable, but running stock or older custom firmware that needs K31_MOD_11.
        case unsupported(revision: String)
    }

    enum Activity: Equatable {
        case applying, saving, resetting, switchingChannel, rollingBack, updatingFirmware, restoring
    }

    /// What happened to the person's settings in the last firmware install.
    enum SettingsOutcome: Equatable {
        case unchanged, restored
    }

    private(set) var phase = Phase.disconnected
    private(set) var activity: Activity?
    private(set) var isDemo = false {
        didSet { publishUnsavedChanges() }
    }
    private(set) var deviceName = ""
    private(set) var firmwareRevision = ""
    private(set) var status: LiveStatus?
    /// Trackpad reports per second since the last status check. `nil` while the trackpad is idle.
    private(set) var trackpadRate: Double?

    /// What the person is editing.
    var draft = KeyboardConfig()
    /// What the keyboard is using right now.
    private(set) var live = KeyboardConfig()
    /// The live config was changed but not written to flash.
    private(set) var needsSave = false {
        didSet { publishUnsavedChanges() }
    }

    /// Live Gesture & Touch Bar Detector state.
    var isDetectingGesture = false
    private(set) var detectedInput: ConfigurableInput?
    private(set) var detectedEventCount = 0

    /// BLE OTA Firmware Updater state.
    var showsFirmwareSheet = false
    private(set) var otaStep: FirmwareUpdater.Step = .idle
    private(set) var preflightReport: OtaPreflightReport?

    /// Settings backups on this device, newest first.
    private(set) var backups: [SettingsBackup] = []
    /// Back up before an install, then put the settings back if they didn't survive it.
    var keepsSettingsOnUpdate = true
    private(set) var settingsOutcome: SettingsOutcome?

    var errorMessage: String?
    var profile = GestureProfile.iPhone

    @ObservationIgnored private var client: KeyboardClient?
    @ObservationIgnored private var demoTransport: DemoTransport?
    @ObservationIgnored private var hasLoadedConfig = false
    @ObservationIgnored private var lastObservedGestureCount: Int?
    @ObservationIgnored private var lastStatusTime: ContinuousClock.Instant?
    @ObservationIgnored private let access: KeyboardAccess
    @ObservationIgnored private let backupStore: SettingsBackupStore
    @ObservationIgnored private let makeTransport: @MainActor () -> any KeyboardTransport
    @ObservationIgnored private let makeOtaSession: @MainActor () -> any OtaRadioSession

    init(
        access: KeyboardAccess = .shared,
        backupStore: SettingsBackupStore = SettingsBackupStore(),
        makeTransport: @escaping @MainActor () -> any KeyboardTransport = { BluetoothTransport() },
        makeOtaSession: @escaping @MainActor () -> any OtaRadioSession = { CoreBluetoothOtaSession() }
    ) {
        self.access = access
        self.backupStore = backupStore
        self.makeTransport = makeTransport
        self.makeOtaSession = makeOtaSession
        backups = backupStore.backups
    }

    var hasEdits: Bool { draft != live }
    /// Older firmware shares this config layout but ignores the settings added after it.
    func supports(_ setting: KeyboardConfig.ScrollSetting) -> Bool {
        let version = Int(firmwareRevision.replacing("K31_MOD_v", with: "")) ?? 0
        return version >= (setting == .iPhoneSideways ? 10 : 11)
    }

    private func publishUnsavedChanges() {
        access.hasUnsavedChanges = needsSave && !isDemo
    }

    // MARK: - Connection

    func connect(demo: Bool = false) async {
        guard phase != .connecting else { return }
        // Settings that were tried but not saved survive a reconnect, as long as the keyboard still has them.
        let unsaved = needsSave && !demo && !isDemo ? live : nil
        let keepsEdits = hasLoadedConfig && hasEdits && demo == isDemo
        let demoImpl = demo ? DemoTransport() : nil
        let transport: any KeyboardTransport = demoImpl ?? makeTransport()
        let client = KeyboardClient(transport: transport)
        self.client?.disconnect()
        self.client = client
        self.demoTransport = demoImpl
        isDemo = demo
        phase = .connecting
        transport.onDisconnect = { [weak self, weak client] in
            guard let self, let client, self.client === client else { return }
            connectionLost()
        }
        do {
            let identity = try await client.connect()
            deviceName = identity.name
            firmwareRevision = identity.softwareRevision
            guard identity.runsConfigurableFirmware else {
                client.disconnect()
                phase = .unsupported(revision: identity.softwareRevision)
                return
            }
            var config = try await client.readConfig()
            var restored = false
            if !demo, let settings = try await finishPendingRestore(on: client, holding: config) {
                config = settings
                restored = true
            }
            let status = try await client.readStatus()
            live = config
            if !keepsEdits { draft = config }
            hasLoadedConfig = true
            needsSave = unsaved == config && !restored
            self.status = status
            lastObservedGestureCount = status.gestureCount
            profile = status.host == .mac ? .mac : .iPhone
            phase = .connected
        } catch KeyboardError.unsupportedConfig(let version) where version < KeyboardConfig.schemaVersion {
            // Connected to an older K31_MOD_v* (e.g. v6 K31_MOD_08D): guide straight to built-in OTA updater!
            client.disconnect()
            phase = .unsupported(revision: firmwareRevision.isEmpty ? "K31_MOD_v\(version)" : firmwareRevision)
        } catch {
            client.disconnect()
            phase = .disconnected
            report(error)
        }
    }

    func disconnect() {
        isDetectingGesture = false
        detectedInput = nil
        lastObservedGestureCount = nil
        client?.disconnect()
        client = nil
        demoTransport = nil
        status = nil
        hasLoadedConfig = false
        needsSave = false
        draft = live
        isDemo = false
        phase = .disconnected
    }

    private func connectionLost() {
        guard phase == .connected else { return }
        isDetectingGesture = false
        phase = .disconnected
        status = nil
        if activity == nil { report(KeyboardError.disconnected) }
    }

    /// Refreshes battery, channel, host, and (at 250 ms when Live Detector is active) incoming gestures.
    func pollStatus() async {
        while !Task.isCancelled, phase == .connected {
            let interval: Duration = isDetectingGesture ? .milliseconds(250) : .seconds(2)
            try? await Task.sleep(for: interval)
            guard !Task.isCancelled, phase == .connected, activity == nil, let client else { continue }
            do {
                let latest = try await client.readStatus()
                guard phase == .connected else { continue }
                let previousCount = lastObservedGestureCount
                lastObservedGestureCount = latest.gestureCount
                updateTrackpadRate(from: status, to: latest)
                status = latest
                if isDetectingGesture, let previousCount, latest.gestureCount != previousCount,
                   let decoded = ConfigurableInput.decode(
                       statusSlot: latest.lastSlot,
                       gestureID: latest.lastGestureID,
                       sub: latest.lastGestureSub
                   ) {
                    detectedInput = decoded
                    detectedEventCount += 1
                }
            } catch {
                guard phase == .connected, activity == nil else { continue }
                client.disconnect()
                phase = .disconnected
                report(error)
            }
        }
    }

    private func updateTrackpadRate(from previous: LiveStatus?, to latest: LiveStatus) {
        let now = ContinuousClock.now
        defer { lastStatusTime = now }
        trackpadRate = nil
        // The counter is one byte, so after a longer gap it may have wrapped more than once.
        guard let previous, let lastStatusTime, now - lastStatusTime < .seconds(2.5) else { return }
        let reports = latest.reportCount &- previous.reportCount
        if reports > 0 { trackpadRate = Double(reports) / ((now - lastStatusTime) / .seconds(1)) }
    }

    /// Fires a simulated hardware gesture or Touch Bar tap in Demo Mode.
    func simulateDetectedInput(_ input: ConfigurableInput) {
        guard isDemo, let demoTransport else { return }
        demoTransport.simulateInput(input)
        if isDetectingGesture {
            detectedInput = input
            detectedEventCount += 1
        }
    }

    func clearDetectedInput() {
        detectedInput = nil
    }

    // MARK: - Changes

    func apply() async {
        await run(.applying) { client in try await self.sendDraft(client) }
    }

    func save() async {
        await run(.saving) { client in
            if self.hasEdits { try await self.sendDraft(client) }
            try await client.save()
            self.access.settingsWereSaved()
            self.needsSave = false
        }
    }

    func discardEdits() { draft = live }

    func resetToDefaults() async {
        await run(.resetting) { client in
            let config = try await client.resetToDefaults()
            self.access.settingsWereSaved()
            self.live = config
            self.draft = config
            self.needsSave = false
        }
    }

    func switchChannel(to channel: Int) async {
        await run(.switchingChannel) { client in
            try await client.switchChannel(to: channel)
            if self.isDemo {
                self.status?.channel = channel
            } else {
                self.disconnect()
            }
        }
    }

    func rollBackToStock() async {
        await run(.rollingBack) { client in
            if !self.isDemo { await self.access.waitForSaveToFinish() }
            let identity = try await client.rollBackToStock()
            self.firmwareRevision = identity.softwareRevision
            let wasDemo = self.isDemo
            self.disconnect()
            // A demo keyboard on stock firmware is still a demo: reinstalling must stay simulated.
            self.isDemo = wasDemo
            self.phase = .unsupported(revision: identity.softwareRevision)
        }
    }

    // MARK: - Settings Backup

    /// Copies the settings the keyboard is using now.
    func backUpSettings() {
        guard phase == .connected, !isDemo else { return }
        do {
            try backupStore.store(SettingsBackup(kind: .manual, config: live))
            backups = backupStore.backups
        } catch { report(error) }
    }

    func restore(_ backup: SettingsBackup) async {
        guard !isDemo, let config = backup.config else { return }
        await run(.restoring) { client in
            self.draft = config
            try await self.sendDraft(client)
            try await client.save()
            self.access.settingsWereSaved()
            self.needsSave = false
        }
    }

    private func prepareSettingsForUpdate() async throws {
        guard keepsSettingsOnUpdate else {
            backupStore.pendingRestore = nil
            return
        }
        if let current = await readSettingsBeforeUpdate() {
            try backupStore.store(SettingsBackup(kind: .beforeUpdate, config: current))
            backups = backupStore.backups
            backupStore.pendingRestore = .beforeUpdate
        } else if backupStore.pendingRestore == nil {
            // Stock and older firmware can't share their settings. An earlier, interrupted
            // update may already have saved a copy, so leave that restore in place.
            backupStore.pendingRestore = .ifReset
        }
    }

    private func readSettingsBeforeUpdate() async -> KeyboardConfig? {
        if phase == .connected { return live }
        guard phase == .disconnected else { return nil }
        let client = KeyboardClient(transport: makeTransport())
        defer { client.disconnect() }
        guard let identity = try? await client.connect(), identity.runsConfigurableFirmware else { return nil }
        return try? await client.readConfig()
    }

    /// Puts back settings that an update lost and returns them, or `nil` if nothing was written.
    /// If the connection drops, the restore stays pending for the next one.
    private func finishPendingRestore(on client: KeyboardClient, holding config: KeyboardConfig) async throws -> KeyboardConfig? {
        guard let pending = backupStore.pendingRestore else { return nil }
        guard let owed = backupStore.settingsOwed(to: config) else {
            backupStore.pendingRestore = nil
            // Defaults with no backup to compare could mean the settings were lost: claim nothing.
            settingsOutcome = pending == .ifReset && config == KeyboardConfig() ? nil : .unchanged
            return nil
        }
        guard try await client.apply(owed) == owed else {
            // Retrying would fail the same way on every connection. The backup is still there to restore by hand.
            backupStore.pendingRestore = nil
            throw KeyboardError.notApplied
        }
        try await client.save()
        access.settingsWereSaved()
        backupStore.pendingRestore = nil
        settingsOutcome = .restored
        return owed
    }

    // MARK: - Hardened BLE OTA Pre-Flight & Flashing

    func prepareFirmwareSheet() {
        otaStep = .idle
        preflightReport = nil
        settingsOutcome = nil
        showsFirmwareSheet = true
    }

    func runOtaPreflight(image: FirmwareImage) async {
        guard activity == nil else { return }
        activity = .updatingFirmware
        defer { activity = nil }
        preflightReport = nil
        let useDemo = isDemo
        let startsInStock = firmwareRevision == KeyboardClient.stockRevision
        // Pause the live FF01 config session while the dedicated OTA session inspects 0x10/0x23/0x27.
        // The demo keyboard has no link to share, and reconnecting would reset it.
        let wasConnected = phase == .connected && !useDemo
        if !useDemo {
            do { try access.beginFirmwareWork() } catch { return report(error) }
        }
        defer { if !useDemo { access.endFirmwareWork() } }
        if wasConnected { client?.disconnect() }

        let updater = FirmwareUpdater(pacingMilliseconds: useDemo ? 1 : 10) { [makeOtaSession] in
            if useDemo {
                return DemoOtaSession(startingInStock: startsInStock)
            }
            return makeOtaSession()
        }
        do {
            let report = try await updater.runPreflightTest(image: image) { [weak self] step in
                self?.otaStep = step
            }
            preflightReport = report
            if wasConnected { await connect(demo: useDemo) }
        } catch {
            otaStep = .idle
            if wasConnected { await connect(demo: useDemo) }
            self.report(error)
        }
    }

    func performOtaFlash(image: FirmwareImage) async {
        guard activity == nil else { return }
        activity = .updatingFirmware
        isDetectingGesture = false
        let useDemo = isDemo
        let startsInStock = firmwareRevision == KeyboardClient.stockRevision
        let savedDraft = hasLoadedConfig ? draft : nil
        if !useDemo {
            do { try access.beginFirmwareWork() } catch {
                activity = nil
                return report(error)
            }
        }
        defer { if !useDemo { access.endFirmwareWork() } }
        otaStep = .connecting
        settingsOutcome = nil
        if !useDemo {
            do { try await prepareSettingsForUpdate() } catch {
                activity = nil
                otaStep = .idle
                return report(error)
            }
            await access.waitForSaveToFinish()
        }

        client?.disconnect()
        client = nil
        status = nil

        let updater = FirmwareUpdater(pacingMilliseconds: useDemo ? 1 : 10) { [makeOtaSession] in
            if useDemo {
                return DemoOtaSession(startingInStock: startsInStock)
            }
            return makeOtaSession()
        }
        do {
            let rebooted = try await updater.flashFirmware(image: image) { [weak self] step in
                self?.otaStep = step
            }
            firmwareRevision = rebooted.softwareRevision
            activity = nil
            await connect(demo: useDemo)
            if phase == .connected, let savedDraft, savedDraft != live {
                draft = savedDraft
            }
        } catch {
            activity = nil
            otaStep = .idle
            phase = .disconnected
            self.report(error)
        }
    }

    private func sendDraft(_ client: KeyboardClient) async throws {
        let sent = draft
        let result = try await client.apply(sent)
        live = result
        needsSave = true
        guard result == sent else {
            draft = result
            throw KeyboardError.notApplied
        }
    }

    private func run(_ activity: Activity, _ operation: (KeyboardClient) async throws -> Void) async {
        guard self.activity == nil, phase == .connected, let client else { return }
        self.activity = activity
        defer { self.activity = nil }
        do {
            try await operation(client)
        } catch {
            if Self.endsConnection(error) {
                client.disconnect()
                phase = .disconnected
                status = nil
            }
            report(error)
        }
    }

    private static func endsConnection(_ error: any Error) -> Bool {
        switch error as? KeyboardError {
        case .rejected, .notApplied, .noStockFirmware: false
        default: true
        }
    }

    private func report(_ error: any Error) {
        errorMessage = error.localizedDescription
    }
}
