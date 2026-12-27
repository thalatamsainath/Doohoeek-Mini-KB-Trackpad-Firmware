import SwiftUI

struct KeyboardView: View {
    @Environment(KeyboardModel.self) private var model

    var body: some View {
        NavigationStack {
            PaneForm {
                StatusSection()
                ChannelSection()
                KeyOptionsSection()
            } trailing: {
                PointerSection()
                ScrollSection()
                WakeSection()
                BackupSection()
                MaintenanceSection()
                Section { AboutButton() }
            }
            .tabTitle("Keyboard & Trackpad")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(model.isDemo ? "End Demo" : "Disconnect") { model.disconnect() }
                        .disabled(model.activity != nil)
                }
            }
        }
    }
}

private struct StatusSection: View {
    @Environment(KeyboardModel.self) private var model

    var body: some View {
        Section {
            LabeledContent("Name", value: model.deviceName)
            LabeledContent("Battery") {
                if let battery = model.status?.battery {
                    HStack(spacing: 6) {
                        Text(Double(battery) / 100, format: .percent.precision(.fractionLength(0)))
                        Image(systemName: batterySymbol(battery))
                            .accessibilityHidden(true)
                    }
                }
            }
            LabeledContent("Connected as", value: hostName)
            LabeledContent("Firmware", value: model.firmwareRevision)
            if let interval = model.status?.bluetoothInterval {
                LabeledContent("Bluetooth Interval") {
                    Text(Measurement(value: interval / .milliseconds(1), unit: UnitDuration.milliseconds),
                         format: .measurement(width: .abbreviated, numberFormatStyle: .number.precision(.fractionLength(0...2))))
                }
                LabeledContent("Trackpad Reports") {
                    if let rate = model.trackpadRate {
                        Text("\(rate, format: .number.precision(.fractionLength(0))) per second").monospacedDigit()
                    } else {
                        Text("Idle")
                    }
                }
            }
        } header: {
            Text("Keyboard")
        } footer: {
            if model.isDemo {
                Text("This is a demo keyboard. Nothing is sent over Bluetooth.")
            }
        }
    }

    private func batterySymbol(_ level: Int) -> String {
        switch level {
        case ..<13: "battery.0percent"
        case ..<38: "battery.25percent"
        case ..<63: "battery.50percent"
        case ..<88: "battery.75percent"
        default: "battery.100percent"
        }
    }

    private var hostName: String {
        switch model.status?.host {
        case .windows: "Windows"
        case .android: "Android"
        case .iPad: "iPad"
        case .mac: "Mac"
        case .iPhone: "iPhone"
        case .chromeOS: "ChromeOS"
        case nil: String(localized: "Unknown")
        }
    }
}

private struct ChannelSection: View {
    @Environment(KeyboardModel.self) private var model
    @State private var target: Int?

    private static let shortcuts = ["Fn + 1", "Fn + 2", "Fn + Q"]

    var body: some View {
        let current = model.status?.channel
        let channel3IsOn = model.live.flags.contains(.channel3)
        Section {
            ForEach(0..<3) { channel in
                Button {
                    if channel != current { target = channel }
                } label: {
                    LabeledContent {
                        if channel == current {
                            SelectionCheckmark()
                        } else {
                            Text(Self.shortcuts[channel])
                        }
                    } label: {
                        Text("Channel \(channel + 1)")
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .disabled((channel == 2 && !channel3IsOn) || model.activity != nil)
                .accessibilityAddTraits(channel == current ? .isSelected : [])
            }
        } header: {
            Text("Channel")
        } footer: {
            Text("Each channel remembers one paired device. You can also switch channels or check battery with Siri and in Shortcuts.")
        }
        .alert("Switch Channel?", isPresented: Binding(isPresenting: $target), presenting: target) { channel in
            Button("Switch") { Task { await model.switchChannel(to: channel) } }
            Button("Cancel", role: .cancel) {}
        } message: { channel in
            Text("The keyboard will leave this device and connect to the one on channel \(channel + 1). Changes you haven’t sent will be lost. Press \(current.map { Self.shortcuts[$0] } ?? "Fn + 1") on the keyboard to come back.")
        }
    }
}

private struct KeyOptionsSection: View {
    @Environment(KeyboardModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Section("Keys") {
            Toggle(isOn: $model.draft.flags[.swapOptionCommand]) {
                Text("Swap Option and Command")
                Text("Matches Apple’s key order on iPhone, iPad and Mac.")
            }
            Toggle(isOn: $model.draft.flags[.channel3]) {
                Text("Channel 3")
                Text("Adds a third paired device on Fn + Q.")
            }
        }
    }
}

private struct BackupSection: View {
    @Environment(KeyboardModel.self) private var model
    @State private var backupToRestore: SettingsBackup?

    var body: some View {
        Section {
            Button("Back Up Settings") { model.backUpSettings() }
            ForEach(model.backups) { backup in
                Button { backupToRestore = backup } label: {
                    LabeledContent {
                        Text(backup.date, format: .dateTime.day().month().hour().minute())
                    } label: {
                        switch backup.kind {
                        case .manual: Text("Restore Backup")
                        case .beforeUpdate: Text("Restore from Before Update")
                        }
                    }
                }
            }
        } header: {
            Text("Backup")
        } footer: {
            if model.isDemo {
                Text("Backups aren’t available in the demo.")
            } else if model.activity == .restoring {
                Text("Restoring…")
            } else {
                Text("Keeps a copy of the settings on the keyboard now, on this device. A new backup replaces the last one.")
            }
        }
        .disabled(model.isDemo || model.activity != nil)
        .alert("Restore Settings?", isPresented: Binding(isPresenting: $backupToRestore), presenting: backupToRestore) { backup in
            Button("Restore") { Task { await model.restore(backup) } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("This replaces all settings on the keyboard and saves them. Pairings are kept.")
        }
    }
}

private struct MaintenanceSection: View {
    @Environment(KeyboardModel.self) private var model
    @State private var confirmsReset = false
    @State private var confirmsRollback = false

    var body: some View {
        Section {
            Button {
                model.prepareFirmwareSheet()
            } label: {
                Label("Firmware Update & Pre-Flight Test…", systemImage: "cpu")
            }
            Button("Reset Settings", role: .destructive) { confirmsReset = true }
                .alert("Reset Settings?", isPresented: $confirmsReset) {
                    Button("Reset", role: .destructive) { Task { await model.resetToDefaults() } }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("All gestures, Touch Bar zones and options on the keyboard go back to the firmware defaults. Pairings are kept.")
                }
            Button("Return to Stock Firmware", role: .destructive) { confirmsRollback = true }
                .alert("Return to Stock Firmware?", isPresented: $confirmsRollback) {
                    Button("Restart into Stock", role: .destructive) { Task { await model.rollBackToStock() } }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("The keyboard restarts into its stock firmware bank (K31_DEUK_02). You can reinstall K31_MOD_11 at any time directly from K31 Studio.")
                }
        } header: {
            Text("Firmware & Maintenance")
        } footer: {
            switch model.activity {
            case .resetting: Text("Resetting…")
            case .rollingBack: Text("Restarting the keyboard and checking its firmware. This can take 20 seconds.")
            case .switchingChannel: Text("Switching channel…")
            default: EmptyView()
            }
        }
        .disabled(model.activity != nil)
    }
}
