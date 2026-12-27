import Foundation

/// A copy of the keyboard's settings kept on this device.
struct SettingsBackup: Codable, Equatable, Identifiable, Sendable {
    enum Kind: String, Codable, CaseIterable, Sendable {
        case manual, beforeUpdate
    }

    let kind: Kind
    let date: Date
    /// The 96-byte config exactly as the keyboard stores it, checksum included.
    let bytes: [UInt8]

    init(kind: Kind, config: KeyboardConfig, date: Date = .now) {
        self.kind = kind
        self.date = date
        bytes = config.bytes
    }

    var id: Kind { kind }
    /// `nil` if the stored copy is damaged.
    var config: KeyboardConfig? { try? KeyboardConfig(bytes: bytes) }
}

/// Keeps one backup of each kind, and remembers a restore that an update still owes the keyboard.
@MainActor
final class SettingsBackupStore {
    enum PendingRestore: String {
        /// The settings were read just before the update, so put them back if anything changed.
        case beforeUpdate
        /// They couldn't be read, so use the newest backup, but only if the keyboard lost its settings.
        case ifReset
    }

    /// An unfinished restore is dropped after this long, so it can't undo much later changes.
    private static let pendingLifetime: TimeInterval = 24 * 60 * 60
    private static let pendingKey = "pendingSettingsRestore"
    private static let pendingDateKey = "pendingSettingsRestoreDate"

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    /// Newest first. Damaged copies are left out.
    var backups: [SettingsBackup] {
        SettingsBackup.Kind.allCases
            .compactMap { defaults.data(forKey: Self.key($0)) }
            .compactMap { try? JSONDecoder().decode(SettingsBackup.self, from: $0) }
            .filter { $0.config != nil }
            .sorted { $0.date > $1.date }
    }

    func store(_ backup: SettingsBackup) throws {
        defaults.set(try JSONEncoder().encode(backup), forKey: Self.key(backup.kind))
    }

    var pendingRestore: PendingRestore? {
        get {
            guard let started = defaults.object(forKey: Self.pendingDateKey) as? Date,
                  abs(started.timeIntervalSinceNow) < Self.pendingLifetime else { return nil }
            return defaults.string(forKey: Self.pendingKey).flatMap(PendingRestore.init)
        }
        set {
            defaults.set(newValue?.rawValue, forKey: Self.pendingKey)
            defaults.set(newValue.map { _ in Date.now }, forKey: Self.pendingDateKey)
        }
    }

    /// The settings to write to a keyboard that currently holds `config`, or `nil` to leave it alone.
    func settingsOwed(to config: KeyboardConfig) -> KeyboardConfig? {
        let owed: KeyboardConfig? = switch pendingRestore {
        case .beforeUpdate: backups.first { $0.kind == .beforeUpdate }?.config
        case .ifReset: config == KeyboardConfig() ? backups.first?.config : nil
        case nil: nil
        }
        return owed == config ? nil : owed
    }

    private static func key(_ kind: SettingsBackup.Kind) -> String { "settingsBackup.\(kind.rawValue)" }
}
