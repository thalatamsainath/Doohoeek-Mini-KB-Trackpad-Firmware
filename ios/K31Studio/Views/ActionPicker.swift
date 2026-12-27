import SwiftUI

struct ActionPicker: View {
    @Environment(KeyboardModel.self) private var model
    let input: ConfigurableInput
    /// Names the gesture or Touch Bar key in the list when no navigation title does.
    let showsHeading: Bool

    init(input: ConfigurableInput, showsHeading: Bool) {
        self.input = input
        self.showsHeading = showsHeading
    }

    init(slot: GestureSlot, showsHeading: Bool) {
        self.input = .gesture(slot)
        self.showsHeading = showsHeading
    }

    private var effectiveProfile: GestureProfile {
        if case .touchBar = input { return .iPhone }
        return model.profile
    }

    var body: some View {
        @Bindable var model = model
        let profile = effectiveProfile
        let selected = model.draft[profile, input]
        let defaultAction = KeyboardConfig()[profile, input]
        List {
            Section {
                ActionRow(preset: ActionCatalog.off, isSelected: selected == .disabled) { choose(.disabled) }
            } header: {
                if showsHeading { Text(input.title) }
            }
            ForEach(ActionCatalog.groups(for: profile)) { group in
                Section {
                    ForEach(group.presets) { preset in
                        ActionRow(preset: preset, isSelected: preset.action == selected) { choose(preset.action) }
                    }
                } header: {
                    Text(group.title)
                } footer: {
                    if let footer = group.footer { Text(footer) }
                }
            }
            CustomShortcutSection(action: Binding(
                get: { model.draft[profile, input] },
                set: { model.draft[profile, input] = $0 }
            ))
            Section {
                Button("Use Default Action") { choose(defaultAction) }
                    .disabled(selected == defaultAction)
            }
        }
        .listStyle(.insetGrouped)
    }

    private func choose(_ action: GestureAction) {
        model.draft[effectiveProfile, input] = action
    }
}

extension PinchDirection {
    var title: LocalizedStringKey {
        switch self {
        case .pinchOut: "Pinch Out (Zoom In)"
        case .pinchIn: "Pinch In (Zoom Out)"
        }
    }

    var symbol: String {
        switch self {
        case .pinchOut: "arrow.up.left.and.arrow.down.right"
        case .pinchIn: "arrow.down.right.and.arrow.up.left"
        }
    }
}

extension TouchBarZone {
    var title: LocalizedStringKey {
        switch self {
        case .esc: "Esc Touch Zone"
        case .f1: "F1 Touch Zone"
        case .f2: "F2 Touch Zone"
        case .f3: "F3 Touch Zone"
        case .f4: "F4 Touch Zone"
        case .f5: "F5 Touch Zone"
        case .f6: "F6 Touch Zone"
        case .f7: "F7 Touch Zone"
        case .f8: "F8 Touch Zone"
        case .f9: "F9 Touch Zone"
        case .f10: "F10 Touch Zone"
        case .f11: "F11 Touch Zone"
        case .f12: "F12 Touch Zone"
        }
    }

    var symbol: String {
        switch self {
        case .esc: "escape"
        default: "rectangle.topthird.inset.filled"
        }
    }
}

extension ConfigurableInput {
    var title: LocalizedStringKey {
        switch self {
        case .gesture(let slot): slot.title
        case .pinch(let dir): dir.title
        case .touchBar(let zone): zone.title
        }
    }

    var symbol: String {
        switch self {
        case .gesture(let slot): slot.symbol
        case .pinch(let dir): dir.symbol
        case .touchBar(let zone): zone.symbol
        }
    }
}

/// Marks the chosen row in every list of options. The row itself carries the selected trait.
struct SelectionCheckmark: View {
    var body: some View {
        Image(systemName: "checkmark")
            .fontWeight(.semibold)
            .foregroundStyle(.tint)
            .accessibilityHidden(true)
    }
}

private struct ActionRow: View {
    let preset: ActionPreset
    let isSelected: Bool
    let choose: () -> Void

    var body: some View {
        Button(action: choose) {
            HStack {
                Label {
                    Text(preset.name)
                    if preset.action.isShortcut, preset.action != .disabled {
                        Text(HIDKey.shortcutText(for: preset.action))
                    }
                } icon: {
                    Image(systemName: preset.symbol)
                }
                Spacer()
                if isSelected {
                    SelectionCheckmark()
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct CustomShortcutSection: View {
    @Binding var action: GestureAction

    var body: some View {
        let shortcut = action.isShortcut ? action : .disabled
        Section {
            HStack {
                ForEach(ShortcutModifier.all) { modifier in
                    Toggle(isOn: Binding(
                        get: { shortcut.modifier & modifier.mask != 0 },
                        set: { isOn in
                            let bits = isOn ? shortcut.modifier | modifier.mask : shortcut.modifier & ~modifier.mask
                            action = GestureAction(bits, shortcut.key)
                        }
                    )) {
                        Text(verbatim: modifier.symbol)
                            .frame(maxWidth: .infinity, minHeight: 28)
                    }
                    .toggleStyle(.button)
                    .buttonStyle(.bordered)
                    .accessibilityLabel(Text(modifier.name))
                }
            }
            Picker("Key", selection: Binding(
                get: { shortcut.key },
                set: { action = GestureAction(shortcut.modifier, $0) }
            )) {
                Text("None").tag(UInt8(0))
                ForEach(HIDKey.all) { Text(verbatim: $0.label).tag($0.usage) }
                if shortcut.key != 0, !HIDKey.all.contains(where: { $0.usage == shortcut.key }) {
                    Text(verbatim: HIDKey.label(for: shortcut.key)).tag(shortcut.key)
                }
            }
        } header: {
            Text("Custom Shortcut")
        } footer: {
            if action.isShortcut, action != .disabled {
                Text("Sends \(HIDKey.shortcutText(for: action))")
            }
        }
    }
}
