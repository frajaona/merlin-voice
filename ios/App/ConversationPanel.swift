import OlympiaCore
import SwiftUI

/// The dated thread and the text field. Newest first, as on the dashboard
/// (Fred, 2026-08-19): the latest exchange stays visible without scrolling.
struct ConversationPanel: View {
    @Environment(DialogueModel.self) private var model
    var typing: FocusState<Bool>.Binding
    var showsTitle = true

    @State private var draft = ""

    var body: some View {
        VStack(spacing: 0) {
            if showsTitle {
                Text("Conversation")
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .textCase(.uppercase)
                    .kerning(1.2)
                    .foregroundStyle(Color(white: 0.42))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20)
                    .padding(.top, 22)
                    .padding(.bottom, 10)
            }

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if model.dialogue.entries.isEmpty {
                        Text("Aucun échange pour l'instant.")
                            .font(.system(size: 14))
                            .foregroundStyle(Color(white: 0.3))
                            .padding(.top, 8)
                    }
                    ForEach(model.dialogue.entries.reversed()) { entry in
                        ThreadRow(entry: entry)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.vertical, 10)
            }
            .scrollDismissesKeyboard(.interactively)

            inputBar
        }
    }

    private var inputBar: some View {
        let connected = model.dialogue.isConnected
        return HStack(spacing: 10) {
            Button {
                model.settings.speakReplies.toggle()
            } label: {
                Image(systemName: model.settings.speakReplies ? "speaker.wave.2.fill" : "speaker.slash.fill")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(model.settings.speakReplies ? Color(white: 0.7) : .orange)
                    .frame(width: 36, height: 36)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(model.settings.speakReplies ? "Réponse à voix haute" : "Réponse silencieuse")

            TextField(connected ? "Écrire à Olympia…" : "Connecte-toi pour écrire…", text: $draft)
                .focused(typing)
                .textFieldStyle(.plain)  // The Mac would draw its own box inside the capsule.
                .submitLabel(.send)
                .onSubmit(submit)
                .font(.system(size: 16))
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(Color(white: 0.1), in: Capsule())
                .disabled(!connected)

            Button(action: submit) {
                Image(systemName: "arrow.up")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.black)
                    .frame(width: 36, height: 36)
                    .background(OrbLook.blue.color(), in: Circle())
            }
            .buttonStyle(.plain)
            .disabled(!connected || draft.trimmingCharacters(in: .whitespaces).isEmpty)
            .opacity(connected && !draft.trimmingCharacters(in: .whitespaces).isEmpty ? 1 : 0.3)
            .accessibilityLabel("Envoyer")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func submit() {
        model.send(draft)
        draft = ""
    }
}

private struct ThreadRow: View {
    var entry: ThreadEntry

    private static let clock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    var body: some View {
        switch entry.kind {
        case .voice(let speaker):
            message(marker: AnyView(Circle().fill(OrbLook.green.color()).frame(width: 7, height: 7)),
                    who: speaker ?? "inconnu", text: entry.text, textColor: Color(white: 0.78))
        case .keyboard:
            message(marker: AnyView(Circle().strokeBorder(OrbLook.blue.color(), lineWidth: 1.5).frame(width: 7, height: 7)),
                    who: "clavier", text: entry.text, textColor: Color(white: 0.78))
        case .assistant:
            message(marker: nil, who: "Olympia", text: entry.text, textColor: .white)
        case .filtered(let reason):
            (Text("✕ \(entry.text) ").foregroundStyle(Color(white: 0.36))
                + Text("— \(reason)").foregroundStyle(Color(white: 0.26)))
                .font(.system(size: 13))
        case .tool(let running, let cancelled):
            HStack(spacing: 7) {
                Image(systemName: running ? "gearshape.2" : cancelled ? "xmark" : "checkmark")
                    .font(.system(size: 11, weight: .semibold))
                Text(entry.text).font(.system(size: 12.5, weight: .medium, design: .monospaced))
                Text(running ? "en cours…" : cancelled ? "annulé" : "terminé").font(.system(size: 12.5))
            }
            .foregroundStyle(running ? OrbLook.blue.color() : Color(white: 0.4))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Color(white: 0.08), in: Capsule())
        case .notice:
            Text(entry.text)
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .textCase(.uppercase)
                .kerning(1)
                .foregroundStyle(RGB(0x8E6BBF).color())
        }
    }

    private func message(marker: AnyView?, who: String, text: String, textColor: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(Self.clock.string(from: entry.date))
                if let marker { marker }
                Text(who)
            }
            .font(.system(size: 12, weight: .medium, design: .rounded))
            .foregroundStyle(Color(white: 0.4))
            Text(text)
                .font(.system(size: 16))
                .foregroundStyle(textColor)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
