import SwiftUI

struct GesturesView: View {
    @Environment(KeyboardModel.self) private var model
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    /// Shared by both layouts, so folding or unfolding keeps the gesture or pinch being edited.
    @State private var selection: ConfigurableInput?

    var body: some View {
        NavigationStack {
            PaneLayout {
                GestureList(selection: $selection, showsDisclosure: false)
            } trailing: {
                ActionPicker(input: selection ?? .gesture(.swipeUp), showsHeading: true)
                    .id(selection)
                    .alignedWithLeadingPane()
                    .pendingChangesBar()
            } compact: {
                GestureList(selection: $selection, showsDisclosure: true)
                    .pendingChangesBar()
                    .navigationDestination(item: $selection) { target in
                        ActionPicker(input: target, showsHeading: false)
                            .pendingChangesBar()
                            .navigationTitle(target.title)
                            .navigationBarTitleDisplayMode(.inline)
                    }
            }
            .tabTitle("Gestures")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    DetectorToolbarButton()
                }
            }
            .background(Color(.systemGroupedBackground), ignoresSafeAreaEdges: .all)
        }
        .sensoryFeedback(.selection, trigger: model.detectedEventCount)
        .onChange(of: horizontalSizeClass, initial: true) { _, sizeClass in
            if sizeClass == .regular, selection == nil { selection = .gesture(.swipeUp) }
        }
        .onChange(of: model.detectedEventCount) { _, _ in
            guard let detected = model.detectedInput else { return }
            switch detected {
            case .gesture, .pinch:
                selection = detected
            case .touchBar:
                break
            }
        }
    }
}

struct DetectorToolbarButton: View {
    @Environment(KeyboardModel.self) private var model

    var body: some View {
        Button {
            model.isDetectingGesture.toggle()
            if !model.isDetectingGesture { model.clearDetectedInput() }
        } label: {
            Label(
                model.isDetectingGesture ? "Stop Detecting" : "Detect",
                systemImage: model.isDetectingGesture ? "dot.radiowaves.left.and.right" : "hand.point.up.braille"
            )
        }
        .tint(model.isDetectingGesture ? .orange : nil)
    }
}

struct LiveDetectorSection: View {
    @Environment(KeyboardModel.self) private var model

    var body: some View {
        if model.isDetectingGesture {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 10) {
                        Image(systemName: "waveform.path.ecg")
                            .foregroundStyle(.orange)
                            .accessibilityHidden(true)
                        Text("Live Gesture Detector Active")
                            .font(.subheadline.weight(.semibold))
                        Spacer()
                        if let gid = model.status?.lastGestureID, gid != 0 {
                            Text(String(format: "0x%02X", gid))
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                        }
                    }
                    if let detected = model.detectedInput {
                        Label {
                            Text("Detected: \(Text(detected.title).fontWeight(.semibold))")
                        } icon: {
                            Image(systemName: detected.symbol)
                                .foregroundStyle(.tint)
                        }
                        .font(.subheadline)
                    } else {
                        Text("Swipe, tap, pinch, or touch Esc–F12 on your K31 trackpad to highlight its slot automatically.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    if model.isDemo {
                        Menu("Simulate Trackpad Input") {
                            Button("3-Finger Swipe Left") { model.simulateDetectedInput(.gesture(.swipeLeft)) }
                            Button("3-Finger Swipe Up") { model.simulateDetectedInput(.gesture(.swipeUp)) }
                            Button("3-Finger Tap") { model.simulateDetectedInput(.gesture(.tap)) }
                            Divider()
                            Button("2-Finger Pinch Out (Zoom In)") { model.simulateDetectedInput(.pinch(.pinchOut)) }
                            Button("2-Finger Pinch In (Zoom Out)") { model.simulateDetectedInput(.pinch(.pinchIn)) }
                            Divider()
                            Button("Touch Bar F2 (App Switcher)") { model.simulateDetectedInput(.touchBar(.f2)) }
                            Button("Touch Bar F8 (Play/Pause)") { model.simulateDetectedInput(.touchBar(.f8)) }
                        }
                        .font(.footnote.weight(.medium))
                    }
                }
                .padding(.vertical, 4)
            }
            .selectionDisabled()
        }
    }
}

private struct GestureList: View {
    @Environment(KeyboardModel.self) private var model
    @Binding var selection: ConfigurableInput?
    let showsDisclosure: Bool

    var body: some View {
        @Bindable var model = model
        let profile = model.profile
        List(selection: $selection) {
            LiveDetectorSection()
            Section {
                Picker("Used with", selection: $model.profile) {
                    Text("iPhone").tag(GestureProfile.iPhone)
                    Text("Mac").tag(GestureProfile.mac)
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
                .selectionDisabled()
            }
            Section {
                Toggle("Custom Gestures", isOn: $model.draft.flags[profile == .mac ? .macGestures : .iPhoneGestures])
                    .selectionDisabled()
            }
            InputSection(
                title: "Two-Finger Pinch to Zoom",
                footer: "Replaces the keyboard’s non-working keypad zoom with standard ⌘= / ⌘- zoom steps, or customize to Screen Zoom (⌥⌘= / ⌥⌘-).",
                inputs: PinchDirection.allCases.map(ConfigurableInput.pinch),
                showsDisclosure: showsDisclosure
            )
            InputSection(
                title: "Three Fingers",
                inputs: GestureSlot.primary.map(ConfigurableInput.gesture),
                showsDisclosure: showsDisclosure
            )
            InputSection(
                title: "Alternate Signals",
                footer: "The trackpad sometimes reports the same movement this way. Set these to match the gestures above.",
                inputs: GestureSlot.alternate.map(ConfigurableInput.gesture),
                showsDisclosure: showsDisclosure
            )
        }
        .listStyle(.insetGrouped)
    }
}

private struct InputSection: View {
    @Environment(KeyboardModel.self) private var model
    let title: LocalizedStringKey
    var footer: LocalizedStringKey?
    let inputs: [ConfigurableInput]
    let showsDisclosure: Bool

    var body: some View {
        Section {
            ForEach(inputs) { input in
                InputRow(
                    input: input,
                    actionName: ActionCatalog.name(for: model.draft[model.profile, input]),
                    isRecentlyDetected: model.isDetectingGesture && model.detectedInput == input,
                    showsDisclosure: showsDisclosure
                )
                .tag(input)
            }
        } header: {
            Text(title)
        } footer: {
            if let footer { Text(footer) }
        }
    }
}

struct InputRow: View {
    let input: ConfigurableInput
    let actionName: String
    var keyBadge: String?
    var isRecentlyDetected = false
    let showsDisclosure: Bool

    var body: some View {
        HStack {
            Label {
                HStack(spacing: 6) {
                    Text(input.title)
                    if isRecentlyDetected {
                        Image(systemName: "bolt.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .accessibilityLabel("Detected")
                    }
                }
                Text(actionName)
            } icon: {
                if let keyBadge {
                    Text(verbatim: keyBadge)
                        .font(.caption.weight(.bold).monospaced())
                        .foregroundStyle(.tint)
                } else {
                    Image(systemName: input.symbol)
                }
            }
            Spacer(minLength: 8)
            if showsDisclosure {
                Image(systemName: "chevron.forward")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}

extension GestureSlot {
    var title: LocalizedStringKey {
        switch self {
        case .swipeUp, .altSwipeUp: "Swipe Up"
        case .swipeDown, .altSwipeDown: "Swipe Down"
        case .swipeLeft, .altSwipeLeft: "Swipe Left"
        case .swipeRight, .altSwipeRight: "Swipe Right"
        case .tap, .tapA: "Tap"
        case .legacy, .spare: "Unused"
        }
    }

    var symbol: String {
        switch self {
        case .swipeUp, .altSwipeUp: "arrow.up"
        case .swipeDown, .altSwipeDown: "arrow.down"
        case .swipeLeft, .altSwipeLeft: "arrow.left"
        case .swipeRight, .altSwipeRight: "arrow.right"
        case .tap, .tapA: "hand.tap"
        case .legacy, .spare: "questionmark"
        }
    }
}
