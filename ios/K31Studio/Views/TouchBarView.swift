import SwiftUI

struct TouchBarView: View {
    @Environment(KeyboardModel.self) private var model
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var selection: ConfigurableInput?

    var body: some View {
        NavigationStack {
            PaneLayout {
                TouchBarList(selection: $selection, showsDisclosure: false)
            } trailing: {
                ActionPicker(input: selection ?? .touchBar(.esc), showsHeading: true)
                    .id(selection)
                    .alignedWithLeadingPane()
                    .pendingChangesBar()
            } compact: {
                TouchBarList(selection: $selection, showsDisclosure: true)
                    .pendingChangesBar()
                    .navigationDestination(item: $selection) { target in
                        ActionPicker(input: target, showsHeading: false)
                            .pendingChangesBar()
                            .navigationTitle(target.title)
                            .navigationBarTitleDisplayMode(.inline)
                    }
            }
            .tabTitle("Touch Bar")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    DetectorToolbarButton()
                }
            }
            .background(Color(.systemGroupedBackground), ignoresSafeAreaEdges: .all)
        }
        .sensoryFeedback(.selection, trigger: model.detectedEventCount)
        .onChange(of: horizontalSizeClass, initial: true) { _, sizeClass in
            if sizeClass == .regular, selection == nil { selection = .touchBar(.esc) }
        }
        .onChange(of: model.detectedEventCount) { _, _ in
            if case .touchBar = model.detectedInput {
                selection = model.detectedInput
            }
        }
    }
}

private struct TouchBarList: View {
    @Environment(KeyboardModel.self) private var model
    @Binding var selection: ConfigurableInput?
    let showsDisclosure: Bool

    var body: some View {
        @Bindable var model = model
        List(selection: $selection) {
            LiveDetectorSection()
            Section {
                Toggle("iPhone Touch Bar", isOn: $model.draft.flags[.iPhoneTouchBar])
                    .selectionDisabled()
            } footer: {
                Text("Remaps the 13 capacitive Esc and F1–F12 zones printed across the top edge of the trackpad when connected to iPhone or iPhone Duo.")
            }

            Section("Printed Trackpad Strip") {
                TouchBarStripPreview(selection: $selection)
                    .listRowInsets(EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12))
                    .selectionDisabled()
            }

            Section("Capacitive Zones (Esc – F12)") {
                ForEach(TouchBarZone.allCases) { zone in
                    let target = ConfigurableInput.touchBar(zone)
                    InputRow(
                        input: target,
                        actionName: ActionCatalog.name(for: model.draft[zone]),
                        keyBadge: zone.keyLabel,
                        isRecentlyDetected: model.isDetectingGesture && model.detectedInput == target,
                        showsDisclosure: showsDisclosure
                    )
                    .tag(target)
                }
            }

            Section {
                Button("Use Default Touch Bar Strip") {
                    model.draft.resetTouchBarToDefaults()
                }
                .disabled(model.draft.iPhoneTouchBarActions == KeyboardConfig.defaultIPhoneTouchBarActions)
                .selectionDisabled()
            }
        }
        .listStyle(.insetGrouped)
    }
}

private struct TouchBarStripPreview: View {
    @Environment(KeyboardModel.self) private var model
    @Binding var selection: ConfigurableInput?

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(TouchBarZone.allCases) { zone in
                    let target = ConfigurableInput.touchBar(zone)
                    let action = model.draft[zone]
                    let isSelected = selection == target
                    let isDetected = model.isDetectingGesture && model.detectedInput == target
                    Button {
                        selection = target
                    } label: {
                        VStack(spacing: 4) {
                            Text(verbatim: zone.keyLabel)
                                .font(.caption.weight(.bold).monospaced())
                                .foregroundStyle(isSelected ? Color.white : Color.primary)
                            Image(systemName: ActionCatalog.symbol(for: action))
                                .font(.caption2)
                                .foregroundStyle(isSelected ? Color.white.opacity(0.9) : Color.accentColor)
                            Text(ActionCatalog.shortName(for: action))
                                .font(.caption2)
                                .lineLimit(1)
                                .foregroundStyle(isSelected ? Color.white.opacity(0.9) : Color.secondary)
                        }
                        .frame(minWidth: 54, minHeight: 54)
                        .padding(.horizontal, 4)
                        .background(
                            RoundedRectangle(cornerRadius: 10)
                                .fill(isSelected ? Color.accentColor : Color(.secondarySystemGroupedBackground))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10)
                                .strokeBorder(isDetected ? Color.orange : Color.primary.opacity(0.12), lineWidth: isDetected ? 2 : 1)
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(zone.keyLabel), \(ActionCatalog.name(for: action))")
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
            .padding(.vertical, 2)
        }
    }
}
