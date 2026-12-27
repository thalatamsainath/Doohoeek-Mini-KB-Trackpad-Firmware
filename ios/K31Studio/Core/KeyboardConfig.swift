import Foundation

/// What a gesture, pinch, or Touch Bar zone sends. Mirrors the firmware's `[mod, key]` pair:
/// - `mod` 0x00...0xFD: keyboard shortcut (`mod` = HID modifier bits, `key` = HID usage)
/// - `mod` 0xFE: mouse button (`key` = button bitmask)
/// - `mod` 0xFF: consumer control (`key` = bit index in the consumer report)
struct GestureAction: Hashable, Sendable {
    static let mouseButton: UInt8 = 0xFE
    static let consumer: UInt8 = 0xFF
    static let disabled = GestureAction(0x00, 0x00)

    var modifier: UInt8
    var key: UInt8

    init(_ modifier: UInt8, _ key: UInt8) {
        self.modifier = modifier
        self.key = key
    }

    var isShortcut: Bool { modifier < Self.mouseButton }
}

/// The 12 firmware multi-finger gesture slots. Slots 6 and 11 exist in the stored config
/// for backward compatibility, while the firmware leaves them untriggered.
enum GestureSlot: Int, CaseIterable, Identifiable, Sendable {
    case swipeUp = 0, swipeDown, altSwipeLeft, altSwipeRight, tapA, tap
    case legacy
    case swipeLeft, swipeRight, altSwipeUp, altSwipeDown
    case spare

    var id: Int { rawValue }

    static let primary: [GestureSlot] = [.swipeUp, .swipeDown, .swipeLeft, .swipeRight, .tap]
    /// The touch controller sometimes reports the same movement under a second ID.
    static let alternate: [GestureSlot] = [.altSwipeUp, .altSwipeDown, .altSwipeLeft, .altSwipeRight, .tapA]
}

/// Two-finger pinch directions (`gid == 0x09` in `k31_mod.c`).
enum PinchDirection: Int, CaseIterable, Identifiable, Sendable {
    case pinchOut = 0
    case pinchIn = 1

    var id: Int { rawValue }
}

/// The 13 printed capacitive zones along the top edge of the K31 trackpad (`Esc`, `F1`...`F12`).
enum TouchBarZone: Int, CaseIterable, Identifiable, Sendable {
    case esc = 0
    case f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11, f12

    var id: Int { rawValue }

    var keyLabel: String {
        switch self {
        case .esc: "Esc"
        default: "F\(rawValue)"
        }
    }
}

/// Any trackpad gesture, pinch direction, or Touch Bar zone that can hold a `GestureAction`.
enum ConfigurableInput: Hashable, Identifiable, Sendable {
    case gesture(GestureSlot)
    case pinch(PinchDirection)
    case touchBar(TouchBarZone)

    var id: String {
        switch self {
        case .gesture(let slot): "g-\(slot.rawValue)"
        case .pinch(let dir): "p-\(dir.rawValue)"
        case .touchBar(let zone): "tb-\(zone.rawValue)"
        }
    }

    /// Decodes the live status page's `last_slot` (and falls back to `last_gid`/`last_gsub`).
    static func decode(statusSlot: UInt8, gestureID: UInt8, sub: UInt8) -> ConfigurableInput? {
        switch statusSlot {
        case 0x00...0x0B:
            if let slot = GestureSlot(rawValue: Int(statusSlot)), slot != .legacy, slot != .spare {
                return .gesture(slot)
            }
        case 0x10:
            return .pinch(.pinchOut)
        case 0x11:
            return .pinch(.pinchIn)
        case 0x20...0x2C:
            if let zone = TouchBarZone(rawValue: Int(statusSlot - 0x20)) {
                return .touchBar(zone)
            }
        default:
            break
        }

        switch gestureID {
        case 0x11: return .gesture(.swipeUp)
        case 0x12: return .gesture(.swipeDown)
        case 0x14: return .gesture(.altSwipeLeft)
        case 0x13: return .gesture(.altSwipeRight)
        case 0x1E: return .gesture(.tapA)
        case 0x3F: return .gesture(.tap)
        case 0x09: return Int8(bitPattern: sub) >= 0 ? .pinch(.pinchOut) : .pinch(.pinchIn)
        case 0xF0:
            if let zone = TouchBarZone(rawValue: Int(sub)) { return .touchBar(zone) }
        default:
            break
        }
        return nil
    }
}

struct FeatureFlags: OptionSet, Hashable, Sendable {
    let rawValue: UInt8

    static let macGestures = FeatureFlags(rawValue: 1 << 0)
    // Bit 1 (iPad touchpad map) is retired: it made iPhone drop the keyboard, so the firmware clears it.
    static let swapOptionCommand = FeatureFlags(rawValue: 1 << 2)
    static let channel3 = FeatureFlags(rawValue: 1 << 3)
    static let iPhoneGestures = FeatureFlags(rawValue: 1 << 4)
    static let iPhoneTouchBar = FeatureFlags(rawValue: 1 << 5)

    /// Every flag the firmware accepts. All are on by default.
    static let defaults: FeatureFlags = [
        .macGestures, .swapOptionCommand, .channel3, .iPhoneGestures, .iPhoneTouchBar,
    ]

    /// Lets SwiftUI toggles bind to a single flag by key path.
    subscript(flag: FeatureFlags) -> Bool {
        get { contains(flag) }
        set { if newValue { insert(flag) } else { remove(flag) } }
    }
}

/// Units the firmware sends for each scroll report from the trackpad.
enum ScrollStep: UInt8, CaseIterable, Identifiable, Sendable {
    case one = 1, two, three, four
    /// The trackpad's own uneven values, as in stock firmware.
    case original = 0xFF

    var id: Self { self }
}

enum GestureProfile: String, CaseIterable, Identifiable, Sendable {
    case iPhone, mac
    var id: Self { self }
}

enum ConfigError: Error, Equatable {
    case wrongLength(Int)
    case badMagic
    case badChecksum
    case unsupportedVersion(UInt8)
}

/// `K31Config` schema v7: 96 little-endian bytes (6 × 16 B pages) ending in a CRC-16.
struct KeyboardConfig: Hashable, Sendable {
    static let byteCount = 96
    /// Everything except the CRC, which the firmware recalculates itself.
    static let bodyCount = 94
    static let configPages: UInt8 = 6
    static let statusPage: UInt8 = 6
    static let schemaVersion: UInt8 = 7
    static let slaveLatencyRange = 0...23
    static let pointerGainRange = 4...16

    private static let magic: [UInt8] = [0x4D, 0x31, 33 + 18, 0x4B] // "K31M" = 4D 31 33 4B
    private static let macOffset = 0x08
    private static let iPhoneOffset = 0x20
    private static let touchBarOffset = 0x38
    private static let macPinchOffset = 0x52
    private static let iPhonePinchOffset = 0x56
    private static let scrollOffset = 0x5A

    var flags: FeatureFlags = .defaults
    /// BLE slave latency in 7.5 ms connection intervals.
    var slaveLatency = 5
    /// Pointer gain in 0.25x steps. 4 (1x) leaves the stock pointer untouched.
    var pointerGain = 4
    var macActions = Self.defaultMacActions
    var iPhoneActions = Self.defaultIPhoneActions
    var iPhoneTouchBarActions = Self.defaultIPhoneTouchBarActions
    var macPinchActions = Self.defaultPinchActions
    var iPhonePinchActions = Self.defaultPinchActions
    /// Bytes 0x5A...0x5D. The last one is unused and kept as read.
    private var scrollValues = [UInt8](repeating: 0, count: 4)

    enum ScrollSetting: Int, CaseIterable, Sendable {
        case iPhoneSideways, mac, iPhoneVertical

        /// Stored as 0, so keyboards configured before the setting existed use it too.
        var defaultStep: ScrollStep {
            switch self {
            case .iPhoneSideways: .two
            case .mac: .one
            case .iPhoneVertical: .original
            }
        }
    }

    subscript(scroll setting: ScrollSetting) -> ScrollStep {
        get { ScrollStep(rawValue: scrollValues[setting.rawValue]) ?? setting.defaultStep }
        set { scrollValues[setting.rawValue] = newValue == setting.defaultStep ? 0 : newValue.rawValue }
    }

    init() {}

    init(bytes: [UInt8]) throws {
        guard bytes.count == Self.byteCount else { throw ConfigError.wrongLength(bytes.count) }
        guard Array(bytes[0..<4]) == [0x4D, 0x31, 0x33, 0x4B] else { throw ConfigError.badMagic }
        guard bytes[4] == Self.schemaVersion else { throw ConfigError.unsupportedVersion(bytes[4]) }
        let stored = UInt16(bytes[Self.bodyCount]) | UInt16(bytes[Self.bodyCount + 1]) << 8
        guard CRC16.ccittFalse(bytes[..<Self.bodyCount]) == stored else { throw ConfigError.badChecksum }

        flags = FeatureFlags(rawValue: bytes[5])
        slaveLatency = Int(bytes[6])
        pointerGain = Int(bytes[7])
        macActions = Self.actions(count: GestureSlot.allCases.count, in: bytes, at: Self.macOffset)
        iPhoneActions = Self.actions(count: GestureSlot.allCases.count, in: bytes, at: Self.iPhoneOffset)
        iPhoneTouchBarActions = Self.actions(count: TouchBarZone.allCases.count, in: bytes, at: Self.touchBarOffset)
        macPinchActions = Self.actions(count: PinchDirection.allCases.count, in: bytes, at: Self.macPinchOffset)
        iPhonePinchActions = Self.actions(count: PinchDirection.allCases.count, in: bytes, at: Self.iPhonePinchOffset)
        scrollValues = Array(bytes[Self.scrollOffset..<Self.bodyCount])
    }

    /// The 94 bytes sent to the keyboard.
    var body: [UInt8] {
        var out: [UInt8] = [0x4D, 0x31, 0x33, 0x4B]
        out.append(Self.schemaVersion)
        out.append(flags.rawValue)
        out.append(UInt8(clamping: slaveLatency))
        out.append(UInt8(clamping: pointerGain))
        for action in macActions + iPhoneActions + iPhoneTouchBarActions + macPinchActions + iPhonePinchActions {
            out.append(action.modifier)
            out.append(action.key)
        }
        return out + scrollValues
    }

    /// The full 96-byte image, as the firmware stores it.
    var bytes: [UInt8] {
        let body = body
        let crc = CRC16.ccittFalse(body[...])
        return body + [UInt8(crc & 0xFF), UInt8(crc >> 8)]
    }

    subscript(profile: GestureProfile, slot: GestureSlot) -> GestureAction {
        get { profile == .mac ? macActions[slot.rawValue] : iPhoneActions[slot.rawValue] }
        set {
            if profile == .mac {
                macActions[slot.rawValue] = newValue
            } else {
                iPhoneActions[slot.rawValue] = newValue
            }
        }
    }

    subscript(profile: GestureProfile, pinch: PinchDirection) -> GestureAction {
        get { profile == .mac ? macPinchActions[pinch.rawValue] : iPhonePinchActions[pinch.rawValue] }
        set {
            if profile == .mac {
                macPinchActions[pinch.rawValue] = newValue
            } else {
                iPhonePinchActions[pinch.rawValue] = newValue
            }
        }
    }

    subscript(zone: TouchBarZone) -> GestureAction {
        get { iPhoneTouchBarActions[zone.rawValue] }
        set { iPhoneTouchBarActions[zone.rawValue] = newValue }
    }

    subscript(profile: GestureProfile, input: ConfigurableInput) -> GestureAction {
        get {
            switch input {
            case .gesture(let slot): self[profile, slot]
            case .pinch(let dir): self[profile, dir]
            case .touchBar(let zone): self[zone]
            }
        }
        set {
            switch input {
            case .gesture(let slot): self[profile, slot] = newValue
            case .pinch(let dir): self[profile, dir] = newValue
            case .touchBar(let zone): self[zone] = newValue
            }
        }
    }

    mutating func resetTouchBarToDefaults() {
        iPhoneTouchBarActions = Self.defaultIPhoneTouchBarActions
    }

    private static func actions(count: Int, in bytes: [UInt8], at offset: Int) -> [GestureAction] {
        (0..<count).map {
            GestureAction(bytes[offset + $0 * 2], bytes[offset + $0 * 2 + 1])
        }
    }

    static let defaultMacActions = [
        GestureAction(0x01, 0x52), GestureAction(0x01, 0x51), GestureAction(0x01, 0x50), GestureAction(0x01, 0x4F),
        GestureAction(0x08, 0x2C), GestureAction(0x08, 0x2C), GestureAction(0x08, 0x2C), GestureAction(0x01, 0x50),
        GestureAction(0x01, 0x4F), GestureAction(0x01, 0x52), GestureAction(0x01, 0x51), .disabled,
    ]

    static let defaultIPhoneActions = [
        GestureAction(0xFF, 0x02), GestureAction(0x08, 0x2C), GestureAction(0x08, 0x2F), GestureAction(0x08, 0x30),
        GestureAction(0xFF, 0x00), GestureAction(0xFF, 0x00), GestureAction(0xFF, 0x02), GestureAction(0x08, 0x2F),
        GestureAction(0x08, 0x30), GestureAction(0xFF, 0x02), GestureAction(0x08, 0x2C), .disabled,
    ]

    static let defaultPinchActions = [
        GestureAction(0x08, 0x2E), // Pinch Out -> Zoom In (Cmd+=)
        GestureAction(0x08, 0x2D), // Pinch In  -> Zoom Out (Cmd+-)
    ]

    /// Esc | Home | App Switcher | Spotlight | Bright- | Bright+ | Virtual KB | Prev | Play/Pause | Next | Mute | Vol- | Vol+
    static let defaultIPhoneTouchBarActions = [
        GestureAction(0x00, 0x29), // Esc
        GestureAction(0xFF, 0x02), // F1: Home Screen
        GestureAction(0xFE, 0x08), // F2: App Switcher (AssistiveTouch Mouse Button 4)
        GestureAction(0x08, 0x2C), // F3: Spotlight
        GestureAction(0xFF, 0x09), // F4: Brightness Down
        GestureAction(0xFF, 0x08), // F5: Brightness Up
        GestureAction(0xFF, 0x00), // F6: Show or Hide On-Screen Keyboard
        GestureAction(0xFF, 0x06), // F7: Previous Track
        GestureAction(0xFF, 0x07), // F8: Play or Pause
        GestureAction(0xFF, 0x05), // F9: Next Track
        GestureAction(0xFF, 0x0A), // F10: Mute
        GestureAction(0xFF, 0x0C), // F11: Volume Down
        GestureAction(0xFF, 0x0B), // F12: Volume Up
    ]
}

enum CRC16 {
    static func ccittFalse(_ data: ArraySlice<UInt8>) -> UInt16 {
        data.reduce(0xFFFF) { crc, byte in
            (0..<8).reduce(crc ^ UInt16(byte) << 8) { value, _ in
                value & 0x8000 != 0 ? (value << 1) ^ 0x1021 : value << 1
            }
        }
    }
}
