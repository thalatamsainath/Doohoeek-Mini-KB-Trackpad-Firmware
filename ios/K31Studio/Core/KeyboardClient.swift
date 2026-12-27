import Foundation

struct DeviceIdentity: Equatable, Sendable {
    var name: String
    var softwareRevision: String

    var runsConfigurableFirmware: Bool { softwareRevision.hasPrefix("K31_MOD_v") }
    var runsCurrentFirmware: Bool { softwareRevision == "K31_MOD_v11" }
}

/// Moves raw commands to a keyboard. One command is in flight at a time;
/// `KeyboardClient` provides the queueing.
@MainActor
protocol KeyboardTransport: AnyObject {
    var onDisconnect: (() -> Void)? { get set }
    func connect() async throws -> DeviceIdentity
    /// Writes a command to FF01 and returns the reply read back from it.
    func exchange(_ command: [UInt8]) async throws -> [UInt8]
    /// Sends a command that restarts the keyboard, then connects to the same keyboard again.
    func restart(with command: [UInt8]) async throws -> DeviceIdentity
    func disconnect()
}

enum KeyboardError: LocalizedError, Equatable {
    case bluetoothOff, bluetoothDenied, bluetoothUnsupported
    case notFound, timedOut, disconnected
    case missingService
    case linkFailure(String)
    case unexpectedReply(opcode: UInt8)
    case rejected(opcode: UInt8)
    case unsupportedConfig(version: UInt8)
    case damagedConfig
    case notApplied
    case noStockFirmware
    case rollbackUnverified(running: String)

    var errorDescription: String? {
        switch self {
        case .bluetoothOff: String(localized: "Bluetooth is off. Turn it on in Control Center or Settings, then try again.")
        case .bluetoothDenied: String(localized: "K31 Studio can’t use Bluetooth. Allow it in Settings > Privacy & Security > Bluetooth.")
        case .bluetoothUnsupported: String(localized: "This device doesn’t support Bluetooth Low Energy.")
        case .notFound: String(localized: "No keyboard found. Unfold it, make sure it’s connected to this device in Settings > Bluetooth, then try again.")
        case .timedOut: String(localized: "The keyboard stopped responding. Press a key to wake it, then reconnect.")
        case .disconnected: String(localized: "The keyboard disconnected. Press a key to wake it, then reconnect.")
        case .missingService: String(localized: "This keyboard doesn’t have the K31 configuration service.")
        case .linkFailure(let reason): String(localized: "Bluetooth reported a problem: \(reason)")
        case .unexpectedReply(let opcode): String(localized: "The keyboard sent a reply the app doesn’t understand (command \(Self.hex(opcode))).")
        case .rejected(let opcode): String(localized: "The keyboard refused the change (command \(Self.hex(opcode))).")
        case .unsupportedConfig(let version) where version > KeyboardConfig.schemaVersion:
            String(localized: "This keyboard’s firmware is newer than the app. Update K31 Studio, then connect again.")
        case .unsupportedConfig: String(localized: "This keyboard’s firmware is older than K31_MOD_11. Tap Update Firmware to install K31_MOD_11 right from this device.")
        case .damagedConfig: String(localized: "The settings read from the keyboard failed their checksum. Try connecting again.")
        case .notApplied: String(localized: "The keyboard kept different values from the ones sent. The app now shows what the keyboard is using.")
        case .noStockFirmware: String(localized: "The keyboard refused to switch: its other firmware bank didn’t pass verification. Nothing changed.")
        case .rollbackUnverified(let running): String(localized: "The keyboard restarted but reports firmware \(running), not the stock version. Turn it off and on, then reconnect to check it.")
        }
    }

    private static func hex(_ value: UInt8) -> String { String(format: "0x%02X", value) }
}

enum HostSystem: UInt8, Sendable {
    case windows = 0, android, iPad, mac, iPhone, chromeOS
}

struct LiveStatus: Equatable, Sendable {
    var host: HostSystem?
    var channel: Int
    var battery: Int
    var lastGestureID: UInt8
    var lastGestureSub: UInt8 = 0
    var lastSlot: UInt8 = 0xFF
    var gestureCount: Int
    /// The time between Bluetooth slots, which the connected device chooses. `nil` before K31_MOD_11.
    var bluetoothInterval: Duration?
    /// Trackpad reports sent so far. Wraps at 256.
    var reportCount: UInt8 = 0
}

struct FirmwareInfo: Equatable, Sendable {
    var version: String
    var checksum: UInt16
}

/// The FF01 configuration protocol (opcodes 0x30...0x35), independent of the radio.
@MainActor
final class KeyboardClient {
    nonisolated static let stockRevision = "K31_DEUK_02"
    nonisolated static let stockChecksum: UInt16 = 0xD0F3
    /// Matches the desktop bridge. The firmware accepts up to 14.
    nonisolated static let writeChunk = 12

    let transport: any KeyboardTransport
    private var queueTail: Task<Void, Never>?

    init(transport: any KeyboardTransport) {
        self.transport = transport
    }

    func connect() async throws -> DeviceIdentity {
        try await exclusive { [self] in
            let identity = try await transport.connect()
            if identity.runsConfigurableFirmware { try await unlock() }
            return identity
        }
    }

    func readConfig() async throws -> KeyboardConfig {
        try await exclusive { [self] in try await readConfigPages() }
    }

    func readStatus() async throws -> LiveStatus {
        try await exclusive { [self] in
            let page = try await readPage(KeyboardConfig.statusPage)
            let units = Int(page[12]) | Int(page[13]) << 8
            return LiveStatus(
                host: HostSystem(rawValue: page[1]),
                channel: Int(page[2]),
                battery: Int(page[3]),
                lastGestureID: page[4],
                lastGestureSub: page[5],
                lastSlot: page.count > 11 ? page[11] : 0xFF,
                gestureCount: Int(page[6]) | Int(page[7]) << 8,
                bluetoothInterval: units == 0 ? nil : .microseconds(units * 1250),
                reportCount: page[15]
            )
        }
    }

    /// Applies a config to RAM and returns what the keyboard holds afterwards.
    func apply(_ config: KeyboardConfig) async throws -> KeyboardConfig {
        try await exclusive { [self] in
            let body = config.body
            for offset in stride(from: 0, to: body.count, by: Self.writeChunk) {
                let chunk = body[offset..<min(offset + Self.writeChunk, body.count)]
                try await command([0x31, UInt8(offset), UInt8(chunk.count)] + chunk)
            }
            return try await readConfigPages()
        }
    }

    /// Writes the config in RAM to flash.
    func save() async throws {
        try await exclusive { [self] in _ = try await command([0x32]) }
    }

    func resetToDefaults() async throws -> KeyboardConfig {
        try await exclusive { [self] in
            try await command([0x33])
            return try await readConfigPages()
        }
    }

    func switchChannel(to channel: Int) async throws {
        try await exclusive { [self] in _ = try await command([0x34, UInt8(channel)]) }
    }

    /// Boots the other firmware bank and confirms the stock image is what's running.
    /// The revision must be read after the restart: the checksum alone changes as soon
    /// as the bank is selected, even if the keyboard never rebooted.
    func rollBackToStock() async throws -> DeviceIdentity {
        try await exclusive { [self] in
            _ = try await firmwareInfo()
            do {
                try await command([0x35, 0xA5, 0x5A])
            } catch KeyboardError.rejected {
                throw KeyboardError.noStockFirmware
            }
            let identity = try await transport.restart(with: [0x35, 0x5A, 0xA5])
            try await unlock()
            let info = try await firmwareInfo()
            guard identity.softwareRevision == Self.stockRevision, info.checksum == Self.stockChecksum else {
                throw KeyboardError.rollbackUnverified(running: identity.softwareRevision)
            }
            return identity
        }
    }

    func disconnect() { transport.disconnect() }

    // MARK: - Protocol steps (call only from inside `exclusive`)

    private func unlock() async throws {
        guard try await transport.exchange([0x10, 0x00]) == [0x0E, 0x02, 0x10, 0x00] else {
            throw KeyboardError.unexpectedReply(opcode: 0x10)
        }
    }

    private func readPage(_ page: UInt8) async throws -> [UInt8] {
        let reply = try await transport.exchange([0x30, page])
        guard reply.count == 19, reply[0] == 0x0E, reply[2] == 0x30 else {
            throw KeyboardError.unexpectedReply(opcode: 0x30)
        }
        return Array(reply[3...])
    }

    private func readConfigPages() async throws -> KeyboardConfig {
        let page0 = try await readPage(0)
        // Fail fast with unsupportedConfig if the keyboard is running an older schema (e.g. v6 = 64 B)
        // before requesting pages 4..5, which only exist on schema v7+ (96 B).
        if page0[4] != KeyboardConfig.schemaVersion {
            throw KeyboardError.unsupportedConfig(version: page0[4])
        }
        var bytes = page0
        for page in UInt8(1)..<KeyboardConfig.configPages { bytes += try await readPage(page) }
        do {
            return try KeyboardConfig(bytes: bytes)
        } catch ConfigError.unsupportedVersion(let version) {
            throw KeyboardError.unsupportedConfig(version: version)
        } catch {
            throw KeyboardError.damagedConfig
        }
    }

    private func firmwareInfo() async throws -> FirmwareInfo {
        let reply = try await transport.exchange([0x23, 0x00])
        guard reply.count >= 11, reply[0] == 0x0E, reply[2] == 0x23, reply[3] == 0x00 else {
            throw KeyboardError.unexpectedReply(opcode: 0x23)
        }
        let version = String(decoding: reply[4..<9], as: UTF8.self).trimmingCharacters(in: .controlCharacters)
        return FirmwareInfo(version: version, checksum: UInt16(reply[9]) | UInt16(reply[10]) << 8)
    }

    @discardableResult
    private func command(_ bytes: [UInt8]) async throws -> [UInt8] {
        let reply = try await transport.exchange(bytes)
        guard reply.count >= 4, reply[0] == 0x0E, reply[2] == bytes[0] else {
            throw KeyboardError.unexpectedReply(opcode: bytes[0])
        }
        guard reply[3] == 0x00 else { throw KeyboardError.rejected(opcode: bytes[0]) }
        return reply
    }

    /// Runs operations one after another, so status polling never lands between
    /// the chunks of a write.
    private func exclusive<T: Sendable>(_ operation: @escaping @MainActor () async throws -> T) async throws -> T {
        let previous = queueTail
        let task = Task { @MainActor in
            await previous?.value
            return try await operation()
        }
        queueTail = Task { _ = try? await task.value }
        return try await task.value
    }
}
