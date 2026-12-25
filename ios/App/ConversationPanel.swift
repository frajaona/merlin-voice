import OlympiaCore
import SwiftUI

/// Text sizes and spacing of the thread: the window's and the iPad's, or the
/// smaller ones of the Mac's floating panel, which is 360 points wide.
struct ThreadMetrics {
    var text: CGFloat = 16
    var meta: CGFloat = 12
    var filtered: CGFloat = 13
    var tool: CGFloat = 12.5
    var toolIcon: CGFloat = 11
    var marker: CGFloat = 7
    var rowGap: CGFloat = 14
    var metaGap: CGFloat = 3
    var side: CGFloat = 20
    var field: CGFloat = 16
    var fieldSide: CGFloat = 14
    var fieldHeight: CGFloat = 10
    var button: CGFloat = 36
    var icon: CGFloat = 15
    var barSide: CGFloat = 14
    var barHeight: CGFloat = 10
    var barGap: CGFloat = 10

    static let regular = ThreadMetrics()
    /// The Mac's own body size (13 points), and everything else in step.
    static let compact = ThreadMetrics(
        text: 13, meta: 10.5, filtered: 11.5, tool: 11, toolIcon: 10, marker: 6,
        rowGap: 11, metaGap: 2, side: 16,
        field: 13, fieldSide: 12, fieldHeight: 7, button: 28, icon: 12,
        barSide: 12, barHeight: 8, barGap: 8)
}

/// The dated thread and the text field. Newest first, as on the dashboard
/// (Fred, 2026-08-19): the latest exchange stays visible without scrolling.
/// The Mac's floating panel reads the other way (Fred, 2026-12-25): newest
/// last, just above the field, and it scrolls down to what he has just typed.
struct ConversationPanel: View {
    @Environment(DialogueModel.self) private var model
    var typing: FocusState<Bool>.Binding
    var showsTitle = true
    var metrics = ThreadMetrics.regular
    var newestLast = false

    @State private var draft = ""

    /// The end of the thread, to scroll to.
    private static let end = "thread-end"

    /// The last turn typed in the app.
    private var lastTyped: Int? {
        model.dialogue.entries.last { $0.kind == .keyboard }?.id
    }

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

            ScrollViewReader { reader in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: metrics.rowGap) {
                    if model.dialogue.entries.isEmpty {
                        Text("Aucun échange pour l'instant.")
                            .font(.system(size: metrics.text - 2))
                            .foregroundStyle(Color(white: 0.3))
                            .padding(.top, 8)
                    }
                    ForEach(newestLast ? model.dialogue.entries : model.dialogue.entries.reversed()) { entry in
                        ThreadRow(entry: entry, metrics: metrics)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, metrics.side)
                .padding(.vertical, 10)
                if newestLast { Color.clear.frame(height: 0).id(Self.end) }
            }
            .scrollDismissesKeyboard(.interactively)
            // Newest last: it opens on the latest exchange and follows the
            // answer as it grows, as long as nobody has scrolled back up. A
            // thread shorter than the panel still starts at the top.
            .defaultScrollAnchor(newestLast ? .bottom : .top)
            .defaultScrollAnchor(.top, for: .alignment)
            .onChange(of: lastTyped) {
                guard newestLast else { return }
                // After the new row is laid out.
                Task { @MainActor in
                    withAnimation(.easeOut(duration: 0.2)) { reader.scrollTo(Self.end, anchor: .bottom) }
                }
            }
            }

            inputBar
        }
    }

    private var inputBar: some View {
        let connected = model.dialogue.isConnected
        return HStack(spacing: metrics.barGap) {
            Button {
                model.settings.speakReplies.toggle()
            } label: {
                Image(systemName: model.settings.speakReplies ? "speaker.wave.2.fill" : "speaker.slash.fill")
                    .font(.system(size: metrics.icon, weight: .medium))
                    .foregroundStyle(model.settings.speakReplies ? Color(white: 0.7) : .orange)
                    .frame(width: metrics.button, height: metrics.button)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(model.settings.speakReplies ? "Réponse à voix haute" : "Réponse silencieuse")

            TextField(connected ? "Écrire à Olympia…" : "Connecte-toi pour écrire…", text: $draft)
                .focused(typing)
                .textFieldStyle(.plain)  // The Mac would draw its own box inside the capsule.
                .submitLabel(.send)
                .onSubmit(submit)
                .font(.system(size: metrics.field))
                .padding(.horizontal, metrics.fieldSide)
                .padding(.vertical, metrics.fieldHeight)
                .background(Color(white: 0.1), in: Capsule())
                .disabled(!connected)

            Button(action: submit) {
                Image(systemName: "arrow.up")
                    .font(.system(size: metrics.icon, weight: .bold))
                    .foregroundStyle(.black)
                    .frame(width: metrics.button, height: metrics.button)
                    .background(OrbLook.blue.color(), in: Circle())
            }
            .buttonStyle(.plain)
            .disabled(!connected || draft.trimmingCharacters(in: .whitespaces).isEmpty)
            .opacity(connected && !draft.trimmingCharacters(in: .whitespaces).isEmpty ? 1 : 0.3)
            .accessibilityLabel("Envoyer")
        }
        .padding(.horizontal, metrics.barSide)
        .padding(.vertical, metrics.barHeight)
    }

    private func submit() {
        model.send(draft)
        draft = ""
    }
}

private struct ThreadRow: View {
    var entry: ThreadEntry
    var metrics: ThreadMetrics

    private static let clock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    var body: some View {
        switch entry.kind {
        case .voice(let speaker):
            message(marker: AnyView(Circle().fill(OrbLook.green.color()).frame(width: metrics.marker, height: metrics.marker)),
                    who: speaker ?? "inconnu", text: entry.text, textColor: Color(white: 0.78))
        case .keyboard:
            message(marker: AnyView(Circle().strokeBorder(OrbLook.blue.color(), lineWidth: 1.5).frame(width: metrics.marker, height: metrics.marker)),
                    who: "clavier", text: entry.text, textColor: Color(white: 0.78))
        case .assistant:
            message(marker: nil, who: "Olympia", text: entry.text, textColor: .white)
        case .filtered(let reason):
            (Text("✕ \(entry.text) ").foregroundStyle(Color(white: 0.36))
                + Text("— \(reason)").foregroundStyle(Color(white: 0.26)))
                .font(.system(size: metrics.filtered))
        case .tool(let running, let cancelled):
            HStack(spacing: 7) {
                Image(systemName: running ? "gearshape.2" : cancelled ? "xmark" : "checkmark")
                    .font(.system(size: metrics.toolIcon, weight: .semibold))
                Text(entry.text).font(.system(size: metrics.tool, weight: .medium, design: .monospaced))
                Text(running ? "en cours…" : cancelled ? "annulé" : "terminé").font(.system(size: metrics.tool))
            }
            .foregroundStyle(running ? OrbLook.blue.color() : Color(white: 0.4))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Color(white: 0.08), in: Capsule())
        case .notice:
            Text(entry.text)
                .font(.system(size: metrics.meta, weight: .semibold, design: .rounded))
                .textCase(.uppercase)
                .kerning(1)
                .foregroundStyle(RGB(0x8E6BBF).color())
        }
    }

    private func message(marker: AnyView?, who: String, text: String, textColor: Color) -> some View {
        VStack(alignment: .leading, spacing: metrics.metaGap) {
            HStack(spacing: 6) {
                Text(Self.clock.string(from: entry.date))
                if let marker { marker }
                Text(who)
            }
            .font(.system(size: metrics.meta, weight: .medium, design: .rounded))
            .foregroundStyle(Color(white: 0.4))
            Text(text)
                .font(.system(size: metrics.text))
                .foregroundStyle(textColor)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
