import Foundation

/// Named actions offered in the picker. Values match K31 Studio on the web.
struct ActionPreset: Identifiable, Sendable {
    let action: GestureAction
    let name: LocalizedStringResource
    let shortName: LocalizedStringResource
    let symbol: String
    var id: GestureAction { action }
}

struct ActionGroup: Identifiable, Sendable {
    let id: String
    let title: LocalizedStringResource
    var footer: LocalizedStringResource?
    let presets: [ActionPreset]
}

enum ActionCatalog {
    private static func item(
        _ mod: UInt8,
        _ key: UInt8,
        _ name: LocalizedStringResource,
        short: LocalizedStringResource? = nil,
        _ symbol: String
    ) -> ActionPreset {
        ActionPreset(action: GestureAction(mod, key), name: name, shortName: short ?? name, symbol: symbol)
    }

    static let system = ActionGroup(id: "system", title: "iPhone", presets: [
        item(0xFF, 0x02, "Home Screen", short: "Home", "house"),
        item(0xFF, 0x00, "Show or Hide On-Screen Keyboard", short: "Keyboard", "keyboard.chevron.compact.down"),
        item(0xFF, 0x04, "Search", short: "Search", "magnifyingglass"),
        item(0xFF, 0x0D, "Globe Key", short: "Globe", "globe"),
        item(0xFF, 0x03, "Lock Screen", short: "Lock", "lock"),
        item(0x00, 0x29, "Escape", short: "Esc", "escape"),
    ])

    static let zoom = ActionGroup(
        id: "zoom",
        title: "Zoom",
        footer: "⌘= and ⌘- zoom Safari, Maps, Mail, Notes and PDFs out of the box. For full-screen zoom in every app, choose Screen Zoom and turn on Settings > Accessibility > Zoom > Keyboard Shortcuts.",
        presets: [
            item(0x08, 0x2E, "Zoom In", short: "Zoom +", "plus.magnifyingglass"),
            item(0x08, 0x2D, "Zoom Out", short: "Zoom −", "minus.magnifyingglass"),
            item(0x08, 0x27, "Actual Size", short: "100%", "1.magnifyingglass"),
            item(0x0C, 0x2E, "Screen Zoom In", short: "Screen +", "arrow.up.left.and.arrow.down.right"),
            item(0x0C, 0x2D, "Screen Zoom Out", short: "Screen −", "arrow.down.right.and.arrow.up.left"),
            item(0x0C, 0x25, "Toggle Screen Zoom", short: "Zoom", "magnifyingglass.circle"),
        ]
    )

    static let mouse = ActionGroup(
        id: "mouse",
        title: "Mouse Buttons",
        footer: "Use these for App Switcher, Control Center or a shortcut. After saving, go to Settings > Accessibility > Touch > AssistiveTouch > Devices, choose WirelessKeyboard, and assign the button.",
        presets: [
            item(0xFE, 0x04, "Mouse Button 3", short: "Mouse 3", "computermouse"),
            item(0xFE, 0x08, "Mouse Button 4", short: "Mouse 4", "computermouse"),
            item(0xFE, 0x10, "Mouse Button 5", short: "Mouse 5", "computermouse"),
            item(0xFE, 0x20, "Mouse Button 6", short: "Mouse 6", "computermouse"),
            item(0xFE, 0x40, "Mouse Button 7", short: "Mouse 7", "computermouse"),
            item(0xFE, 0x80, "Mouse Button 8", short: "Mouse 8", "computermouse"),
        ]
    )

    static let navigation = ActionGroup(id: "navigation", title: "Navigation", presets: [
        item(0x08, 0x2C, "Spotlight", short: "Spotlight", "magnifyingglass"),
        item(0x08, 0x2F, "Back", short: "Back", "chevron.backward"),
        item(0x08, 0x30, "Forward", short: "Forward", "chevron.forward"),
        item(0x0A, 0x2F, "Previous Tab", short: "Prev Tab", "arrow.left.square"),
        item(0x0A, 0x30, "Next Tab", short: "Next Tab", "arrow.right.square"),
        item(0x08, 0x1A, "Close Tab", short: "Close", "xmark.square"),
        item(0x08, 0x2B, "Next App", short: "Next App", "square.on.square"),
        item(0x0A, 0x2B, "Previous App", short: "Prev App", "square.on.square"),
        item(0x0A, 0x20, "Screenshot", short: "Shot", "camera.viewfinder"),
    ])

    static let mac = ActionGroup(id: "mac", title: "Mac", presets: [
        item(0x01, 0x52, "Mission Control", short: "Mission", "rectangle.3.group"),
        item(0x01, 0x51, "App Exposé", short: "Exposé", "macwindow.on.rectangle"),
        item(0x01, 0x50, "Space to the Left", short: "Space ←", "arrow.left.to.line"),
        item(0x01, 0x4F, "Space to the Right", short: "Space →", "arrow.right.to.line"),
        item(0x00, 0x44, "Show Desktop", short: "Desktop", "menubar.dock.rectangle"),
        item(0x00, 0x29, "Escape", short: "Esc", "escape"),
    ])

    static let media = ActionGroup(id: "media", title: "Media and Display", presets: [
        item(0xFF, 0x07, "Play or Pause", short: "Play", "playpause"),
        item(0xFF, 0x05, "Next Track", short: "Next", "forward"),
        item(0xFF, 0x06, "Previous Track", short: "Prev", "backward"),
        item(0xFF, 0x0B, "Volume Up", short: "Vol +", "speaker.wave.3"),
        item(0xFF, 0x0C, "Volume Down", short: "Vol −", "speaker.wave.1"),
        item(0xFF, 0x0A, "Mute", short: "Mute", "speaker.slash"),
        item(0xFF, 0x08, "Brightness Up", short: "Bright +", "sun.max"),
        item(0xFF, 0x09, "Brightness Down", short: "Bright −", "sun.min"),
    ])

    static let off = ActionPreset(action: .disabled, name: "Do Nothing", shortName: "Off", symbol: "nosign")

    static func groups(for profile: GestureProfile) -> [ActionGroup] {
        switch profile {
        case .iPhone: [system, zoom, navigation, mouse, media]
        case .mac: [mac, zoom, navigation, media]
        }
    }

    private static let byAction: [GestureAction: ActionPreset] = {
        var map: [GestureAction: ActionPreset] = [off.action: off]
        for preset in [system, zoom, mouse, navigation, mac, media].flatMap(\.presets) where map[preset.action] == nil {
            map[preset.action] = preset
        }
        return map
    }()

    static func preset(for action: GestureAction) -> ActionPreset? { byAction[action] }

    static func symbol(for action: GestureAction) -> String {
        preset(for: action)?.symbol ?? (action.isShortcut ? "command" : "questionmark.square")
    }

    static func name(for action: GestureAction) -> String {
        if let preset = preset(for: action) { return String(localized: preset.name) }
        if action.isShortcut { return HIDKey.shortcutText(for: action) }
        return String(localized: "Unknown Action (\(Int(action.modifier)), \(Int(action.key)))")
    }

    static func shortName(for action: GestureAction) -> String {
        if let preset = preset(for: action) { return String(localized: preset.shortName) }
        if action.isShortcut { return HIDKey.shortcutText(for: action) }
        return "?"
    }
}

/// HID keyboard modifier bits.
struct ShortcutModifier: Identifiable, Sendable {
    let mask: UInt8
    let name: LocalizedStringResource
    let symbol: String
    var id: UInt8 { mask }

    /// In the order Apple platforms write them.
    static let all = [
        ShortcutModifier(mask: 0x01, name: "Control", symbol: "⌃"),
        ShortcutModifier(mask: 0x04, name: "Option", symbol: "⌥"),
        ShortcutModifier(mask: 0x02, name: "Shift", symbol: "⇧"),
        ShortcutModifier(mask: 0x08, name: "Command", symbol: "⌘"),
    ]
}

/// Keys that can end a custom shortcut, by HID usage (US layout labels).
struct HIDKey: Identifiable, Sendable {
    let usage: UInt8
    let label: String
    var id: UInt8 { usage }

    static let all: [HIDKey] = {
        let letters = "ABCDEFGHIJKLMNOPQRSTUVWXYZ".enumerated().map { HIDKey(usage: 0x04 + UInt8($0.offset), label: String($0.element)) }
        let digits = "1234567890".enumerated().map { HIDKey(usage: 0x1E + UInt8($0.offset), label: String($0.element)) }
        let named: [HIDKey] = [
            (0x28, "Return"), (0x29, "Escape"), (0x2A, "Delete"), (0x2B, "Tab"), (0x2C, "Space"),
            (0x2D, "-"), (0x2E, "="), (0x2F, "["), (0x30, "]"), (0x31, "\\"), (0x33, ";"), (0x34, "'"),
            (0x35, "`"), (0x36, ","), (0x37, "."), (0x38, "/"),
            (0x4A, "Home"), (0x4B, "Page Up"), (0x4C, "Forward Delete"), (0x4D, "End"), (0x4E, "Page Down"),
            (0x50, "←"), (0x4F, "→"), (0x52, "↑"), (0x51, "↓"),
        ].map { HIDKey(usage: $0.0, label: $0.1) }
        let functionKeys = (1...12).map { HIDKey(usage: 0x39 + UInt8($0), label: "F\($0)") }
        return letters + digits + named + functionKeys
    }()

    private static let labels = Dictionary(uniqueKeysWithValues: all.map { ($0.usage, $0.label) })

    static func label(for usage: UInt8) -> String {
        labels[usage] ?? String(format: "0x%02X", usage)
    }

    static func shortcutText(for action: GestureAction) -> String {
        // The high nibble holds the right-hand copies of the same modifiers.
        let held = action.modifier | action.modifier >> 4
        let modifiers = ShortcutModifier.all.filter { held & $0.mask != 0 }.map(\.symbol).joined()
        return modifiers + (action.key == 0 ? "" : label(for: action.key))
    }
}
