import AppIntents
import Foundation

enum KeyboardChannelOption: Int, AppEnum {
    case channel1 = 0
    case channel2 = 1
    case channel3 = 2

    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Keyboard Channel")

    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .channel1: DisplayRepresentation(title: "Channel 1", subtitle: "Fn + 1"),
        .channel2: DisplayRepresentation(title: "Channel 2", subtitle: "Fn + 2"),
        .channel3: DisplayRepresentation(title: "Channel 3", subtitle: "Fn + Q"),
    ]
}

enum TouchBarModeOption: String, AppEnum {
    case on, off, toggle

    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Touch Bar Mode")

    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .on: "On",
        .off: "Off",
        .toggle: "Toggle",
    ]

    func isEnabled(currently: Bool) -> Bool {
        switch self {
        case .on: true
        case .off: false
        case .toggle: !currently
        }
    }
}

struct SwitchKeyboardChannelIntent: AppIntent {
    static let title: LocalizedStringResource = "Switch Keyboard Channel"
    static let description = IntentDescription("Switches your K31 folding keyboard to Channel 1, 2, or 3 over Bluetooth.")
    static let openAppWhenRun = false

    // No default, so Siri and Shortcuts ask instead of silently picking channel 1.
    @Parameter(title: "Channel", requestValueDialog: "Which channel?")
    var channel: KeyboardChannelOption

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        try KeyboardAccess.shared.beginShortcut()
        defer { KeyboardAccess.shared.endShortcut() }
        let client = KeyboardClient(transport: BluetoothTransport())
        defer { client.disconnect() }
        let identity = try await client.connect()
        guard identity.runsConfigurableFirmware else {
            return .result(dialog: "Your K31 is running stock firmware (\(identity.softwareRevision)). Install K31_MOD_11 in K31 Studio first.")
        }
        try await client.switchChannel(to: channel.rawValue)
        let number = channel.rawValue + 1
        return .result(dialog: "Switched \(identity.name) to Channel \(number).")
    }
}

struct GetKeyboardStatusIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Keyboard Battery and Status"
    static let description = IntentDescription("Reads your K31 keyboard’s battery percentage, active channel, and firmware version.")
    static let openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<Int> & ProvidesDialog {
        try KeyboardAccess.shared.beginShortcut()
        defer { KeyboardAccess.shared.endShortcut() }
        let client = KeyboardClient(transport: BluetoothTransport())
        defer { client.disconnect() }
        let identity = try await client.connect()
        guard identity.runsConfigurableFirmware else {
            return .result(
                value: 0,
                dialog: "\(identity.name) is connected and running stock firmware (\(identity.softwareRevision))."
            )
        }
        let status = try await client.readStatus()
        let hostLabel: String = switch status.host {
        case .iPhone: "iPhone"
        case .iPad: "iPad"
        case .mac: "Mac"
        case .windows: "Windows"
        case .android: "Android"
        case .chromeOS: "ChromeOS"
        case nil: "this device"
        }
        return .result(
            value: status.battery,
            dialog: "\(identity.name) is at \(status.battery)% battery on Channel \(status.channel + 1), connected as \(hostLabel) (\(identity.softwareRevision))."
        )
    }
}

struct SetTouchBarModeIntent: AppIntent {
    static let title: LocalizedStringResource = "Set iPhone Touch Bar Mode"
    static let description = IntentDescription("Turns the K31 trackpad’s printed Esc and F1–F12 capacitive Touch Bar actions on or off, or toggles them, and saves to the keyboard.")
    static let openAppWhenRun = false

    @Parameter(title: "Mode", default: .toggle)
    var mode: TouchBarModeOption

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        try KeyboardAccess.shared.beginShortcut(savesSettings: true)
        defer { KeyboardAccess.shared.endShortcut() }
        let client = KeyboardClient(transport: BluetoothTransport())
        defer { client.disconnect() }
        let identity = try await client.connect()
        guard identity.runsConfigurableFirmware else {
            return .result(dialog: "Your K31 needs K31_MOD_11 firmware to customize the capacitive Touch Bar.")
        }
        var config = try await client.readConfig()
        let enabled = mode.isEnabled(currently: config.flags[.iPhoneTouchBar])
        config.flags[.iPhoneTouchBar] = enabled
        guard try await client.apply(config) == config else { throw KeyboardError.notApplied }
        try await client.save()
        KeyboardAccess.shared.settingsWereSaved()
        let stateWord = enabled ? String(localized: "enabled") : String(localized: "disabled")
        return .result(dialog: "iPhone Touch Bar is now \(stateWord) on \(identity.name).")
    }
}

struct K31ShortcutsProvider: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: SwitchKeyboardChannelIntent(),
            phrases: [
                "Switch \(\.$channel) in \(.applicationName)",
                "Switch keyboard channel in \(.applicationName)",
            ],
            shortTitle: "Switch Channel",
            systemImageName: "dot.radiowaves.left.and.right"
        )
        AppShortcut(
            intent: GetKeyboardStatusIntent(),
            phrases: [
                "Check keyboard battery in \(.applicationName)",
                "Get keyboard status in \(.applicationName)",
            ],
            shortTitle: "Keyboard Battery",
            systemImageName: "battery.100percent"
        )
        AppShortcut(
            intent: SetTouchBarModeIntent(),
            phrases: [
                "Toggle Touch Bar in \(.applicationName)",
            ],
            shortTitle: "Touch Bar Mode",
            systemImageName: "rectangle.topthird.inset.filled"
        )
    }
}
