import OlympiaCore
import SwiftUI

@main
struct OlympiaApp: App {
    #if os(macOS)
    // The Mac app is a floating ball first (MacWidget.swift): the shell owns
    // the model, so the ball and the menu-bar dot work without the window.
    @NSApplicationDelegateAdaptor(MacShell.self) private var shell
    private let model = MacShell.model
    #else
    @State private var model = DialogueModel()
    #endif
    @Environment(\.scenePhase) private var scenePhase

    init() {
        // A write to a connection the other side closed (WebRTC opening a
        // session) must fail with an error, not kill the app.
        signal(SIGPIPE, SIG_IGN)
    }

    var body: some Scene {
        #if os(macOS)
        macScenes
        #else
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
                .modifier(CaptureWatch(model: model))
        }
        #endif
    }

    #if os(macOS)
    /// The window (not shown at launch while the ball is on), and the dot
    /// in the menu bar that goes with the ball.
    @SceneBuilder
    private var macScenes: some Scene {
        WindowGroup(id: MacShell.windowID) {
            MainScreen()
                .environment(model)
                .preferredColorScheme(.dark)
                .frame(minWidth: 440, minHeight: 620)
                .background(WindowOpener())
        }
        .defaultSize(width: 1180, height: 780)
        .defaultLaunchBehavior(model.settings.widgetOn ? .suppressed : .presented)
        .restorationBehavior(.disabled)
        .commands { MacCommands(model: model) }

        MenuBarExtra(isInserted: Binding(get: { model.settings.widgetOn }, set: { model.settings.widgetOn = $0 })) {
            BallMenu()
                .environment(model)
        } label: {
            Image(nsImage: BallDot.image(model.orb, style: model.settings.menuBarIcon, palette: model.settings.orbPalette))
                .accessibilityLabel("Olympia, \(model.orb.word)")
        }
    }
    #endif
}

#if os(iOS)
/// Tells the model when the screen starts or stops being mirrored or
/// recorded: a mirror silences the microphone (`screenCaptureChanged`).
private struct CaptureWatch: ViewModifier {
    let model: DialogueModel
    @Environment(\.isSceneCaptured) private var isSceneCaptured

    func body(content: Content) -> some View {
        content.onChange(of: isSceneCaptured) { _, captured in
            model.screenCaptureChanged(captured)
        }
    }
}
#endif

#if os(macOS)
/// The window's menus: Réglages… (⌘,), the orb's animation (⌘1 to ⌘6), and
/// in debug builds a way to look at any state without a server.
struct MacCommands: Commands {
    let model: DialogueModel

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button("Réglages…") { model.showSettings = true }
                .keyboardShortcut(",", modifiers: .command)
            CommandOpener()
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
            Divider()
            Toggle("Boule flottante sur le bureau", isOn: Binding(
                get: { settings.widgetOn }, set: { settings.widgetOn = $0 }))
            Picker("Cadre de la boule flottante", selection: Binding(
                get: { settings.ballFrame }, set: { settings.ballFrame = $0 })
            ) {
                ForEach(BallFrame.allCases) { Text($0.title).tag($0) }
            }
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
    static let states: [(state: OrbState, title: String)] = [
        (.offline, "Hors ligne"), (.opening, "Ouverture"), (.idle, "Veille"), (.listening, "Écoute"),
        (.thinking, "Réflexion"), (.speaking, "Parole"), (.privacy, "Mode privé"), (.error, "Erreur"),
    ]
    #endif
}
#endif
