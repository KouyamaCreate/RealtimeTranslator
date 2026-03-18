import SwiftUI

@main
struct RealtimeTranslatorApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            MainView(model: model)
                .frame(minWidth: 1180, minHeight: 820)
        }
        .windowResizability(.contentMinSize)
        .defaultSize(width: 1320, height: 880)
    }
}
