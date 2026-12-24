import SwiftUI

@main
struct OlympiaApp: App {
    @State private var model = DialogueModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            MainScreen()
                .environment(model)
                .preferredColorScheme(.dark)
                .task {
                    #if DEBUG
                    model.applyTestHooks()
                    #endif
                    model.workshop.setVisible(scenePhase == .active)
                    model.connectOnLaunch()
                }
                .onChange(of: scenePhase) { _, phase in
                    model.workshop.setVisible(phase == .active)
                }
        }
    }
}
