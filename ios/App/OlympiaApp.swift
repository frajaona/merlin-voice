import SwiftUI

@main
struct OlympiaApp: App {
    @State private var model = DialogueModel()

    var body: some Scene {
        WindowGroup {
            MainScreen()
                .environment(model)
                .preferredColorScheme(.dark)
                .task {
                    #if DEBUG
                    model.applyTestHooks()
                    #endif
                }
        }
    }
}
