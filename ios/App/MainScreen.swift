import OlympiaCore
import SwiftUI

/// Black background, nothing boxed: dark rounded shapes, soft glows, the
/// system font. The orb is the centre of the screen and its main button.
struct MainScreen: View {
    @Environment(DialogueModel.self) private var model
    @FocusState private var typing: Bool

    var body: some View {
        @Bindable var model = model
        @Bindable var workshop = model.workshop
        GeometryReader { proxy in
            Group {
                if proxy.size.width >= 700 {
                    wide(proxy.size)
                } else {
                    compact(proxy.size)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color.black.ignoresSafeArea())
        .sheet(isPresented: $model.showSettings, onDismiss: model.settingsClosed) {
            SettingsSheet()
        }
        .sheet(isPresented: $workshop.showSheet) {
            WorkshopSheet()
        }
        .alert("Certificat du serveur inconnu", isPresented: Binding(
            get: { model.certificateToApprove != nil },
            set: { if !$0 { model.certificateToApprove = nil } })
        ) {
            Button("Faire confiance") { model.approveCertificate() }
            Button("Annuler", role: .cancel) {}
        } message: {
            Text("""
            Empreinte SHA-256 présentée :
            \(model.certificateToApprove ?? "")

            Compare-la sur le Mac avant d'accepter :
            openssl x509 -in cert.pem -noout -fingerprint -sha256
            """)
        }
    }

    // MARK: iPad and other wide windows

    private func wide(_ size: CGSize) -> some View {
        let panelWidth: CGFloat = min(420, size.width * 0.36)
        let panelOpen = model.settings.panelOpen
        let stageWidth = size.width - (panelOpen ? panelWidth : 0)
        // Big and centred: up to 520 points, at most 39 % of the height.
        let orbSide = max(180, min(520, size.height * 0.39, stageWidth * 0.62))

        return HStack(spacing: 0) {
            ZStack {
                VStack(spacing: 22) {
                    orbButton(side: orbSide)
                    OrbCaption()
                        .frame(height: 24)
                }
                // Hung under the caption without moving the orb when it
                // comes and goes.
                .overlay(alignment: .bottom) {
                    WorkshopChip()
                        .frame(width: max(120, stageWidth - 48))
                        .alignmentGuide(.bottom) { $0[.top] - 14 }
                }
                .animation(.easeInOut(duration: 0.3), value: model.workshop.state?.open.isEmpty ?? true)
                VStack(alignment: .leading, spacing: 10) {
                    Spacer()
                    ButtonRow()
                    StatusLine()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(24)

                VStack {
                    HStack {
                        Spacer()
                        RoundButton(symbol: panelOpen ? "sidebar.right" : "text.bubble",
                                    label: panelOpen ? "Replier la conversation" : "Ouvrir la conversation") {
                            withAnimation(.snappy) { model.settings.panelOpen.toggle() }
                        }
                    }
                    Spacer()
                }
                .padding(24)
            }
            .frame(width: stageWidth)

            if panelOpen {
                ConversationPanel(typing: $typing)
                    .frame(width: panelWidth)
                    .background(Color(white: 0.045))
                    .overlay(alignment: .leading) {
                        Rectangle().fill(Color.white.opacity(0.08)).frame(width: 1)
                    }
                    .transition(.move(edge: .trailing))
            }
        }
    }

    // MARK: iPhone, and iPad sharing its screen

    private func compact(_ size: CGSize) -> some View {
        // Keyboard open: the big orb gives its room to the thread.
        let orbSide: CGFloat = typing ? 84 : min(270, size.width * 0.66, size.height * 0.33)

        return VStack(spacing: 0) {
            VStack(spacing: typing ? 6 : 14) {
                orbButton(side: orbSide)
                OrbCaption()
                    .frame(height: 22)
                if !typing {
                    WorkshopChip()
                        .padding(.horizontal, 20)
                    ButtonRow()
                    StatusLine()
                }
            }
            .padding(.top, typing ? 4 : 18)
            .padding(.bottom, 10)
            .animation(.snappy, value: typing)

            ConversationPanel(typing: $typing, showsTitle: false)
        }
        .frame(maxWidth: 560)
    }

    private func orbButton(side: CGFloat) -> some View {
        Orb(state: model.orb, cue: model.workshop.cue, style: model.settings.orbStyle,
            palette: model.settings.orbPalette, large: model.settings.orbLarge)
            .frame(width: side, height: side)
            .contentShape(Circle())
            .onTapGesture { model.orbTapped() }
    }
}

/// A single word of state under the orb. Listening shows nothing: green is
/// the message.
struct OrbCaption: View {
    @Environment(DialogueModel.self) private var model

    var body: some View {
        let (text, color) = caption
        Text(text)
            .font(.system(size: 16, weight: .medium, design: .rounded))
            .foregroundStyle(color)
            .multilineTextAlignment(.center)
            .lineLimit(2)
            .minimumScaleFactor(0.8)
            .padding(.horizontal, 20)
            .animation(.easeInOut(duration: 0.3), value: text)
    }

    private var caption: (String, Color) {
        let english = model.settings.lang == "en"
        let quiet = Color(white: 0.5)
        switch model.orb {
        case .offline:
            return (english ? "tap to connect" : "touche pour te connecter", quiet)
        case .opening:
            return (model.isRetrying ? (english ? "reconnecting…" : "reconnexion…") : (english ? "connecting…" : "connexion…"), quiet)
        case .error:
            return (model.dialogue.errorMessage ?? "erreur", RGB(0xE0584D).color())
        case .privacy:
            return (english ? "private mode" : "mode privé", RGB(0x8E6BBF).color())
        case .thinking:
            return (english ? "working on it" : "je cherche", OrbLook.blue.color())
        case .speaking:
            return (english ? "tap to cut me off" : "touche pour me couper", quiet)
        case .idle, .listening:
            if !model.micOn, !model.settings.textOnly {
                return (english ? "mic off · tap to talk" : "micro coupé · touche pour parler", .orange)
            }
            if model.settings.textOnly {
                return (english ? "text only · write below" : "texte seul · écris ci-dessous", Color(white: 0.34))
            }
            if model.orb == .idle {
                return (english ? "say “Olympia”" : "dis « Olympia »", Color(white: 0.34))
            }
            return ("", quiet)
        }
    }
}

/// Round, label-free buttons under the orb.
struct ButtonRow: View {
    @Environment(DialogueModel.self) private var model

    var body: some View {
        let connected = model.dialogue.isConnected
        HStack(spacing: 12) {
            if model.settings.textOnly {
                RoundButton(symbol: "mic.slash.fill", label: "Micro fermé (texte seul)") {}
                    .disabled(true)
            } else {
                RoundButton(symbol: model.micOn ? "mic.fill" : "mic.slash.fill",
                            label: model.micOn ? "Couper le micro" : "Remettre le micro",
                            tint: model.micOn ? nil : .orange) { model.toggleMic() }
            }
            RoundButton(symbol: model.soundOn ? "speaker.wave.2.fill" : "speaker.slash.fill",
                        label: model.soundOn ? "Couper la voix" : "Remettre la voix",
                        tint: model.soundOn ? nil : .orange) { model.toggleSound() }
            if model.dialogue.onHold {
                RoundButton(symbol: "bell.fill", label: "Réveiller (fin du mode privé)",
                            tint: RGB(0x8E6BBF).color()) { model.wake() }
            } else {
                RoundButton(symbol: "moon.fill", label: "Chut (mode privé)") { model.hush() }
                    .disabled(!connected)
            }
            RoundButton(text: model.settings.lang.uppercased(), label: "Langue de la session") {
                model.setLanguage(model.settings.lang == "fr" ? "en" : "fr")
            }
            RoundButton(symbol: "gearshape.fill", label: "Réglages") { model.showSettings = true }
            if connected || model.orb == .opening {
                RoundButton(symbol: "power", label: "Déconnecter") { model.disconnect() }
            }
        }
    }
}

/// One discreet line: the result of the last button, else the last turn's
/// latency (silence → first speech, with the stage times).
struct StatusLine: View {
    @Environment(DialogueModel.self) private var model

    var body: some View {
        Text(model.note ?? latency ?? " ")
            .font(.system(size: 12, weight: .regular, design: .monospaced))
            .foregroundStyle(Color(white: model.note == nil ? 0.32 : 0.6))
            .lineLimit(1)
            .minimumScaleFactor(0.7)
    }

    private var latency: String? {
        // The first turn after connecting is timed from the connection, not
        // from a silence: the server flags it, and it is not a latency.
        guard model.dialogue.isConnected, let value = model.dialogue.latency, !value.firstTurn else { return nil }
        func seconds(_ v: Double?) -> String {
            v.map { String(format: "%.1f s", $0).replacingOccurrences(of: ".", with: ",") } ?? "—"
        }
        var line = "\(seconds(value.total)) · STT \(seconds(value.stt)) · LLM \(seconds(value.llm))"
        if value.llmRuns > 1 { line += "×\(value.llmRuns)" }
        line += " · TTS \(seconds(value.tts))"
        if !value.tools.isEmpty { line += " · \(value.tools.joined(separator: ",")) \(seconds(value.toolsSecs))" }
        return line
    }
}

struct RoundButton: View {
    var symbol: String?
    var text: String?
    var label: String
    var tint: Color?
    var action: () -> Void

    @Environment(\.isEnabled) private var isEnabled

    init(symbol: String, label: String, tint: Color? = nil, action: @escaping () -> Void) {
        self.symbol = symbol
        self.label = label
        self.tint = tint
        self.action = action
    }

    init(text: String, label: String, tint: Color? = nil, action: @escaping () -> Void) {
        self.text = text
        self.label = label
        self.tint = tint
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle().fill(Color(white: 0.09))
                Circle().strokeBorder((tint ?? .white).opacity(tint == nil ? 0.07 : 0.45), lineWidth: 1)
                if let symbol {
                    Image(systemName: symbol).font(.system(size: 17, weight: .medium))
                } else if let text {
                    Text(text).font(.system(size: 13, weight: .semibold, design: .rounded))
                }
            }
            .foregroundStyle(tint ?? Color(white: 0.72))
            .frame(width: 44, height: 44)
            .opacity(isEnabled ? 1 : 0.35)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}
