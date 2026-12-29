import OlympiaCore
import SwiftUI

// Writing to Olympia from the Mac's floating ball: a one-line field that
// slides out beside the ball, and her answer in the bubble above it.
// Design: "A · Pill: every moment" on the canvas, 2026-12-25 (Fred chose the
// pill over a card and a panel). The field is a panel of its own, the only
// part of the widget that takes the keyboard; the bubble stays in the ball's
// panel (MacWidget.swift), which never does.

#if os(macOS)
import AppKit

/// Sizes of the field and of the answer in the bubble.
enum PillMetrics {
    static let width: CGFloat = 340
    /// Between the field and the ball.
    static let gap: CGFloat = 10
    /// Around the field, inside its panel: room for its shadow.
    static let margin: CGFloat = 14
    static let font = NSFont.systemFont(ofSize: 14)
    static let line: CGFloat = 17
    static let maxLines = 3
    /// One line of text makes a capsule this high.
    static let base: CGFloat = 44

    static func height(lines: Int) -> CGFloat { base + CGFloat(lines - 1) * line }

    /// The answer in the bubble: as wide as the field and the ball together.
    static let answerWidth: CGFloat = 396
    static let answerLines = 4
    static let answerFont = NSFont.systemFont(ofSize: 13, weight: .medium)
    static let answerSpacing: CGFloat = 2

    /// Does this answer need more than the bubble's lines at this width?
    static func overflows(_ text: String, width: CGFloat) -> Bool {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = answerSpacing
        let attributes: [NSAttributedString.Key: Any] = [.font: answerFont, .paragraphStyle: style]
        let box = (text as NSString).boundingRect(
            with: NSSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: attributes)
        let one = ("X" as NSString).boundingRect(
            with: NSSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: attributes).height
        return box.height > (one + answerSpacing) * CGFloat(answerLines) + 1
    }
}

// MARK: State

/// The field beside the ball and the exchange it started.
@MainActor
@Observable
final class PillModel {
    /// The field is on screen.
    private(set) var isOpen = false
    var draft = ""
    /// Lines of text the field shows, one to three.
    var lines = 1
    /// The field has the keyboard.
    var hasKeyboard = false
    /// The pointer is on the ball, on the bubble.
    var onBall = false
    var onBubble = false
    /// The pointer is on the bubble or close to it: the cross of an
    /// answer shows, and takes clicks.
    var nearBubble = false
    /// The pointer is on the cross of an answer.
    var onClose = false
    /// The thread entry of the last question asked from the field: the
    /// bubble shows what Olympia answers to it.
    private(set) var turn: Int?

    @ObservationIgnored weak var editor: NSTextView?
    /// The field must take the keyboard the next time the shell looks.
    @ObservationIgnored var wantsKeyboard = false
    @ObservationIgnored private let model: DialogueModel
    @ObservationIgnored private var waiting: (text: String, since: Date)?
    @ObservationIgnored private var lingerTask: Task<Void, Never>?

    /// How long her answer stays once the field is closed.
    static let linger = 8.0
    /// A question written while the session was down leaves by itself if
    /// the session is back within this many seconds.
    static let patience = 20.0

    init(model: DialogueModel) {
        self.model = model
        model.onLinkUp = { [weak self] in self?.linkUp() }
    }

    func open() {
        lingerTask?.cancel()
        isOpen = true
        // Text only opens no microphone: opening the field is reason enough
        // to connect. With the voice, connecting stays a gesture of its own.
        if model.settings.textOnly, model.dialogue.orb == .offline || model.dialogue.orb == .error {
            model.connect()
        }
    }

    func close() {
        guard isOpen else { return }
        isOpen = false
        hasKeyboard = false
        waiting = nil
        linger()
    }

    /// Return in the field, or its arrow.
    func submit() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if model.dialogue.isConnected {
            deliver(text)
        } else {
            // It stays in the field, and leaves if the session comes up soon.
            waiting = (text, Date())
            if model.settings.textOnly, model.dialogue.orb == .offline || model.dialogue.orb == .error {
                model.connect()
            }
        }
    }

    /// The square that replaces the arrow while she works.
    func stop() {
        model.stop()
    }

    private func deliver(_ text: String) {
        waiting = nil
        model.send(text)
        if let last = model.dialogue.entries.last, last.kind == .keyboard { turn = last.id }
        draft = ""
    }

    private func linkUp() {
        defer { waiting = nil }
        guard let waiting, isOpen, Date().timeIntervalSince(waiting.since) < Self.patience,
              draft.trimmingCharacters(in: .whitespacesAndNewlines) == waiting.text else { return }
        deliver(waiting.text)
    }

    /// The cross on an answer: the bubble lets go of it now. The answer is
    /// still in the thread, and she goes on if she was still at it.
    func dismiss() {
        lingerTask?.cancel()
        turn = nil
        onClose = false
        onBubble = false
        nearBubble = false
    }

    /// Adopts the latest user turn in the thread so switching from the
    /// Conversation panel to the pill keeps the latest exchange visible.
    func showLatestTurn() {
        lingerTask?.cancel()
        turn = model.dialogue.entries.last { entry in
            switch entry.kind {
            case .voice, .keyboard: return true
            default: return false
            }
        }?.id
    }

    /// The answer stays a while after the field has gone: longer while she
    /// is still at it, or under the pointer.
    private func linger() {
        lingerTask?.cancel()
        guard turn != nil else { return }
        lingerTask = Task { [weak self] in
            var quiet = 0.0
            while quiet < Self.linger {
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled, let self, !self.isOpen else { return }
                if self.isLatest && self.model.dialogue.isWorking {
                    quiet = 0
                } else if self.onBubble {
                    quiet = min(quiet, Self.linger - 2)
                } else {
                    quiet += 0.25
                }
            }
            self?.turn = nil
        }
    }

    // MARK: What the widget reads

    /// Nobody took a turn after the question asked from the field.
    private var isLatest: Bool {
        guard let turn else { return false }
        let last = model.dialogue.entries.last { entry in
            switch entry.kind {
            case .voice, .keyboard: return true
            default: return false
            }
        }
        return last?.id == turn
    }

    /// Her answer to the question asked from the field, and whether she is
    /// still at it.
    var exchange: (reply: Reply, working: Bool)? {
        guard let turn, let reply = model.dialogue.reply(to: turn) else { return nil }
        return (reply, isLatest && model.dialogue.isWorking)
    }

    /// There is an answer in flight to stop.
    var busy: Bool { model.dialogue.isWorking || model.dialogue.orb == .speaking }

    /// She is writing her answer and nothing is heard: the ball moves as
    /// when she speaks, softly.
    var isWriting: Bool {
        guard model.dialogue.orb == .thinking, let exchange, exchange.working else { return false }
        return exchange.reply.tool == nil && !exchange.reply.text.isEmpty
    }

    /// How far above the ball's top the open field reaches.
    func lift(rest: CGFloat) -> CGFloat {
        isOpen ? max(0, PillMetrics.height(lines: lines) - (rest + PillMetrics.base) / 2) : 0
    }

    #if DEBUG
    /// Shows a moment of the pill without a server (`OLYMPIA_TEST_PILL_SCENE`).
    func preview(turn: Int?, open: Bool, draft: String) {
        lingerTask?.cancel()
        self.turn = turn
        self.draft = draft
        isOpen = open
    }
    #endif
}

// MARK: What the bubble says

/// What the bubble by the ball holds.
enum BubbleContent: Equatable {
    /// A word about the session, the microphone, the workshop.
    case line(String, Color)
    /// She is at it and has written nothing yet.
    case dots
    /// The tool she is using, with optional live progress text.
    case tool(String, status: String?)
    /// Her answer; `more` when it is longer than the bubble.
    case answer(String, more: Bool)

    /// Changes when the bubble changes shape, not with each word.
    var kind: Int {
        switch self {
        case .line(let text, _): return text.hashValue
        case .dots: return 1
        case .tool: return 2
        case .answer(_, let more): return more ? 4 : 3
        }
    }

    var isAnswer: Bool {
        if case .answer = self { return true }
        return false
    }
}

/// The panel a click on the bubble opens.
enum BubbleClick {
    case conversation, workshop
}

extension BallBubble {
    /// What a click on the bubble opens: Conversation for an answer, the
    /// workshop for its own line (building, ready). Nothing for the rest.
    @MainActor
    static func click(_ model: DialogueModel, _ pill: PillModel, room: CGFloat) -> BubbleClick? {
        guard let content = content(model, pill, room: room) else { return nil }
        if content.isAnswer { return .conversation }
        if case .line(let text, _) = content, session(model) == nil, text == workshop(model)?.text { return .workshop }
        return nil
    }

    /// The bubble: the word about the session first, then the exchange
    /// started from the field, then the workshop, then a hint under the
    /// pointer.
    @MainActor
    static func content(_ model: DialogueModel, _ pill: PillModel, room: CGFloat) -> BubbleContent? {
        let english = model.settings.lang == "en"
        if let line = session(model) { return .line(line.text, line.color) }
        if model.dialogue.isConnected, let exchange = pill.exchange {
            if let tool = exchange.reply.tool { return .tool(tool, status: exchange.reply.status) }
            if !exchange.reply.text.isEmpty {
                return .answer(exchange.reply.text, more: PillMetrics.overflows(exchange.reply.text, width: room - 28))
            }
            if let status = exchange.reply.status { return .tool("OpenClaw", status: status) }
            if exchange.working { return .dots }
        }
        if let line = workshop(model) { return .line(line.text, line.color) }
        if model.settings.textOnly, pill.onBall, !pill.isOpen, model.dialogue.isConnected {
            let key = model.settings.hotKey
            let quiet = Color(.sRGB, red: 0.79, green: 0.8, blue: 0.85, opacity: 1)
            if english { return .line(key == .none ? "click to type" : "type · \(key.title)", quiet) }
            return .line(key == .none ? "clique pour écrire" : "écrire · \(key.title)", quiet)
        }
        return nil
    }
}

/// Three dots that take turns.
private struct ThinkingDots: View {
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 20, paused: still)) { timeline in
            let beat = timeline.date.timeIntervalSinceReferenceDate * 1.6
            HStack(spacing: 5) {
                ForEach(0..<3, id: \.self) { index in
                    let wave = still ? 0.5 : 0.5 + 0.5 * sin((beat - Double(index) * 0.22) * 2 * .pi)
                    Circle()
                        .fill(Color.white.opacity(0.35 + 0.55 * wave))
                        .frame(width: 5.5, height: 5.5)
                }
            }
            .frame(height: 20)
        }
        .accessibilityLabel("Olympia cherche")
    }
}

/// What goes inside the bubble's outline.
struct BubbleBody: View {
    var content: BubbleContent
    var english: Bool

    var body: some View {
        switch content {
        case .line(let text, let color):
            Text(text)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(color)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        case .dots:
            ThinkingDots()
        case .tool(let name, let status):
            if let status, !status.isEmpty {
                HStack(alignment: .top, spacing: 7) {
                    Image(systemName: "gearshape.2")
                        .font(.system(size: 11, weight: .semibold))
                        .padding(.top, 2)
                    Text(status)
                        .font(.system(size: 12.5, weight: .medium))
                        .lineLimit(2)
                        .truncationMode(.tail)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .foregroundStyle(OrbLook.blue.color())
            } else {
                HStack(spacing: 7) {
                    Image(systemName: "gearshape.2")
                        .font(.system(size: 11, weight: .semibold))
                    Text(name).font(.system(size: 12.5, weight: .medium, design: .monospaced))
                    Text(english ? "running…" : "en cours…").font(.system(size: 12.5))
                }
                .foregroundStyle(OrbLook.blue.color())
                .lineLimit(1)
            }
        case .answer(let text, let more):
            VStack(alignment: .leading, spacing: 5) {
                Text(text)
                    .font(.system(size: 13, weight: .medium))
                    .lineSpacing(PillMetrics.answerSpacing)
                    .foregroundStyle(Color(.sRGB, red: 0.95, green: 0.95, blue: 0.97, opacity: 1))
                    .lineLimit(PillMetrics.answerLines)
                    .truncationMode(.tail)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                if more {
                    Text(english ? "More in Conversation ›" : "Suite dans Conversation ›")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(OrbLook.blue.color())
                }
            }
            .padding(.vertical, 2)
        }
    }
}

// MARK: The field

/// The text view of the field: it remembers the key that was pressed, to
/// tell Shift-Return from Return.
final class PillTextView: NSTextView {
    var lastKey: NSEvent?

    override func keyDown(with event: NSEvent) {
        lastKey = event
        super.keyDown(with: event)
    }

    /// The only thing to type in: the keyboard goes to it as soon as it is
    /// in its panel (the first time, the panel is up before the field).
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.makeFirstResponder(self)
    }
}

/// One to three lines of plain text. Return sends, Shift-Return (or
/// Option-Return) starts a new line, Escape closes the field.
private struct PillField: NSViewRepresentable {
    var pill: PillModel

    func makeCoordinator() -> Coordinator { Coordinator(pill) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = false
        scroll.hasHorizontalScroller = false
        let text = PillTextView(frame: NSRect(x: 0, y: 0, width: 240, height: PillMetrics.line))
        text.delegate = context.coordinator
        text.isRichText = false
        text.importsGraphics = false
        text.allowsUndo = true
        text.font = PillMetrics.font
        text.textColor = .white
        text.insertionPointColor = NSColor(srgbRed: OrbLook.blue.r, green: OrbLook.blue.g, blue: OrbLook.blue.b, alpha: 1)
        text.drawsBackground = false
        text.textContainerInset = .zero
        text.textContainer?.lineFragmentPadding = 0
        text.textContainer?.widthTracksTextView = true
        text.isVerticallyResizable = true
        text.isHorizontallyResizable = false
        text.autoresizingMask = [.width]
        text.minSize = .zero
        text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        text.setAccessibilityLabel("Écrire à Olympia")
        text.string = pill.draft
        scroll.documentView = text
        pill.editor = text
        let coordinator = context.coordinator
        Task { @MainActor in coordinator.measure(text) }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let text = scroll.documentView as? NSTextView, text.string != pill.draft else { return }
        text.string = pill.draft
        let coordinator = context.coordinator
        // Not while the view is being updated: it changes what the view reads.
        Task { @MainActor in coordinator.measure(text) }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        private let pill: PillModel

        init(_ pill: PillModel) {
            self.pill = pill
        }

        func textDidChange(_ notification: Notification) {
            guard let text = notification.object as? NSTextView else { return }
            pill.draft = text.string
            measure(text)
        }

        func measure(_ text: NSTextView) {
            guard let manager = text.layoutManager, let container = text.textContainer else { return }
            manager.ensureLayout(for: container)
            let height = manager.usedRect(for: container).height
            let lines = min(max(Int((height / PillMetrics.line).rounded()), 1), PillMetrics.maxLines)
            if pill.lines != lines { pill.lines = lines }
        }

        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.insertNewline(_:)):
                let key = (textView as? PillTextView)?.lastKey ?? NSApp.currentEvent
                if key?.modifierFlags.contains(.shift) == true {
                    textView.insertNewlineIgnoringFieldEditor(nil)
                } else {
                    pill.submit()
                }
                return true
            case #selector(NSResponder.cancelOperation(_:)):
                pill.close()
                return true
            default:
                return false
            }
        }
    }
}

/// The field: a dark capsule with the text and, at its end, the arrow that
/// sends or the square that stops.
private struct PillView: View {
    @Environment(DialogueModel.self) private var model
    @Environment(PillModel.self) private var pill
    @Environment(\.accessibilityReduceMotion) private var still
    var place: BallPlace
    @State private var out = false
    @State private var expandHover = false

    var body: some View {
        let english = model.settings.lang == "en"
        let shape = Pill(corner: PillMetrics.base / 2)
        let inset = (PillMetrics.base - PillMetrics.line) / 2
        HStack(alignment: .bottom, spacing: 8) {
            Button { MacShell.shared?.switchPillToConversation() } label: {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(expandHover ? 0.9 : 0.5))
                    .frame(width: 28, height: 28)
                    .background(Color.white.opacity(expandHover ? 0.14 : 0.06), in: Circle())
            }
            .buttonStyle(.plain)
            .onHover { expandHover = $0 }
            .help(english ? "Open Conversation" : "Ouvrir Conversation")
            .accessibilityLabel(english ? "Open Conversation" : "Ouvrir Conversation")
            .padding(.bottom, (PillMetrics.base - 28) / 2)

            ZStack(alignment: .topLeading) {
                if pill.draft.isEmpty {
                    let direct = model.settings.openclawMode == .direct
                    Text(direct
                         ? (english ? "Write to OpenClaw…" : "Écrire à OpenClaw…")
                         : (english ? "Write to Olympia…" : "Écrire à Olympia…"))
                        .font(.system(size: 14))
                        .foregroundStyle(Color(white: 0.55))
                        .frame(height: PillMetrics.line)
                        .allowsHitTesting(false)
                }
                PillField(pill: pill)
                    .frame(height: CGFloat(pill.lines) * PillMetrics.line)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, inset)
            button(english: english)
                .padding(.bottom, (PillMetrics.base - 28) / 2)
        }
        .padding(.horizontal, 8)
        .frame(width: PillMetrics.width, height: PillMetrics.height(lines: pill.lines))
        .background { shape.fill(Color(.sRGB, red: 8 / 255, green: 8 / 255, blue: 10 / 255, opacity: 0.94)) }
        .overlay {
            shape.stroke(pill.hasKeyboard
                ? Color(.sRGB, red: 0.56, green: 0.66, blue: 1, opacity: 0.6)
                : Color.white.opacity(0.16), lineWidth: 1)
                .padding(0.5)
        }
        .compositingGroup()
        .shadow(color: .black.opacity(0.4), radius: 5, y: 3)
        // It slides out of the ball, toward the middle of the screen (skipped
        // during a fluid morph handoff, where it snaps solid behind the opaque
        // overlay before the overlay dissolves).
        .scaleEffect(x: out || still || MacShell.state.morphing ? 1 : 0.5, anchor: place.leading ? .leading : .trailing)
        .opacity(MacShell.state.hidePill ? 0 : (out ? 1 : 0))
        .padding(PillMetrics.margin)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: place.below ? .top : .bottom)
        .animation(.easeOut(duration: 0.12), value: pill.lines)
        .onChange(of: pill.isOpen, initial: true) { _, open in
            if open {
                if MacShell.state.morphing {
                    out = true
                } else {
                    withAnimation(.easeOut(duration: 0.16)) { out = true }
                }
            } else {
                out = false
            }
        }
        .environment(\.colorScheme, .dark)
    }

    @ViewBuilder
    private func button(english: Bool) -> some View {
        let written = !pill.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if pill.busy && !written {
            Button { pill.stop() } label: {
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(Color.white)
                    .frame(width: 9, height: 9)
                    .frame(width: 28, height: 28)
                    .background(Color.white.opacity(0.18), in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(english ? "Stop" : "Arrêter")
        } else {
            Button { pill.submit() } label: {
                Image(systemName: "arrow.up")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.black)
                    .frame(width: 28, height: 28)
                    .background(OrbLook.blue.color(), in: Circle())
            }
            .buttonStyle(.plain)
            .disabled(!written)
            .opacity(written ? 1 : 0.35)
            .accessibilityLabel(english ? "Send" : "Envoyer")
        }
    }
}

/// Takes the first click even when the panel does not have the keyboard.
private final class PillHost: NSHostingView<AnyView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// The field's panel: beside the ball, on its level. It takes the keyboard
/// without bringing the app to the front, as Spotlight does.
final class PillPanel: NSPanel {
    private let pill: PillModel

    init(model: DialogueModel, pill: PillModel, place: BallPlace) {
        self.pill = pill
        super.init(contentRect: NSRect(origin: .zero, size: Self.size),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        let host = PillHost(rootView: AnyView(PillView(place: place).environment(model).environment(pill)))
        host.sizingOptions = []
        contentView = host
    }

    #if DEBUG
    /// Test launches that only look at the field: it never takes the keyboard.
    static var passive = false
    override var canBecomeKey: Bool { !Self.passive }
    #else
    override var canBecomeKey: Bool { true }
    #endif
    override var canBecomeMain: Bool { false }

    /// Room for three lines: the capsule grows inside, away from the
    /// screen's edge, and the panel never moves while one types.
    static var size: NSSize {
        NSSize(width: PillMetrics.width + 2 * PillMetrics.margin,
               height: PillMetrics.height(lines: PillMetrics.maxLines) + 2 * PillMetrics.margin)
    }

    /// Against the ball (its rectangle at rest, on the screen): on its left
    /// when the ball is in the right half of the screen, one line of text
    /// level with the ball's middle.
    func place(beside ball: NSRect, leading: Bool, below: Bool) {
        let size = Self.size
        let x = leading ? ball.maxX + PillMetrics.gap - PillMetrics.margin
                        : ball.minX - PillMetrics.gap - PillMetrics.width - PillMetrics.margin
        let y = below ? ball.midY + PillMetrics.base / 2 + PillMetrics.margin - size.height
                      : ball.midY - PillMetrics.base / 2 - PillMetrics.margin
        setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: true)
    }

    func takeKeyboard() {
        makeKeyAndOrderFront(nil)
        if let editor = pill.editor { makeFirstResponder(editor) }
    }

    override func becomeKey() {
        super.becomeKey()
        pill.hasKeyboard = true
        if let editor = pill.editor, firstResponder !== editor { makeFirstResponder(editor) }
    }

    override func resignKey() {
        super.resignKey()
        pill.hasKeyboard = false
    }

    /// Escape, wherever the keyboard is in the panel.
    override func cancelOperation(_ sender: Any?) {
        pill.close()
    }
}
#endif
