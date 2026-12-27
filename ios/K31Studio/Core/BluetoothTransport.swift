@preconcurrency import CoreBluetooth
import Foundation

/// CoreBluetooth transport for FF00/FF01. The keyboard is normally already connected
/// to this device as a HID keyboard; the app opens its own link alongside that one.
@MainActor
final class BluetoothTransport: NSObject, KeyboardTransport {
    private static let configService = CBUUID(string: "FF00")
    private static let configCharacteristic = CBUUID(string: "FF01")
    private static let deviceInfoService = CBUUID(string: "180A")
    private static let softwareRevision = CBUUID(string: "2A28")
    private static let hidService = CBUUID(string: "1812")
    private static let batteryService = CBUUID(string: "180F")

    var onDisconnect: (() -> Void)?

    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var characteristic: CBCharacteristic?
    private var advertisedName: String?
    private var isLinked = false

    private let powerOn = Waiter<Void>()
    private let discovery = Waiter<CBPeripheral>()
    private let link = Waiter<Void>()
    private let services = Waiter<Void>()
    private let characteristics = Waiter<Void>()
    private let value = Waiter<[UInt8]>()
    private let linkLoss = Waiter<Void>()

    // MARK: - KeyboardTransport

    func connect() async throws -> DeviceIdentity {
        let central = try await poweredOnCentral()
        let target = try await findKeyboard(central)
        return try await open(target, on: central, timeout: 8)
    }

    func exchange(_ command: [UInt8]) async throws -> [UInt8] {
        guard isLinked, let peripheral, let characteristic else { throw KeyboardError.disconnected }
        do {
            // The read is issued from didWriteValueFor, once the keyboard has staged its reply.
            return try await value.wait(seconds: 4) {
                peripheral.writeValue(Data(command), for: characteristic, type: .withResponse)
            }
        } catch KeyboardError.timedOut {
            // A late reply would be mistaken for the answer to the next command.
            drop()
            throw KeyboardError.timedOut
        }
    }

    func restart(with command: [UInt8]) async throws -> DeviceIdentity {
        guard isLinked, let peripheral, let characteristic, let central else { throw KeyboardError.disconnected }
        // Clear the link state first so the expected drop isn't reported as a failure.
        isLinked = false
        self.characteristic = nil
        try? await linkLoss.wait(seconds: 1) {
            peripheral.writeValue(Data(command), for: characteristic, type: .withoutResponse)
        }
        central.cancelPeripheralConnection(peripheral)
        try await Task.sleep(for: .seconds(1.5))
        return try await open(peripheral, on: central, timeout: 18)
    }

    func disconnect() { drop() }

    // MARK: - Steps

    private func poweredOnCentral() async throws -> CBCentralManager {
        let central = central ?? CBCentralManager(delegate: self, queue: .main)
        self.central = central
        if let result = Self.powerResult(central.state) {
            try result.get()
        } else {
            // Long enough to answer the permission prompt on first launch.
            try await powerOn.wait(seconds: 60) {}
        }
        return central
    }

    private static func powerResult(_ state: CBManagerState) -> Result<Void, any Error>? {
        switch state {
        case .poweredOn: .success(())
        case .poweredOff: .failure(KeyboardError.bluetoothOff)
        case .unauthorized: .failure(KeyboardError.bluetoothDenied)
        case .unsupported: .failure(KeyboardError.bluetoothUnsupported)
        default: nil
        }
    }

    private static func isKeyboard(_ name: String?) -> Bool {
        name?.localizedCaseInsensitiveContains("wirelesskeyboard") ?? false
    }

    private func findKeyboard(_ central: CBCentralManager) async throws -> CBPeripheral {
        advertisedName = nil
        let connected = central.retrieveConnectedPeripherals(
            withServices: [Self.configService, Self.hidService, Self.deviceInfoService, Self.batteryService]
        )
        if let match = connected.first(where: { Self.isKeyboard($0.name) }) { return match }
        defer { central.stopScan() }
        do {
            return try await discovery.wait(seconds: 8) {
                central.scanForPeripherals(withServices: nil)
            }
        } catch KeyboardError.timedOut {
            throw KeyboardError.notFound
        }
    }

    private func open(_ target: CBPeripheral, on central: CBCentralManager, timeout: Double) async throws -> DeviceIdentity {
        peripheral = target
        characteristic = nil
        target.delegate = self
        do {
            try await link.wait(seconds: timeout) { central.connect(target) }
            try await services.wait(seconds: 6) {
                target.discoverServices([Self.configService, Self.deviceInfoService])
            }
            guard let config = target.services?.first(where: { $0.uuid == Self.configService }) else {
                throw KeyboardError.missingService
            }
            try await characteristics.wait(seconds: 6) {
                target.discoverCharacteristics([Self.configCharacteristic], for: config)
            }
            guard let ff01 = config.characteristics?.first(where: { $0.uuid == Self.configCharacteristic }) else {
                throw KeyboardError.missingService
            }
            let revision = try await readRevision(of: target)
            characteristic = ff01
            isLinked = true
            return DeviceIdentity(name: advertisedName ?? target.name ?? "WirelessKeyboard", softwareRevision: revision)
        } catch {
            drop()
            throw error
        }
    }

    private func readRevision(of target: CBPeripheral) async throws -> String {
        guard let info = target.services?.first(where: { $0.uuid == Self.deviceInfoService }) else { return "" }
        try await characteristics.wait(seconds: 6) {
            target.discoverCharacteristics([Self.softwareRevision], for: info)
        }
        guard let revision = info.characteristics?.first(where: { $0.uuid == Self.softwareRevision }) else { return "" }
        let bytes = try await value.wait(seconds: 4) { target.readValue(for: revision) }
        return String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .controlCharacters)
    }

    private func drop() {
        isLinked = false
        characteristic = nil
        if let peripheral { central?.cancelPeripheralConnection(peripheral) }
        peripheral = nil
        failPending(with: KeyboardError.disconnected)
    }

    private func failPending(with error: any Error) {
        link.finish(.failure(error))
        services.finish(.failure(error))
        characteristics.finish(.failure(error))
        value.finish(.failure(error))
    }

    private func completion(_ error: (any Error)?) -> Result<Void, any Error> {
        error.map { .failure(KeyboardError.linkFailure($0.localizedDescription)) } ?? .success(())
    }
}

extension BluetoothTransport: @preconcurrency CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard let result = Self.powerResult(central.state) else { return }
        powerOn.finish(result)
        if case .failure(let error) = result {
            discovery.finish(.failure(error))
            failPending(with: error)
            if isLinked {
                isLinked = false
                peripheral = nil
                onDisconnect?()
            }
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let localName = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        guard Self.isKeyboard(localName ?? peripheral.name) else { return }
        advertisedName = localName
        discovery.finish(.success(peripheral))
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard peripheral === self.peripheral else { return }
        link.finish(.success(()))
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: (any Error)?) {
        guard peripheral === self.peripheral else { return }
        link.finish(.failure(KeyboardError.linkFailure(error?.localizedDescription ?? String(localized: "connection failed"))))
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: (any Error)?) {
        guard peripheral === self.peripheral else { return }
        linkLoss.finish(.success(()))
        failPending(with: KeyboardError.disconnected)
        if isLinked {
            isLinked = false
            self.peripheral = nil
            onDisconnect?()
        }
    }
}

extension BluetoothTransport: @preconcurrency CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: (any Error)?) {
        services.finish(completion(error))
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: (any Error)?) {
        characteristics.finish(completion(error))
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: (any Error)?) {
        if let error {
            value.finish(.failure(KeyboardError.linkFailure(error.localizedDescription)))
        } else if value.isWaiting {
            peripheral.readValue(for: characteristic)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: (any Error)?) {
        value.finish(completion(error).map { [UInt8](characteristic.value ?? Data()) })
    }
}

/// Turns one delegate callback into an awaited value, with a timeout.
@MainActor
final class Waiter<Value: Sendable> {
    private var continuation: CheckedContinuation<Value, any Error>?
    private var timeout: Task<Void, Never>?

    var isWaiting: Bool { continuation != nil }

    func wait(seconds: Double, start: () -> Void) async throws -> Value {
        finish(.failure(CancellationError()))
        return try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            timeout = Task { [weak self] in
                try? await Task.sleep(for: .seconds(seconds))
                if !Task.isCancelled { self?.finish(.failure(KeyboardError.timedOut)) }
            }
            start()
        }
    }

    func finish(_ result: Result<Value, any Error>) {
        guard let continuation else { return }
        self.continuation = nil
        timeout?.cancel()
        continuation.resume(with: result)
    }
}
