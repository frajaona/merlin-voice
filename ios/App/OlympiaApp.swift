import OlympiaCore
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
                #if os(macOS)
                .frame(minWidth: 440, minHeight: 620)
                #endif
                .task {
                    #if DEBUG
                    model.applyTestHooks()
                    #if os(macOS)
                    MacSnapshot.schedule()
                    #endif
                    #endif
                    model.workshop.setVisible(scenePhase == .active)
                    model.connectOnLaunch()
                }
                .onChange(of: scenePhase) { _, phase in
                    model.workshop.setVisible(phase == .active)
                }
        }
        #if os(macOS)
        .defaultSize(width: 1180, height: 780)
        .commands { MacCommands(model: model) }
        #endif
    }
}

#if os(macOS)
/// The Mac's menu bar: Réglages… (⌘,), the orb's animation (⌘1 to ⌘5), and
/// in debug builds a way to look at any state without a server.
struct MacCommands: Commands {
    let model: DialogueModel

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button("Réglages…") { model.showSettings = true }
                .keyboardShortcut(",", modifiers: .command)
        }
        // One window, one session.
        CommandGroup(replacing: .newItem) {}
        CommandMenu("Boule") {
            let settings = model.settings
            ForEach(Array(OrbStyle.allCases.enumerated()), id: \.element) { index, style in
                Toggle(style.title, isOn: Binding(
                    get: { settings.orbStyle == style },
                    set: { if $0 { settings.orbStyle = style } }))
                    .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
            }
            Divider()
            Picker("Couleurs (rubans, bulle)", selection: Binding(
                get: { settings.orbPalette }, set: { settings.orbPalette = $0 })
            ) {
                Text("Sphère").tag(OrbPalette.sphere)
                Text("Olympia").tag(OrbPalette.olympia)
            }
            Toggle("Grande sphère (rubans)", isOn: Binding(
                get: { settings.orbLarge }, set: { settings.orbLarge = $0 }))
        }
        #if DEBUG
        CommandMenu("Aperçu") {
            Button("Retour au réel") { model.clearPreview() }
                .keyboardShortcut("0", modifiers: [.command, .option])
            Divider()
            ForEach(Array(Self.states.enumerated()), id: \.offset) { index, state in
                Button(state.title) {
                    model.applyPreviewHooks(["OLYMPIA_TEST_STATE": state.state.rawValue, "OLYMPIA_TEST_AMPLITUDE": "0.8"])
                }
                .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: [.command, .option])
            }
            Divider()
            Button("Atelier : construction") { model.applyPreviewHooks(["OLYMPIA_TEST_WORKSHOP": "building"]) }
            Button("Atelier : outil prêt") { model.applyPreviewHooks(["OLYMPIA_TEST_WORKSHOP": "ready"]) }
            Button("Atelier : rien") { model.workshop.unfreeze() }
        }
        #endif
    }

    #if DEBUG
    private static let states: [(state: OrbState, title: String)] = [
        (.offline, "Hors ligne"), (.opening, "Ouverture"), (.idle, "Veille"), (.listening, "Écoute"),
        (.thinking, "Réflexion"), (.speaking, "Parole"), (.privacy, "Mode privé"), (.error, "Erreur"),
    ]
    #endif
}
#endif

#if os(macOS) && DEBUG
/// `OLYMPIA_TEST_SNAPSHOT=/path/to.png` writes a picture of the window a few
/// seconds after launch (`OLYMPIA_TEST_SNAPSHOT_AFTER`, 6 by default), to
/// look at the Mac app from a script. The Mac has no Device MCP.
enum MacSnapshot {
    @MainActor
    static func schedule(_ environment: [String: String] = ProcessInfo.processInfo.environment) {
        guard let path = environment["OLYMPIA_TEST_SNAPSHOT"] else { return }
        let delay = environment["OLYMPIA_TEST_SNAPSHOT_AFTER"].flatMap(Double.init) ?? 6
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(delay))
            // The main window, then any sheet over it (`to-2.png`, …).
            let windows = NSApp.windows.filter { $0.isVisible && $0.contentView != nil }
                .sorted { !$0.isSheet && $1.isSheet }
            for (index, window) in windows.enumerated() {
                guard let view = window.contentView,
                      let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
                view.cacheDisplay(in: view.bounds, to: bitmap)
                let name = index == 0 ? path : path.replacingOccurrences(of: ".png", with: "-\(index + 1).png")
                try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: name))
            }
        }
    }
}
#endif
