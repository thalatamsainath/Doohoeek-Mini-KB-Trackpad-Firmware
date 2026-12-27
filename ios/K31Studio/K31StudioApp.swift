import SwiftUI

@main
struct K31StudioApp: App {
    @State private var model = KeyboardModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
        }
    }
}
