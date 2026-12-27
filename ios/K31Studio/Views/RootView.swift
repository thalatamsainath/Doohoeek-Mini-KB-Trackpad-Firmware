import SwiftUI

struct RootView: View {
    @Environment(KeyboardModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        @Bindable var model = model
        Group {
            if model.phase == .connected {
                MainTabs()
            } else {
                ConnectView()
            }
        }
        .task(id: PollKey(
            phase: model.phase,
            isActive: scenePhase == .active,
            isDetecting: model.isDetectingGesture
        )) {
            if scenePhase == .active { await model.pollStatus() }
        }
        .sheet(isPresented: $model.showsFirmwareSheet) {
            FirmwareUpdateSheet()
        }
        // While the update sheet is open it shows the alert itself; presenting it from here
        // would close the sheet.
        .keyboardProblemAlert(isActive: !model.showsFirmwareSheet)
    }

    private struct PollKey: Equatable {
        let phase: KeyboardModel.Phase
        let isActive: Bool
        let isDetecting: Bool
    }
}

private struct MainTabs: View {
    var body: some View {
        TabView {
            Tab("Keyboard & Trackpad", systemImage: "keyboard") { KeyboardView() }
            Tab("Gestures", systemImage: "hand.draw") { GesturesView() }
            Tab("Touch Bar", systemImage: "rectangle.topthird.inset.filled") { TouchBarView() }
        }
    }
}

private struct KeyboardProblemAlert: ViewModifier {
    @Environment(KeyboardModel.self) private var model
    let isActive: Bool

    func body(content: Content) -> some View {
        content.alert(
            "Keyboard Problem",
            isPresented: Binding(
                get: { isActive && model.errorMessage != nil },
                set: { if !$0, isActive { model.errorMessage = nil } }
            ),
            presenting: model.errorMessage
        ) { _ in
            Button("OK", role: .cancel) {}
        } message: { message in
            Text(message)
        }
    }
}

extension View {
    func keyboardProblemAlert(isActive: Bool = true) -> some View {
        modifier(KeyboardProblemAlert(isActive: isActive))
    }

    /// Titles a tab's top-level screen, so every tab uses the same title style.
    func tabTitle(_ title: LocalizedStringKey) -> some View {
        navigationTitle(title).modifier(TabTitleStyle())
    }
}

private struct TabTitleStyle: ViewModifier {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    func body(content: Content) -> some View {
        let isTooWide = horizontalSizeClass == .compact && dynamicTypeSize > .xLarge
        content.toolbarTitleDisplayMode(isTooWide ? .inline : .automatic)
    }
}

extension Binding where Value == Bool {
    /// True while the optional has a value; setting false clears it.
    init<Wrapped: Sendable>(isPresenting item: Binding<Wrapped?>) {
        self.init(
            get: { item.wrappedValue != nil },
            set: { if !$0 { item.wrappedValue = nil } }
        )
    }
}
