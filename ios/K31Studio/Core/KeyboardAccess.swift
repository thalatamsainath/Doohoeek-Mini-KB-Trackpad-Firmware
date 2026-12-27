import Foundation

/// Keeps Shortcuts actions and firmware updates from talking to the keyboard at the same time.
/// App Intents run in the app's process, so one shared instance sees both.
@MainActor
final class KeyboardAccess {
    static let shared = KeyboardAccess()

    enum AccessError: LocalizedError, Equatable {
        case updatingFirmware, shortcutRunning, unsavedChanges

        var errorDescription: String? {
            switch self {
            case .updatingFirmware:
                String(localized: "K31 Studio is checking or updating the keyboard’s firmware. Try again when it’s done.")
            case .shortcutRunning:
                String(localized: "A shortcut is using the keyboard. Try again in a moment.")
            case .unsavedChanges:
                String(localized: "K31 Studio has settings you tried but didn’t save. Save them in the app first, then try again.")
            }
        }
    }

    private var isUpdatingFirmware = false
    private var runningShortcuts = 0
    /// The keyboard holds settings that were tried in the app but not saved. Saving writes
    /// everything the keyboard holds, so a shortcut that saves would keep them too.
    var hasUnsavedChanges = false

    /// The keyboard confirms a save at once, then rewrites a 4 KB flash block in the background, 32 bytes
    /// at a time. Restarting it before that ends could lose the settings. This is the estimated worst case.
    private let saveDuration: Duration
    private var lastSave: ContinuousClock.Instant?

    init(saveDuration: Duration = .seconds(12)) { self.saveDuration = saveDuration }

    func settingsWereSaved() { lastSave = .now }

    /// Call before anything that restarts the keyboard.
    func waitForSaveToFinish() async {
        guard let lastSave else { return }
        try? await Task.sleep(until: lastSave + saveDuration)
    }

    func beginFirmwareWork() throws {
        guard !isUpdatingFirmware else { throw AccessError.updatingFirmware }
        guard runningShortcuts == 0 else { throw AccessError.shortcutRunning }
        isUpdatingFirmware = true
    }

    func endFirmwareWork() { isUpdatingFirmware = false }

    /// Starts a Shortcuts action, refusing while firmware work is in progress.
    func beginShortcut(savesSettings: Bool = false) throws {
        guard !isUpdatingFirmware else { throw AccessError.updatingFirmware }
        guard !(savesSettings && hasUnsavedChanges) else { throw AccessError.unsavedChanges }
        runningShortcuts += 1
    }

    func endShortcut() { runningShortcuts -= 1 }
}
