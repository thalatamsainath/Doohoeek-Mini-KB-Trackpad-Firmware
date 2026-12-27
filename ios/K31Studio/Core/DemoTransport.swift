import Foundation

/// An in-memory K31 that answers the same commands as the firmware, so the app can be
/// explored without a keyboard (and in the simulator, which has no Bluetooth).
@MainActor
final class DemoTransport: KeyboardTransport {
    var onDisconnect: (() -> Void)?

    private var ram = KeyboardConfig().bytes
    private var channel: UInt8 = 0
    private var runsStock = false
    private var lastGestureID: UInt8 = 0x3F
    private var lastGestureSub: UInt8 = 0x00
    private var lastSlot: UInt8 = UInt8(GestureSlot.tap.rawValue)
    private var gestureCount: UInt16 = 12

    private var identity: DeviceIdentity {
        DeviceIdentity(
            name: "WirelessKeyboard",
            softwareRevision: runsStock ? KeyboardClient.stockRevision : "K31_MOD_v11"
        )
    }

    func connect() async throws -> DeviceIdentity {
        runsStock = false
        try await Task.sleep(for: .milliseconds(300))
        return identity
    }

    func restart(with command: [UInt8]) async throws -> DeviceIdentity {
        runsStock = true
        try await Task.sleep(for: .seconds(1))
        return identity
    }

    func disconnect() {}

    /// Lets the user test the Live Gesture Detector in demo mode without hardware.
    func simulateInput(_ input: ConfigurableInput) {
        gestureCount &+= 1
        switch input {
        case .gesture(let slot):
            switch slot {
            case .swipeUp: lastGestureID = 0x11; lastGestureSub = 0x01
            case .swipeDown: lastGestureID = 0x12; lastGestureSub = 0x01
            case .altSwipeLeft: lastGestureID = 0x14; lastGestureSub = 0xFF
            case .altSwipeRight: lastGestureID = 0x13; lastGestureSub = 0x01
            case .tapA: lastGestureID = 0x1E; lastGestureSub = 0x00
            case .tap: lastGestureID = 0x3F; lastGestureSub = 0x00
            case .swipeLeft: lastGestureID = 0x41; lastGestureSub = 0xFE
            case .swipeRight: lastGestureID = 0x41; lastGestureSub = 0x02
            case .altSwipeUp: lastGestureID = 0x41; lastGestureSub = 0xFE
            case .altSwipeDown: lastGestureID = 0x41; lastGestureSub = 0x02
            case .legacy, .spare: lastGestureID = 0x00; lastGestureSub = 0x00
            }
            lastSlot = UInt8(slot.rawValue)
        case .pinch(let dir):
            lastGestureID = 0x09
            lastGestureSub = dir == .pinchOut ? 0x02 : 0xFE
            lastSlot = dir == .pinchOut ? 0x10 : 0x11
        case .touchBar(let zone):
            lastGestureID = 0xF0
            lastGestureSub = UInt8(zone.rawValue)
            lastSlot = 0x20 + UInt8(zone.rawValue)
        }
    }

    func exchange(_ command: [UInt8]) async throws -> [UInt8] {
        try await Task.sleep(for: .milliseconds(15))
        switch command[0] {
        case 0x10:
            return reply(0x10, [])
        case 0x23:
            let sum: [UInt8] = runsStock ? [0xF3, 0xD0] : [0xC2, 0xAC]
            return reply(0x23, [0x00] + Array("1.0.1".utf8) + sum)
        case 0x30 where command[1] < KeyboardConfig.configPages:
            let start = Int(command[1]) * 16
            return reply(0x30, Array(ram[start..<start + 16]))
        case 0x30 where command[1] == KeyboardConfig.statusPage:
            let status: [UInt8] = [
                KeyboardConfig.schemaVersion,
                HostSystem.iPhone.rawValue,
                channel,
                82,
                lastGestureID,
                lastGestureSub,
                UInt8(gestureCount & 0xFF),
                UInt8(gestureCount >> 8),
                ram[5],
                ram[6],
                ram[7],
                lastSlot,
                12, 0, // 15 ms
                ram[6],
                0,
            ]
            return reply(0x30, status)
        case 0x30:
            return reply(0x30, [0xFF])
        case 0x31:
            let offset = Int(command[1])
            ram.replaceSubrange(offset..<offset + Int(command[2]), with: command[3...])
            let crc = CRC16.ccittFalse(ram[..<KeyboardConfig.bodyCount])
            ram[KeyboardConfig.bodyCount] = UInt8(crc & 0xFF)
            ram[KeyboardConfig.bodyCount + 1] = UInt8(crc >> 8)
            return reply(0x31, [0x00, command[1], command[2]])
        case 0x33:
            ram = KeyboardConfig().bytes
            return reply(0x33, [0x00])
        case 0x34:
            channel = command[1]
            return reply(0x34, [0x00, channel])
        default:
            return reply(command[0], [0x00])
        }
    }

    private func reply(_ opcode: UInt8, _ payload: [UInt8]) -> [UInt8] {
        // The stock unlock reply is the one frame with an explicit status and no payload.
        let body = opcode == 0x10 ? [0x00] : payload
        return [0x0E, UInt8(body.count + 1), opcode] + body
    }
}
