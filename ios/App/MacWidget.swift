import OlympiaCore
import SwiftUI

// On the Mac, Olympia is a widget: a ball that floats over the desktop, with
// a bubble above it when there is something to say and a dot in the menu bar.
// Design: the "Mac widget" row of the canvas, 2026-12-25, after Fred's Atlas
// Studio. The window is still there, opened from the dot's menu.

/// How the floating ball is framed (Réglages → Boule flottante).
enum BallFrame: String, CaseIterable, Identifiable {
    /// Black disc, brushed-metal rim.
    case metal
    /// The desktop shows through, blurred; a light rim.
    case glass
    /// Black disc; the rim takes the state's colour and glows.
    case state
    /// The orb alone on a soft dark halo.
    case bare

    var id: String { rawValue }

    var title: String {
        switch self {
        case .metal: return "Anneau de métal"
        case .glass: return "Verre dépoli"
        case .state: return "Anneau d'état"
        case .bare: return "Sans disque"
        }
    }
}

/// What sits in the Mac's menu bar (Réglages → Boule flottante).
enum MenuBarIcon: String, CaseIterable, Identifiable {
    /// The orb in small: rings of light in the state's colours.
    case orb
    /// The first one: a dot of the state's colour.
    case dot

    var id: String { rawValue }

    var title: String {
        switch self {
        case .orb: return "Orbe"
        case .dot: return "Point de couleur"
        }
    }
}

#if os(macOS)
import AppKit

extension OrbState {
    /// The ball is larger while someone talks, Olympia thinks or answers.
    var inDialogue: Bool { self == .listening || self == .thinking || self == .speaking }

    /// The state as a colour: the menu-bar dot, the "state" rim.
    var signal: OrbColor {
        switch self {
        case .offline: return OrbColor(0x8C93A3)
        case .opening: return OrbColor(0x8FA0BA)
        case .idle: return OrbColor(0x8C97AB)
        case .listening: return OrbColor(0x57ED7D)
        case .thinking: return OrbColor(0x05AEFF)
        case .speaking: return OrbColor(0xE0424C)
        case .privacy: return OrbColor(0x8E6BBF)
        case .error: return OrbColor(0xFF6A5E)
        }
    }

    /// The state in a word, for the menu.
    var word: String {
        switch self {
        case .offline: return "hors ligne"
        case .opening: return "connexion"
        case .idle: return "en veille"
        case .listening: return "à l'écoute"
        case .thinking: return "cherche"
        case .speaking: return "parle"
        case .privacy: return "mode privé"
        case .error: return "erreur"
        }
    }
}

/// Sizes of the ball and of the transparent panel around it.
struct BallMetrics {
    var scale: Double

    var rest: CGFloat { 64 * scale }
    var talk: CGFloat { 104 * scale }
    /// Room for the shadow and the glow around the ball.
    var pad: CGFloat { max(24, talk * 0.24) }
    /// Room for the bubble: beside the ball's edge, and above or below it
    /// (an answer of four lines over a field of three, MacPill.swift).
    static let side: CGFloat = 340
    static let zone: CGFloat = 176
    /// The widest a word about the session gets; an answer may be wider.
    static let lineWidth: CGFloat = 314
    var rim: CGFloat { 1.6 * min(2.2, max(0.8, scale)) }

    var size: CGSize {
        CGSize(width: 2 * pad + talk + 2 * Self.side, height: 2 * pad + talk + 2 * Self.zone)
    }

    /// From the panel's bottom-left corner to the ball's bottom-right corner:
    /// the point that stays put when the ball grows.
    var anchor: CGPoint { CGPoint(x: pad + Self.side + talk, y: pad + Self.zone) }
}

/// Where the bubble goes, given where the ball sits on the screen.
@MainActor
@Observable
final class BallPlace {
    /// Under the ball: it is too close to the top of the screen.
    var below = false
    /// Lined up with the ball's left edge: it is in the left half of the screen.
    var leading = false
    /// Where the bubble is drawn in the panel, from its top-left corner;
    /// empty when there is none.
    var bubble = CGRect.zero
    /// A click on the bubble does something (it holds an answer).
    var bubbleActs = false
    /// The bubble holds an answer: it has a cross on its top right corner,
    /// shown while the pointer is near (`PillModel.nearBubble`).
    var bubbleCloses = false
    /// The bubble came, went or moved: the pointer may be near it now
    /// without having moved.
    @ObservationIgnored var bubbleMoved: (() -> Void)?
    /// Where that cross is drawn, in the same frame; empty when there is
    /// none. Worked out from the bubble: a place of its own, watched like
    /// the bubble's, was emptied by the view it replaced as it left.
    var close: CGRect {
        guard bubbleCloses, !bubble.isEmpty else { return .zero }
        return CGRect(x: bubble.maxX - BubbleClose.inset - BubbleClose.side / 2,
                      y: bubble.minY + BubbleClose.inset - BubbleClose.side / 2,
                      width: BubbleClose.side, height: BubbleClose.side)
    }
}

// MARK: The ball

/// The ball in its frame, `side` points across.
struct BallView: View {
    var look: BallFrame
    var state: OrbState
    var cue: WorkshopCue
    var style: OrbStyle
    var palette: OrbPalette
    var side: CGFloat
    var rim: CGFloat

    /// How much of the disc the sphere fills (the ribbon sphere is 0.66 of
    /// its own frame).
    private static let fill = 0.82
    private static let gold = OrbColor(0xFFD479)

    var body: some View {
        let talk = state.inDialogue
        let bare = look == .bare
        let orbSide = side * (bare ? max(Self.fill, 0.9) : Self.fill) / 0.66
        ZStack {
            disc
            Orb(state: state, cue: cue, style: style, palette: palette, hairline: 0.45)
                .frame(width: orbSide, height: orbSide)
                .frame(width: side, height: side)
                // A shader orb is a square of pixels: always cut round.
                .clipShape(Circle().scale(bare && !style.isShader ? 3 : 1))
            ring(talk: talk)
            cueRing
        }
        .frame(width: side, height: side)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var disc: some View {
        switch look {
        case .metal:
            Circle().fill(Color.black.opacity(0.94))
                .shadow(color: .black.opacity(0.45), radius: 3, y: 3)
        case .glass:
            ZStack {
                GlassDisc(side: side)
                Circle().fill(Color(.sRGB, red: 16 / 255, green: 16 / 255, blue: 22 / 255, opacity: 0.34))
            }
            .shadow(color: .black.opacity(0.35), radius: 3, y: 3)
        case .state:
            Circle().fill(Color.black.opacity(0.94))
                .shadow(color: state.signal.color(0.6), radius: side * 0.08)
                .shadow(color: .black.opacity(0.45), radius: 3, y: 3)
        case .bare:
            Circle()
                .fill(RadialGradient(
                    stops: [
                        .init(color: .black.opacity(0.72), location: 0),
                        .init(color: .black.opacity(0.5), location: 0.62),
                        .init(color: .black.opacity(0), location: 1),
                    ],
                    center: .center, startRadius: 0, endRadius: side * 0.66))
                .frame(width: side * 1.32, height: side * 1.32)
                .frame(width: side, height: side)
        }
    }

    @ViewBuilder
    private func ring(talk: Bool) -> some View {
        switch look {
        case .metal:
            Circle()
                .strokeBorder(AngularGradient(
                    stops: [
                        .init(color: Color(white: 0.95), location: 0),
                        .init(color: Color(white: 0.23), location: 70.0 / 360),
                        .init(color: Color(white: 0.61), location: 130.0 / 360),
                        .init(color: Color(white: 0.95), location: 0.5),
                        .init(color: Color(white: 0.23), location: 250.0 / 360),
                        .init(color: Color(white: 0.61), location: 310.0 / 360),
                        .init(color: Color(white: 0.95), location: 1),
                    ],
                    center: .center, angle: .degrees(-125)), lineWidth: rim)
                .opacity(talk ? 1 : 0.7)
        case .glass:
            Circle().strokeBorder(
                LinearGradient(colors: [.white.opacity(0.6), .white.opacity(0.14)], startPoint: .top, endPoint: .bottom),
                lineWidth: rim)
        case .state:
            Circle().strokeBorder(state.signal.color(), lineWidth: rim * 1.2)
        case .bare:
            EmptyView()
        }
    }

    /// The workshop on the rim: at this size the gold strand hides behind
    /// the disc's edge. A gold arc turns while a tool is built; a full gold
    /// ring waits for the green light.
    @ViewBuilder
    private var cueRing: some View {
        let width = max(1.6, rim) * 1.25
        switch cue {
        case .none:
            EmptyView()
        case .building:
            TurningArc(color: Self.gold.color(), width: width)
        case .ready:
            Circle().strokeBorder(Self.gold.color(), lineWidth: width)
                .shadow(color: Self.gold.color(0.55), radius: side * 0.07)
        }
    }
}

private struct TurningArc: View {
    var color: Color
    var width: CGFloat
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        TimelineView(.animation(paused: still)) { timeline in
            let turn = timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 2.2) / 2.2
            Circle()
                .strokeBorder(AngularGradient(
                    stops: [
                        .init(color: color.opacity(0), location: 0),
                        .init(color: color.opacity(0), location: 190.0 / 360),
                        .init(color: color, location: 335.0 / 360),
                        .init(color: color.opacity(0), location: 1),
                    ],
                    center: .center), lineWidth: width)
                .rotationEffect(.degrees(still ? 0 : turn * 360))
        }
    }
}

/// The desktop behind the ball, blurred. SwiftUI's materials blur what is
/// in the window; this one blurs what is behind it.
private struct GlassDisc: NSViewRepresentable {
    var side: CGFloat

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        let size = NSSize(width: max(1, side), height: max(1, side))
        view.maskImage = NSImage(size: size, flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(ovalIn: rect).fill()
            return true
        }
    }
}

// MARK: The bubble

/// What the bubble says: only when there is something to say.
/// (`content`, in MacPill.swift, puts these and an answer in order.)
enum BallBubble {
    /// A word about the session or the microphone.
    @MainActor
    static func session(_ model: DialogueModel) -> (text: String, color: Color)? {
        let english = model.settings.lang == "en"
        let quiet = Color(.sRGB, red: 0.79, green: 0.8, blue: 0.85, opacity: 1)
        if let note = model.note { return (note, quiet) }
        switch model.orb {
        case .offline:
            // Text only: a click opens the field, which connects.
            if model.settings.textOnly { return (english ? "offline" : "hors ligne", quiet) }
            return (english ? "click to connect" : "clique pour te connecter", quiet)
        case .opening:
            return (model.isRetrying ? (english ? "reconnecting…" : "reconnexion…") : (english ? "connecting…" : "connexion…"), quiet)
        case .error:
            return (model.dialogue.errorMessage ?? "erreur", OrbColor(0xFF8A80).color())
        case .privacy:
            return (english ? "private mode" : "mode privé", OrbColor(0xC3A8F0).color())
        case .idle, .listening, .thinking, .speaking:
            // Text only has no microphone to cut.
            if !model.micOn, !model.settings.textOnly, model.orb == .idle || model.orb == .listening {
                return (english ? "mic off · click to talk" : "micro coupé · clique pour parler", .orange)
            }
            return nil
        }
    }

    /// A word about the workshop, when the session has nothing to say.
    @MainActor
    static func workshop(_ model: DialogueModel) -> (text: String, color: Color)? {
        guard model.dialogue.isConnected, model.orb != .privacy else { return nil }
        let english = model.settings.lang == "en"
        let gold = OrbColor(0xFFD479).color()
        switch model.workshop.cue {
        case .none:
            return nil
        case .building:
            return (english ? "building a tool…" : "je fabrique un outil…", gold)
        case .ready:
            let count = model.workshop.state?.ready.count ?? 1
            if english { return ("\(count) tool\(count > 1 ? "s" : "") ready · Workshop", gold) }
            return (count > 1 ? "\(count) outils prêts · Atelier" : "1 outil prêt · Atelier", gold)
        }
    }
}

/// The bubble's outline. A shape of its own: the stroke of SwiftUI's
/// rounded rectangle came out with a stray line at each end of a pill in
/// the app's own snapshots.
struct Pill: Shape {
    var corner: CGFloat = 17

    func path(in rect: CGRect) -> Path {
        let radius = min(corner, rect.height / 2, rect.width / 2)
        return Path(roundedRect: rect, cornerSize: CGSize(width: radius, height: radius), style: .circular)
    }
}

private struct BubbleView: View {
    var content: BubbleContent
    var english: Bool

    var body: some View {
        BubbleBody(content: content, english: english)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .frame(minHeight: 34)
            // Its own height, whatever it is offered: it sits in a box
            // with no height (BallStage).
            .fixedSize(horizontal: false, vertical: true)
            .background {
                Pill().fill(Color(.sRGB, red: 8 / 255, green: 8 / 255, blue: 10 / 255, opacity: 0.92))
            }
            .overlay {
                Pill().stroke(Color.white.opacity(0.16), lineWidth: 1)
                    .padding(0.5)
            }
            // One flat picture of the pill, then its shadow.
            .compositingGroup()
            .shadow(color: .black.opacity(0.4), radius: 4, y: 3)
    }
}

/// The cross on the top right corner of an answer: a click and the bubble
/// lets go of it. It sits on the outline, half out, so the answer keeps its
/// whole width, and only shows while the pointer is near the bubble.
struct BubbleClose: View {
    var lit: Bool
    var english: Bool

    static let side: CGFloat = 18
    /// From the bubble's corner to the cross's centre, each way: where
    /// the outline turns.
    static let inset: CGFloat = 5
    /// How far around the bubble the pointer brings the cross out.
    static let reach: CGFloat = 24

    var body: some View {
        Image(systemName: "xmark")
            .font(.system(size: 8, weight: .bold))
            .foregroundStyle(Color.white.opacity(lit ? 1 : 0.8))
            .frame(width: Self.side, height: Self.side)
            .background { Circle().fill(Color(.sRGB, white: lit ? 0.34 : 0.2, opacity: 1)) }
            .overlay {
                Circle().stroke(Color.white.opacity(lit ? 0.45 : 0.24), lineWidth: 1)
                    .padding(0.5)
            }
            .compositingGroup()
            .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
            .accessibilityLabel(english ? "Close the answer" : "Fermer la réponse")
            .accessibilityAddTraits(.isButton)
    }
}

/// Everything the panel shows: the ball in its corner, the bubble by it.
struct BallStage: View {
    @Environment(DialogueModel.self) private var model
    var place: BallPlace

    var body: some View {
        let metrics = BallMetrics(scale: model.settings.ballScale)
        let pill = MacShell.pill
        let talk = Self.grown(model)
        let side = talk ? metrics.talk : metrics.rest
        let widest = BallMetrics.side + metrics.rest
        // A panel open beside the ball says more than the bubble, which
        // would also lie across it. During a fluid morph we keep laying out
        // the bubble invisibly so its exact target frame is measured.
        let suppressBubble = MacShell.state.anyPanelOpen && !MacShell.state.morphing
        let content = suppressBubble
            ? nil : BallBubble.content(model, pill, room: min(PillMetrics.answerWidth, widest))
        let room = min(content?.isAnswer == true ? PillMetrics.answerWidth : BallMetrics.lineWidth, widest)
        // An answer and the workshop's line open a panel when clicked.
        let acts = content != nil && BallBubble.click(model, pill, room: room) != nil
        // Above the field when it is taller than the ball.
        let lift = 10 + pill.lift(rest: metrics.rest)
        BallView(look: model.settings.ballFrame, state: pill.isWriting ? .speaking : model.orb, cue: model.workshop.cue,
                 style: model.settings.orbStyle, palette: model.settings.orbPalette,
                 side: side, rim: metrics.rim)
            .overlay(alignment: Alignment(horizontal: place.leading ? .leading : .trailing,
                                          vertical: place.below ? .bottom : .top)) {
                if let content {
                    // A box with no height on the ball's edge: the bubble
                    // grows away from it, whatever its number of lines.
                    BubbleView(content: content, english: model.settings.lang == "en")
                        .opacity(MacShell.state.hideBubble ? 0 : 1)
                        .overlay(alignment: .topTrailing) {
                            if content.isAnswer {
                                // Its centre on the outline (`BallPlace.close`
                                // says the same place to the clicks).
                                BubbleClose(lit: pill.onClose, english: model.settings.lang == "en")
                                    .offset(x: BubbleClose.side / 2 - BubbleClose.inset,
                                            y: BubbleClose.inset - BubbleClose.side / 2)
                                    .opacity(pill.nearBubble ? 1 : 0)
                                    .animation(.easeOut(duration: 0.15), value: pill.nearBubble)
                            }
                        }
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
                            place.bubble = $0
                            place.bubbleMoved?()
                        }
                        .onAppear {
                            place.bubbleActs = acts
                            place.bubbleCloses = content.isAnswer
                        }
                        .onChange(of: acts) { _, acts in place.bubbleActs = acts }
                        .onChange(of: content.isAnswer) { _, closes in place.bubbleCloses = closes }
                        .onDisappear {
                            place.bubble = .zero
                            place.bubbleActs = false
                            place.bubbleCloses = false
                            place.bubbleMoved?()
                        }
                        .frame(width: room, alignment: place.leading ? .leading : .trailing)
                        .frame(width: widest, alignment: place.leading ? .leading : .trailing)
                        .frame(height: 0, alignment: place.below ? .top : .bottom)
                        .offset(y: place.below ? lift : -lift)
                        .transition(.opacity)
                }
            }
            .padding(.trailing, metrics.pad + BallMetrics.side)
            .padding(.bottom, metrics.pad + BallMetrics.zone)
            .frame(width: metrics.size.width, height: metrics.size.height, alignment: .bottomTrailing)
            .animation(.easeInOut(duration: 0.25), value: talk)
            .animation(.easeInOut(duration: 0.2), value: content?.kind)
            .animation(.easeOut(duration: 0.12), value: lift)
            .accessibilityLabel("Olympia, \(model.orb.word)")
    }

    /// The ball is at its dialogue size. Written to, it keeps its size at
    /// rest: the field sits against it.
    @MainActor
    static func grown(_ model: DialogueModel) -> Bool {
        model.orb.inDialogue && !model.settings.textOnly && !MacShell.pill.isOpen
    }
}

// MARK: The panel

/// A transparent panel above every window, on every desktop, that never
/// takes the keyboard. Its empty parts let clicks through.
final class BallPanel: NSPanel {
    let place = BallPlace()
    private let model: DialogueModel
    private var metrics = BallMetrics(scale: 1)

    init(model: DialogueModel) {
        self.model = model
        super.init(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        let host = BallHost(rootView: AnyView(BallStage(place: place).environment(model)))
        host.sizingOptions = []
        host.ball = self
        contentView = host
        place.bubbleMoved = { [weak self] in self?.pointerNow() }
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// Puts the ball where it was left (bottom right of the screen the first
    /// time), inside the screen.
    func settle() {
        metrics = BallMetrics(scale: model.settings.ballScale)
        let defaults = UserDefaults.standard
        var anchor: CGPoint?
        if defaults.object(forKey: "ballAnchorX") != nil {
            anchor = CGPoint(x: defaults.double(forKey: "ballAnchorX"), y: defaults.double(forKey: "ballAnchorY"))
        }
        #if DEBUG
        // OLYMPIA_TEST_BALL_AT=150,1040: the ball's corner for this launch, nothing saved.
        if let at = ProcessInfo.processInfo.environment["OLYMPIA_TEST_BALL_AT"]?.split(separator: ",").compactMap({ Double($0) }),
           at.count == 2 {
            anchor = CGPoint(x: at[0], y: at[1])
        }
        #endif
        let screen = anchor.flatMap { point in NSScreen.screens.first { $0.frame.insetBy(dx: -2, dy: -2).contains(point) } }
            ?? NSScreen.main ?? NSScreen.screens.first
        guard let area = screen?.visibleFrame else { return }
        var point = anchor ?? CGPoint(x: area.maxX - 24, y: area.minY + 24)
        point.x = min(max(point.x, area.minX + metrics.talk + 4), area.maxX - 4)
        point.y = min(max(point.y, area.minY + 4), area.maxY - metrics.talk - 4)
        setFrame(NSRect(x: point.x - metrics.anchor.x, y: point.y - metrics.anchor.y,
                        width: metrics.size.width, height: metrics.size.height), display: true)
        place.below = point.y + metrics.talk + BallMetrics.zone > area.maxY
        place.leading = point.x - metrics.rest / 2 < area.midX
    }

    /// Where the ball is on the screen, at rest.
    var restRect: NSRect {
        NSRect(x: frame.minX + metrics.anchor.x - metrics.rest, y: frame.minY + metrics.anchor.y,
               width: metrics.rest, height: metrics.rest)
    }

    /// Where the ball is on the screen, at its dialogue size.
    var dialogueRect: NSRect {
        NSRect(x: frame.minX + metrics.anchor.x - metrics.talk, y: frame.minY + metrics.anchor.y,
               width: metrics.talk, height: metrics.talk)
    }

    /// The ball was dragged: remember where its corner is now.
    func dropped() {
        let defaults = UserDefaults.standard
        defaults.set(Double(frame.minX + metrics.anchor.x), forKey: "ballAnchorX")
        defaults.set(Double(frame.minY + metrics.anchor.y), forKey: "ballAnchorY")
        settle()
        MacShell.shared?.ballMoved()
    }

    /// Is this point of the panel (window coordinates) on the ball?
    func ballContains(_ point: NSPoint) -> Bool {
        let side = BallStage.grown(model) ? metrics.talk : metrics.rest
        let center = CGPoint(x: metrics.anchor.x - side / 2, y: metrics.anchor.y + side / 2)
        return hypot(point.x - center.x, point.y - center.y) <= side / 2 + 2
    }

    /// Is this point of the panel (window coordinates) on the bubble?
    func bubbleContains(_ point: NSPoint) -> Bool {
        !place.bubble.isEmpty && place.bubble.contains(CGPoint(x: point.x, y: frame.height - point.y))
    }

    /// Is this point of the panel (window coordinates) on the bubble or
    /// close enough to bring the cross of an answer out?
    func bubbleNear(_ point: NSPoint) -> Bool {
        !place.bubble.isEmpty && place.bubble.insetBy(dx: -BubbleClose.reach, dy: -BubbleClose.reach)
            .contains(CGPoint(x: point.x, y: frame.height - point.y))
    }

    /// Is this point of the panel (window coordinates) on the cross of an
    /// answer? A little wider than it is drawn: it is small. Only while
    /// the cross shows: hidden, its place is the bubble's again.
    func closeContains(_ point: NSPoint) -> Bool {
        MacShell.pill.nearBubble && !place.close.isEmpty
            && place.close.insetBy(dx: -4, dy: -4).contains(CGPoint(x: point.x, y: frame.height - point.y))
    }

    /// A click on the ball, or the global key. Text only: it opens the
    /// field, takes the keyboard back to it, or closes it; while she speaks
    /// it still cuts her off.
    func clicked() {
        if model.settings.textOnly, model.dialogue.orb != .speaking {
            MacShell.shared?.togglePill()
        } else {
            model.orbTapped()
        }
    }

    /// A click on the bubble. On an answer, short or cut short: the
    /// Conversation panel, where the whole thread is. On the workshop's
    /// line: the workshop panel, where the tool it speaks of is.
    func bubbleClicked() {
        guard place.bubbleActs else { return }
        switch BallBubble.click(model, MacShell.pill, room: place.bubble.width) {
        case .conversation: MacShell.shared?.switchPillToConversation()
        case .workshop: MacShell.state.workshopOpen = true
        case nil: break
        }
    }

    /// A click on the cross of an answer: it leaves the bubble at once,
    /// and opens nothing.
    func closeClicked() {
        MacShell.pill.dismiss()
    }

    /// Context menu shown on right-click (or Control-click) on the ball.
    func contextMenu() -> NSMenu {
        OrbContextMenu.build(for: model)
    }

    #if DEBUG
    /// `OLYMPIA_TEST_PILL_HOVER`: the pointer is where the launch says.
    static var pointerFrozen = false
    #endif

    /// The pointer moved over the panel (nil: it left).
    func pointer(_ point: NSPoint?) {
        #if DEBUG
        if Self.pointerFrozen {
            fputs("OLYMPIA pointer \(point.map { "\($0)" } ?? "left") ball=\(point.map(ballContains) ?? false)\n", stderr)
            return
        }
        #endif
        let pill = MacShell.pill
        let onBall = point.map(ballContains) ?? false
        // First: the cross only takes the pointer once it shows.
        let near = point.map(bubbleNear) ?? false
        if pill.nearBubble != near { pill.nearBubble = near }
        let onClose = point.map(closeContains) ?? false
        // The cross is part of the bubble: the answer stays under it too.
        let onBubble = onClose || (point.map(bubbleContains) ?? false)
        if pill.onBall != onBall { pill.onBall = onBall }
        if pill.onBubble != onBubble { pill.onBubble = onBubble }
        if pill.onClose != onClose { pill.onClose = onClose }
    }
}

extension BallPanel {
    /// The bubble came, went or moved under a pointer that did not: look
    /// where the pointer is.
    func pointerNow() {
        let at = convertPoint(fromScreen: NSEvent.mouseLocation)
        pointer(NSRect(origin: .zero, size: frame.size).contains(at) ? at : nil)
    }
}

/// Tells a click from a drag: under four points of travel it is a click.
final class BallHost: NSHostingView<AnyView> {
    weak var ball: BallPanel?
    private var start = NSPoint.zero
    private var origin = NSPoint.zero
    private var dragging = false
    private var onBall = true
    private var onClose = false
    private var hoverArea: NSTrackingArea?

    required init(rootView: AnyView) {
        super.init(rootView: rootView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let inWindow = superview?.convert(point, to: nil) ?? point
        guard let ball else { return nil }
        if ball.ballContains(inWindow) { return self }
        // An answer or the workshop's line in the bubble takes clicks too,
        // and so does the cross on an answer's corner, which reaches a
        // little out of the bubble; nothing else does.
        if ball.closeContains(inWindow) { return self }
        return ball.place.bubbleActs && ball.bubbleContains(inWindow) ? self : nil
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Where the pointer is, for the hint under it and the answer that
    /// stays while it is read. The panel never has the keyboard, hence
    /// `activeAlways`.
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited, .mouseMoved],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        ball?.pointer(event.locationInWindow)
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        ball?.pointer(event.locationInWindow)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        ball?.pointer(nil)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let ball, ball.ballContains(event.locationInWindow) else { return nil }
        return ball.contextMenu()
    }

    override func rightMouseDown(with event: NSEvent) {
        if let menu = menu(for: event) {
            NSMenu.popUpContextMenu(menu, with: event, for: self)
        } else {
            super.rightMouseDown(with: event)
        }
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control), let menu = menu(for: event) {
            NSMenu.popUpContextMenu(menu, with: event, for: self)
            return
        }
        onBall = ball?.ballContains(event.locationInWindow) ?? true
        onClose = !onBall && ball?.closeContains(event.locationInWindow) == true
        start = NSEvent.mouseLocation
        origin = window?.frame.origin ?? .zero
        dragging = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard onBall else { return }
        let now = NSEvent.mouseLocation
        let (dx, dy) = (now.x - start.x, now.y - start.y)
        if !dragging, hypot(dx, dy) > 4 { dragging = true }
        if dragging {
            window?.setFrameOrigin(NSPoint(x: origin.x + dx, y: origin.y + dy))
            MacShell.shared?.ballMoved()
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard onBall else {
            if onClose {
                // Pressed on the cross: it closes if let go there, and a
                // press that slid off it does nothing.
                if ball?.closeContains(event.locationInWindow) == true { ball?.closeClicked() }
            } else {
                ball?.bubbleClicked()
            }
            return
        }
        if dragging {
            dragging = false
            ball?.dropped()
        } else {
            ball?.clicked()
        }
    }
}

// MARK: Orb context menu

/// `NSMenuItem` that carries its own action closure (lives as long as its menu).
@MainActor
private final class ClosureMenuItem: NSMenuItem {
    private let run: @MainActor () -> Void

    init(title: String, state: NSControl.StateValue = .off, enabled: Bool = true, action: @escaping @MainActor () -> Void) {
        self.run = action
        super.init(title: title, action: #selector(trigger), keyEquivalent: "")
        self.target = self
        self.state = state
        self.isEnabled = enabled
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func trigger() {
        run()
    }
}

/// Right-click menu on the floating orb: quick access to Conversation,
/// Workshop, OpenClaw mode/thread, sound/privacy controls, Settings, and Quit.
@MainActor
private enum OrbContextMenu {
    static func build(for model: DialogueModel) -> NSMenu {
        let menu = NSMenu(title: "Olympia")
        menu.autoenablesItems = false
        let settings = model.settings
        let connected = model.dialogue.isConnected

        let header = NSMenuItem(title: "Olympia · \(model.orb.word)", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        menu.addItem(.separator())

        menu.addItem(ClosureMenuItem(
            title: "Conversation",
            state: MacShell.state.conversationOpen ? .on : .off
        ) {
            if MacShell.state.conversationOpen {
                MacShell.state.conversationOpen = false
            } else {
                MacShell.shared?.switchPillToConversation()
            }
        })

        let writeTitle = settings.openclawMode == .direct ? "Écrire à OpenClaw…" : "Écrire à Olympia…"
        menu.addItem(ClosureMenuItem(
            title: writeTitle,
            enabled: settings.textOnly || connected
        ) {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(120))
                MacShell.shared?.openPill()
            }
        })

        let workshopTitle: String = switch model.workshop.cue {
        case .none: "Atelier"
        case .building: "Atelier (construction en cours)"
        case .ready:
            {
                let count = model.workshop.state?.ready.count ?? 1
                return count > 1 ? "Atelier (\(count) outils prêts)" : "Atelier (1 outil prêt)"
            }()
        }
        menu.addItem(ClosureMenuItem(
            title: workshopTitle,
            state: MacShell.state.workshopOpen ? .on : .off
        ) {
            MacShell.state.workshopOpen.toggle()
        })

        menu.addItem(.separator())

        // OpenClaw quick switcher (mode + thread + /new reset)
        let ocItem = NSMenuItem(title: "OpenClaw", action: nil, keyEquivalent: "")
        let ocMenu = NSMenu(title: "OpenClaw")
        ocMenu.autoenablesItems = false
        for mode in OpenClawMode.allCases {
            ocMenu.addItem(ClosureMenuItem(
                title: mode.title,
                state: settings.openclawMode == mode ? .on : .off
            ) {
                settings.openclawMode = mode
            })
        }
        ocMenu.addItem(.separator())
        for session in OpenClawSession.allCases {
            ocMenu.addItem(ClosureMenuItem(
                title: session.title,
                state: settings.openclawSession == session ? .on : .off
            ) {
                settings.openclawSession = session
            })
        }
        ocMenu.addItem(.separator())
        ocMenu.addItem(ClosureMenuItem(
            title: "Nouveau fil éphémère",
            enabled: connected
        ) {
            model.send("/new")
        })
        ocItem.submenu = ocMenu
        menu.addItem(ocItem)

        menu.addItem(ClosureMenuItem(
            title: "Voix",
            state: model.soundOn ? .on : .off
        ) {
            model.toggleSound()
        })

        if !settings.textOnly {
            menu.addItem(ClosureMenuItem(
                title: "Micro",
                state: model.micOn ? .on : .off
            ) {
                model.toggleMic()
            })
        }

        if model.orb == .speaking {
            menu.addItem(ClosureMenuItem(title: "Couper la parole") {
                model.orbTapped()
            })
        }

        if model.dialogue.onHold {
            menu.addItem(ClosureMenuItem(title: "Réveiller (fin du mode privé)") {
                model.wake()
            })
        } else {
            menu.addItem(ClosureMenuItem(title: "Chut (mode privé)", enabled: connected) {
                model.hush()
            })
        }

        menu.addItem(.separator())

        menu.addItem(ClosureMenuItem(title: "Afficher la fenêtre") {
            MacShell.shared?.showWindow()
        })
        menu.addItem(ClosureMenuItem(title: "Réglages…") {
            model.showSettings = true
        })

        if model.orb == .offline || model.orb == .error {
            menu.addItem(ClosureMenuItem(title: "Se connecter") {
                model.connect()
            })
        } else {
            menu.addItem(ClosureMenuItem(title: "Déconnecter") {
                model.disconnect()
            })
        }

        menu.addItem(.separator())

        menu.addItem(ClosureMenuItem(title: "Quitter Olympia") {
            NSApp.terminate(nil)
        })

        return menu
    }
}

// MARK: The menu bar

/// The picture in the menu bar. `orb`: the ribbon orb in small, three rings
/// of light in the state's colours over the pool of light, spread as the
/// orb's ribbons are in that state (one tight band while it thinks, a wide
/// sweep while it listens). `dot`: the state's colour; a ring when there is
/// no session, half full while one opens.
@MainActor
enum BallDot {
    private struct Key: Hashable {
        var state: OrbState
        var style: MenuBarIcon
        var palette: OrbPalette
    }

    private static var cache: [Key: NSImage] = [:]

    static func image(_ state: OrbState, style: MenuBarIcon = .orb, palette: OrbPalette = .sphere) -> NSImage {
        let key = Key(state: state, style: style, palette: style == .dot ? .sphere : palette)
        if let image = cache[key] { return image }
        let image = style == .dot ? dot(state) : orb(state, palette)
        image.isTemplate = false
        cache[key] = image
        return image
    }

    /// Each ring: how far it turns, its share of the state's spread, its
    /// width and how solid it is.
    private static let rings: [(turn: Double, share: Double, width: Double, alpha: Double)] = [
        (-0.62, 1.0, 1.35, 1.0), (0.46, 0.8, 1.15, 0.9), (1.42, 0.62, 0.95, 0.8),
    ]

    private static func orb(_ state: OrbState, _ palette: OrbPalette) -> NSImage {
        let look = OrbLook.of(state, palette: palette)
        // The orb's colours are made for a black ground. A menu bar is light
        // or dark with the wallpaper: keep the hue, bring the darkest ones up
        // and the palest ones down so the rings read on both.
        func tuned(_ color: OrbColor) -> OrbColor {
            let light = 0.3 * color.r + 0.59 * color.g + 0.11 * color.b
            if light < 0.34 { return color.mixed(with: look.highlight, 0.55) }
            if light > 0.74 { return color.mixed(with: look.ribbonA, 0.35) }
            return color
        }
        func cg(_ color: OrbColor, _ alpha: Double = 1) -> CGColor {
            CGColor(srgbRed: color.r, green: color.g, blue: color.b, alpha: alpha)
        }
        let a = tuned(look.ribbonA), b = tuned(look.ribbonB), hot = tuned(look.highlight)
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        return NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            let centre = CGPoint(x: rect.midX, y: rect.midY)
            let radius = 6.7
            let live = state != .offline

            // The pool of light at the bottom of the sphere. One colour that
            // fades out: fading toward the orb's dark pool leaves a grey
            // smudge on a light menu bar.
            let glow = look.pool.mixed(with: b, 0.5)
            if live, let pool = CGGradient(colorsSpace: space, colors: [
                cg(glow, 0.55 * min(1, look.glow)), cg(glow, 0),
            ] as CFArray, locations: [0, 1]) {
                context.saveGState()
                context.addEllipse(in: CGRect(x: centre.x - radius, y: centre.y - radius, width: 2 * radius, height: 2 * radius))
                context.clip()
                context.drawRadialGradient(pool, startCenter: CGPoint(x: centre.x, y: centre.y - radius * 0.5), startRadius: 0,
                                           endCenter: CGPoint(x: centre.x, y: centre.y - radius * 0.35), endRadius: radius * 1.15,
                                           options: [])
                context.restoreGState()
            }

            // Embers while it works: three as it thinks, two as it speaks.
            if look.embers > 0.5 {
                context.setFillColor(CGColor(srgbRed: 1, green: 0.78, blue: 0.36, alpha: 0.95))
                for (x, y, size) in [(-1.7, -0.6, 1.0), (1.3, 0.7, 0.9), (0.2, -2.3, 0.8)].prefix(look.embers > 0.8 ? 3 : 2) {
                    context.fillEllipse(in: CGRect(x: centre.x + x - size / 2, y: centre.y + y - size / 2, width: size, height: size))
                }
            }

            // The rings, the back one first.
            for (index, ring) in rings.enumerated().reversed() {
                if !live && index > 0 { continue }
                let flat = 1 - 0.62 * look.spread * ring.share
                var turn = CGAffineTransform(translationX: centre.x, y: centre.y).rotated(by: ring.turn)
                let ellipse = CGPath(ellipseIn: CGRect(x: -radius, y: -radius * flat, width: 2 * radius, height: 2 * radius * flat),
                                     transform: &turn)
                let band = ellipse.copy(strokingWithWidth: live ? ring.width : 1.2, lineCap: .round, lineJoin: .round, miterLimit: 4)
                let from = index == 1 ? b : a
                let to = index == 0 ? b : (index == 1 ? a : hot)
                // Its light.
                context.saveGState()
                context.setShadow(offset: .zero, blur: 1.5, color: cg(from, live ? 0.45 * min(1, look.glow) : 0))
                context.setFillColor(cg(from, ring.alpha))
                context.addPath(band)
                context.fillPath()
                context.restoreGState()
                // Its colours, running along it.
                if let run = CGGradient(colorsSpace: space, colors: [cg(from, ring.alpha), cg(to, ring.alpha)] as CFArray,
                                        locations: [0, 1]) {
                    context.saveGState()
                    context.addPath(band)
                    context.clip()
                    let along = CGPoint(x: cos(ring.turn) * radius, y: sin(ring.turn) * radius)
                    context.drawLinearGradient(run, start: CGPoint(x: centre.x - along.x, y: centre.y - along.y),
                                               end: CGPoint(x: centre.x + along.x, y: centre.y + along.y),
                                               options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
                    context.restoreGState()
                }
            }
            return true
        }
    }

    private static func dot(_ state: OrbState) -> NSImage {
        let color = NSColor(srgbRed: state.signal.r, green: state.signal.g, blue: state.signal.b, alpha: 1)
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
            let dot = NSBezierPath(ovalIn: rect.insetBy(dx: 4.25, dy: 4.25))
            dot.lineWidth = 1.5
            switch state {
            case .offline, .error:
                break
            case .opening:
                color.withAlphaComponent(0.45).setFill()
                dot.fill()
            default:
                color.setFill()
                dot.fill()
            }
            color.setStroke()
            dot.stroke()
            return true
        }
        return image
    }
}

/// The dot's menu: what the window's round buttons do, the ball's look, and
/// the way to the window.
struct BallMenu: View {
    @Environment(DialogueModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let _ = MacShell.adopt(openWindow)
        let settings = model.settings
        let connected = model.dialogue.isConnected

        Text("Olympia · \(model.orb.word)")
        Divider()
        if model.orb == .offline || model.orb == .error {
            Button("Se connecter") { model.connect() }
        } else {
            if model.orb == .speaking {
                Button("Couper la parole") { model.orbTapped() }
            }
            Button("Déconnecter") { model.disconnect() }
        }
        Toggle("Micro", isOn: Binding(get: { model.micOn && !settings.textOnly }, set: { _ in model.toggleMic() }))
            .disabled(settings.textOnly)
        Toggle("Voix", isOn: Binding(get: { model.soundOn }, set: { _ in model.toggleSound() }))
        Toggle("Texte seul (sans micro)", isOn: Binding(get: { settings.textOnly }, set: { model.setTextOnly($0) }))
        Button("Écrire à Olympia…") {
            // Once the menu has closed and given the keyboard back.
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(200))
                MacShell.shared?.openPill()
            }
        }
        .disabled(!settings.textOnly && !connected)
        if model.dialogue.onHold {
            Button("Réveiller (fin du mode privé)") { model.wake() }
        } else {
            Button("Chut (mode privé)") { model.hush() }
                .disabled(!connected)
        }
        Picker("Langue", selection: Binding(get: { settings.lang }, set: { model.setLanguage($0) })) {
            Text("Français").tag("fr")
            Text("English").tag("en")
        }
        .pickerStyle(.menu)
        Divider()
        // Each in a panel of its own beside the ball; a tick while it is open.
        Toggle("Conversation", isOn: Binding(get: { MacShell.state.conversationOpen },
                                             set: { open in
                                                 if open {
                                                     MacShell.shared?.switchPillToConversation()
                                                 } else {
                                                     MacShell.state.conversationOpen = false
                                                 }
                                             }))
        Toggle(workshopTitle, isOn: Binding(get: { MacShell.state.workshopOpen },
                                            set: { MacShell.state.workshopOpen = $0 }))
        Divider()
        Picker("Cadre", selection: Binding(get: { settings.ballFrame }, set: { settings.ballFrame = $0 })) {
            ForEach(BallFrame.allCases) { Text($0.title).tag($0) }
        }
        .pickerStyle(.menu)
        Picker("Animation", selection: Binding(get: { settings.orbStyle }, set: { settings.orbStyle = $0 })) {
            ForEach(OrbStyle.allCases) { Text($0.title).tag($0) }
        }
        .pickerStyle(.menu)
        if settings.orbStyle.hasPalettes {
            Picker("Couleurs", selection: Binding(get: { settings.orbPalette }, set: { settings.orbPalette = $0 })) {
                Text("Sphère").tag(OrbPalette.sphere)
                Text("Olympia").tag(OrbPalette.olympia)
            }
            .pickerStyle(.menu)
        }
        #if DEBUG
        Menu("Aperçu") {
            Button("Retour au réel") { model.clearPreview() }
            Divider()
            ForEach(Array(MacCommands.states.enumerated()), id: \.offset) { _, state in
                Button(state.title) {
                    model.applyPreviewHooks(["OLYMPIA_TEST_STATE": state.state.rawValue, "OLYMPIA_TEST_AMPLITUDE": "0.8"])
                }
            }
            Divider()
            Button("Atelier : construction") { model.applyPreviewHooks(["OLYMPIA_TEST_WORKSHOP": "building"]) }
            Button("Atelier : outil prêt") { model.applyPreviewHooks(["OLYMPIA_TEST_WORKSHOP": "ready"]) }
            Button("Atelier : rien") { model.workshop.unfreeze() }
        }
        #endif
        Divider()
        Button("Afficher la fenêtre") { MacShell.shared?.showWindow() }
        Button("Réglages…") { model.showSettings = true }
            .keyboardShortcut(",", modifiers: .command)
        Divider()
        Button("Quitter Olympia") { NSApp.terminate(nil) }
            .keyboardShortcut("q", modifiers: .command)
    }

    private var workshopTitle: String {
        switch model.workshop.cue {
        case .none: return "Atelier"
        case .building: return "Atelier (construction en cours)"
        case .ready:
            let count = model.workshop.state?.ready.count ?? 1
            return count > 1 ? "Atelier (\(count) outils prêts)" : "Atelier (1 outil prêt)"
        }
    }
}

/// Lives in a scene only to hand the shell the way to open the window.
struct WindowOpener: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let _ = MacShell.adopt(openWindow)
        Color.clear.frame(width: 0, height: 0)
    }
}

/// The same, among the window's menu commands: it draws nothing.
struct CommandOpener: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let _ = MacShell.adopt(openWindow)
        EmptyView()
    }
}

// MARK: The shell

/// What the Mac app is besides its window: the floating ball, and whether
/// the app shows in the Dock (only while its window is open).
@MainActor
final class MacShell: NSObject, NSApplicationDelegate {
    /// One model for the window, the ball and the menu.
    static let model = DialogueModel()
    /// What floats beside the ball.
    static let state = WidgetState()
    /// The field to write in, and the exchange it started.
    static let pill = PillModel(model: model)
    static let windowID = "main"
    private(set) static weak var shared: MacShell?
    private static var opener: (() -> Void)?

    private var panel: BallPanel?
    private var pillPanel: PillPanel?
    private var morphPanel: FluidMorphPanel?
    private var morphTask: Task<Void, Never>?
    private var floating: [FloatingPanel.Kind: FloatingPanel] = [:]
    private var hotKeySet = false
    private var workshopVisible = false
    private var observers: [NSObjectProtocol] = []
    private var model: DialogueModel { Self.model }

    /// A view inside a scene gives the shell the action that opens the window.
    static func adopt(_ action: OpenWindowAction) {
        opener = { action(id: windowID) }
    }

    #if DEBUG
    /// `OLYMPIA_TEST_DOTS=/path/to.png`: write every menu-bar picture
    /// (`to.png` enlarged, `to-2x.png` at the screen's size) and quit before
    /// anything is shown, so it can run beside the app someone is using.
    func applicationWillFinishLaunching(_ notification: Notification) {
        guard let path = ProcessInfo.processInfo.environment["OLYMPIA_TEST_DOTS"] else { return }
        for (suffix, scale) in [("", 8), ("-2x", 2)] {
            let url = URL(fileURLWithPath: path.replacingOccurrences(of: ".png", with: suffix + ".png"))
            try? MacSnapshot.dotSheet(scale: scale)?.representation(using: .png, properties: [:])?.write(to: url)
        }
        exit(0)
    }
    #endif

    func applicationDidFinishLaunching(_ notification: Notification) {
        Self.shared = self
        #if DEBUG
        model.applyTestHooks()
        // OLYMPIA_TEST_PANEL=conversation|workshop|both: floating panels open at launch.
        if let panels = ProcessInfo.processInfo.environment["OLYMPIA_TEST_PANEL"] {
            Self.state.conversationOpen = panels == "conversation" || panels == "both"
            Self.state.workshopOpen = panels == "workshop" || panels == "both"
        }
        MacSnapshot.schedule()
        #endif
        GlobalHotKey.shared.onPress = { [weak self] in self?.panel?.clicked() ?? Self.model.orbTapped() }
        let center = NotificationCenter.default
        let later: @Sendable (Notification) -> Void = { [weak self] _ in
            // After the window has finished opening or closing.
            Task { @MainActor in self?.sync() }
        }
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.willCloseNotification,
                     NSApplication.didChangeScreenParametersNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main, using: later))
        }
        watch()
        sync()
        #if DEBUG
        applyPillHooks()
        #endif
        model.connectOnLaunch()
    }

    #if DEBUG
    /// The `OLYMPIA_TEST_PILL…` switches (listed with `applyTestHooks`).
    private func applyPillHooks(_ environment: [String: String] = ProcessInfo.processInfo.environment) {
        let pill = Self.pill
        func seconds(_ key: String) -> Double? { environment[key].flatMap(Double.init) }
        // Looked at from a script, the field leaves the keyboard to whoever
        // is typing, unless the launch asks for it (OLYMPIA_TEST_PILL=key).
        PillPanel.passive = environment["OLYMPIA_TEST_PILL"] != "key"
            && environment.keys.contains { $0.hasPrefix("OLYMPIA_TEST_PILL") }
        if let scene = environment["OLYMPIA_TEST_PILL_SCENE"] {
            let made = model.pillScene(scene)
            pill.preview(turn: made.turn, open: made.open, draft: made.draft)
            sync()
        }
        if let mode = environment["OLYMPIA_TEST_PILL"] { openPill(keyboard: mode == "key") }
        if let under = environment["OLYMPIA_TEST_PILL_HOVER"] {
            BallPanel.pointerFrozen = true
            pill.onBall = under == "ball"
            pill.nearBubble = ["near", "bubble", "close"].contains(under)
            pill.onBubble = under == "bubble" || under == "close"
            pill.onClose = under == "close"
        }
        if let keys = environment["OLYMPIA_TEST_PILL_KEYS"] {
            let real = environment["OLYMPIA_TEST_PILL"] == "key"
            let needsLink = environment["OLYMPIA_TEST_SERVER"] != nil
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(seconds("OLYMPIA_TEST_PILL_KEYS_AFTER") ?? 2))
                for _ in 0..<60 where needsLink && !Self.model.dialogue.isConnected {
                    try? await Task.sleep(for: .milliseconds(250))
                }
                self?.type(keys, real: real)
                guard let after = seconds("OLYMPIA_TEST_PILL_STOP_AFTER") else { return }
                for _ in 0..<80 where !pill.busy {
                    try? await Task.sleep(for: .milliseconds(50))
                }
                try? await Task.sleep(for: .seconds(after))
                fputs(String(format: "OLYMPIA pill stop %.2f busy=\(pill.busy)\n", Date().timeIntervalSince(DialogueModel.launched)), stderr)
                pill.stop()
            }
        }
        if let after = seconds("OLYMPIA_TEST_PILL_CLOSE_AFTER") {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(after))
                pill.close()
            }
        }
        if let times = environment["OLYMPIA_TEST_BALL_CLICK_AFTER"]?.split(separator: ",").compactMap({ Double($0) }) {
            Task { @MainActor [weak self] in
                var waited = 0.0
                for time in times.sorted() {
                    try? await Task.sleep(for: .seconds(time - waited))
                    waited = time
                    self?.panel?.clicked()
                    try? await Task.sleep(for: .milliseconds(150))
                    waited += 0.15
                    fputs("OLYMPIA ball clicked at \(time): \(self?.pillNotes() ?? "-")\n", stderr)
                }
            }
        }
        if let after = seconds("OLYMPIA_TEST_PILL_CLICK_AFTER") {
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(after))
                self?.panel?.bubbleClicked()
            }
        }
        // OLYMPIA_TEST_PILL_PRESS_AFTER=3: a press of the mouse button sent
        // to the ball's panel, without the pointer. OLYMPIA_TEST_PILL_PRESS
        // says where: cross (the cross of the answer, by default), bubble
        // (the middle of the bubble), slide (down on the cross, up on the
        // middle of the bubble).
        if let after = seconds("OLYMPIA_TEST_PILL_PRESS_AFTER") {
            let what = environment["OLYMPIA_TEST_PILL_PRESS"] ?? "cross"
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(after))
                guard let ball = self?.panel else { return }
                func inWindow(_ rect: CGRect) -> NSPoint { NSPoint(x: rect.midX, y: ball.frame.height - rect.midY) }
                let (cross, middle) = (inWindow(ball.place.close), inWindow(ball.place.bubble))
                let down = what == "bubble" ? middle : cross
                let up = what == "cross" ? cross : middle
                func event(_ type: NSEvent.EventType, _ at: NSPoint) -> NSEvent? {
                    NSEvent.mouseEvent(with: type, location: at, modifierFlags: [],
                                       timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: ball.windowNumber,
                                       context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
                }
                let taker = ball.contentView?.hitTest(down)
                if let taker, let press = event(.leftMouseDown, down), let release = event(.leftMouseUp, up) {
                    taker.mouseDown(with: press)
                    taker.mouseUp(with: release)
                }
                try? await Task.sleep(for: .milliseconds(400))
                let state = Self.state
                fputs("OLYMPIA press \(what) down=\(down) up=\(up) taken=\(taker != nil) "
                    + "conversation=\(state.conversationOpen) workshop=\(state.workshopOpen) after: \(self?.pillNotes() ?? "-")\n", stderr)
            }
        }
    }

    /// Types in the field. `real`: as key presses through the app, which
    /// only reach the field when it has the keyboard; else straight into
    /// the text view, without taking the keyboard from whoever is typing.
    private func type(_ keys: String, real: Bool) {
        guard let editor = Self.pill.editor as? PillTextView, let window = pillPanel else {
            fputs("OLYMPIA pill: no field to type in\n", stderr)
            return
        }
        func event(_ characters: String, code: UInt16, shift: Bool) -> NSEvent? {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: shift ? .shift : [],
                             timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                             context: nil, characters: characters, charactersIgnoringModifiers: characters,
                             isARepeat: false, keyCode: code)
        }
        var shift = false
        for character in keys {
            switch character {
            case "⇧":
                shift = true
                continue
            case "↩":
                let press = event("\r", code: 36, shift: shift)
                if real, let press { NSApp.sendEvent(press) } else {
                    editor.lastKey = press
                    editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
                }
            case "⎋":
                let press = event("\u{1B}", code: 53, shift: false)
                if real, let press { NSApp.sendEvent(press) } else {
                    editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
                }
            default:
                if real, let press = event(String(character), code: 0, shift: false) { NSApp.sendEvent(press) } else {
                    editor.insertText(String(character), replacementRange: editor.selectedRange())
                }
            }
            shift = false
        }
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "-"
        fputs("OLYMPIA pill typed real=\(real) key=\(window.isKeyWindow) first=\(window.firstResponder === editor) front=\(front) "
            + "field=\"\(editor.string)\" lines=\(Self.pill.lines) open=\(Self.pill.isOpen)\n", stderr)
    }

    /// What the pill and the bubble hold, for the snapshot's notes.
    func pillNotes() -> String {
        let pill = Self.pill
        let content = BallBubble.content(model, pill, room: PillMetrics.answerWidth).map { "\($0)" } ?? "-"
        let front = NSWorkspace.shared.frontmostApplication
        return "active=\(NSApp.isActive) front=\(front?.bundleIdentifier ?? "-")/\(front?.processIdentifier ?? 0) me=\(ProcessInfo.processInfo.processIdentifier) "
            + "open=\(pill.isOpen) key=\(pillPanel?.isKeyWindow ?? false) lines=\(pill.lines) busy=\(pill.busy) "
            + "writing=\(pill.isWriting) orb=\(model.orb.rawValue) draft=\"\(pill.draft)\" bubble=\(content) "
            + "bubbleRect=\(panel?.place.bubble ?? .zero) cross=\(panel?.place.close ?? .zero) ball=\(panel?.restRect ?? .zero) pill=\(pillPanel?.frame ?? .zero)"
    }
    #endif

    /// Runs `sync` again whenever something it reads has changed.
    private func watch() {
        withObservationTracking {
            _ = model.settings.widgetOn
            _ = model.settings.ballScale
            _ = model.showSettings
            _ = model.certificateToApprove
            _ = model.workshop.showSheet
            _ = model.settings.hotKey
            _ = Self.pill.isOpen
            _ = Self.state.conversationOpen
            _ = Self.state.workshopOpen
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.sync()
                self?.watch()
            }
        }
    }

    private var mainWindow: NSWindow? {
        NSApp.windows.first { $0.identifier?.rawValue.hasPrefix(Self.windowID) == true && !($0 is NSPanel) }
    }

    private var windowShown: Bool {
        guard let window = mainWindow else { return false }
        return window.isVisible || window.isMiniaturized
    }

    private func sync() {
        let widget = model.settings.widgetOn
        if widget {
            if panel == nil { panel = BallPanel(model: model) }
            panel?.settle()
            panel?.orderFrontRegardless()
        } else {
            panel?.orderOut(nil)
            panel = nil
            pillPanel?.orderOut(nil)
            pillPanel = nil
        }
        // The panels beside the ball go with it.
        let state = Self.state
        // So does the field, and it makes way for the conversation, which
        // opens where it is and has a field of its own (held open while a
        // fluid morph measures its target frame).
        if Self.pill.isOpen, !widget || (state.conversationOpen && !state.morphing) { Self.pill.close() }
        showPill()
        if !widget, state.anyPanelOpen {
            state.conversationOpen = false
            state.workshopOpen = false
        }
        float(.conversation, open: state.conversationOpen)
        float(.workshop, open: state.workshopOpen)
        if model.workshop.showPanel != state.workshopOpen { model.workshop.showPanel = state.workshopOpen }
        // The key that works everywhere, with or without the ball.
        if !hotKeySet || GlobalHotKey.shared.current != model.settings.hotKey {
            hotKeySet = true
            state.hotKeyRefused = !GlobalHotKey.shared.take(model.settings.hotKey)
        }
        // Settings, the workshop and the certificate question are sheets of
        // the window: asking for one opens it.
        if model.showSettings || model.certificateToApprove != nil || model.workshop.showSheet, !windowShown {
            showWindow()
        }
        // The workshop is watched while there is something to show it on.
        let visible = widget || windowShown
        if visible != workshopVisible {
            workshopVisible = visible
            model.workshop.setVisible(visible)
        }
        // In the Dock, with its own menus, only while the window is open.
        let policy: NSApplication.ActivationPolicy = widget && !windowShown ? .accessory : .regular
        if NSApp.activationPolicy() != policy {
            NSApp.setActivationPolicy(policy)
            if policy == .regular { NSApp.activate(ignoringOtherApps: true) }
        }
    }

    /// Shows or hides one of the panels that float beside the ball. It is
    /// put beside the ball each time it opens, then stays where it is dragged.
    private func float(_ kind: FloatingPanel.Kind, open: Bool) {
        guard open, let ball = panel else {
            floating[kind]?.orderOut(nil)
            return
        }
        let shown = floating[kind] ?? FloatingPanel(kind: kind, model: model, state: Self.state)
        floating[kind] = shown
        guard !shown.isVisible else { return }
        let other = floating.first { $0.key != kind && $0.value.isVisible }?.value
        if let area = (ball.screen ?? NSScreen.main)?.visibleFrame {
            shown.place(beside: ball.dialogueRect, in: area, past: other.map { $0.frame.width + 14 } ?? 0)
        }
        shown.alphaValue = (kind == .conversation && Self.state.hideConversation) ? 0 : 1
        shown.orderFrontRegardless()
        clearField()
    }

    /// The workshop panel and the field can be open together (the
    /// conversation closes the field): the panel makes way for the field,
    /// whichever of the two opened last.
    private func clearField() {
        guard Self.pill.isOpen, let field = pillPanel, field.isVisible, let ball = panel,
              let shown = floating[.workshop], shown.isVisible,
              let area = (ball.screen ?? NSScreen.main)?.visibleFrame else { return }
        shown.makeWay(for: field.frame.insetBy(dx: PillMetrics.margin, dy: PillMetrics.margin),
                      ball: ball.dialogueRect, in: area)
    }

    /// Shows the field against the ball, or hides it.
    private func showPill() {
        let pill = Self.pill
        guard pill.isOpen, let ball = panel else {
            pillPanel?.orderOut(nil)
            return
        }
        let shown = pillPanel ?? PillPanel(model: model, pill: pill, place: ball.place)
        pillPanel = shown
        shown.place(beside: ball.restRect, leading: ball.place.leading, below: ball.place.below)
        if !shown.isVisible {
            shown.orderFrontRegardless()
            clearField()
        }
        if pill.wantsKeyboard {
            pill.wantsKeyboard = false
            shown.takeKeyboard()
        }
    }

    /// Opens the field and gives it the keyboard.
    func openPill(keyboard: Bool = true) {
        guard panel != nil else { return }
        if Self.state.conversationOpen { return typeInConversation() }
        Self.pill.wantsKeyboard = keyboard
        Self.pill.open()
        sync()
    }

    /// Closes the floating Conversation panel and opens the pill showing the
    /// latest exchange in the bubble, with a fluid metaball split transition.
    func switchConversationToPill() {
        guard let ball = panel else { return }
        let convFrame = floating[.conversation]?.frame
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || convFrame == nil {
            Self.state.conversationOpen = false
            float(.conversation, open: false)
            Self.pill.showLatestTurn()
            Self.pill.wantsKeyboard = true
            Self.pill.open()
            sync()
            return
        }
        guard let startConv = convFrame else { return }
        cancelMorph()

        // Stage the real pill + bubble invisibly while keeping Conversation on
        // screen for one layout frame (~20 ms) so BallStage reports the exact
        // target bubble geometry with zero blank-frame flicker.
        Self.state.morphing = true
        Self.state.hideBubble = true
        Self.state.hidePill = true
        Self.pill.showLatestTurn()
        Self.pill.wantsKeyboard = false
        Self.pill.open()
        sync()

        let pillScreen = pillCapsuleScreenRect(for: ball)

        morphTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(25))
            guard !Task.isCancelled, let self, let ball = self.panel else { return }
            let bubbleScreen = self.bubbleScreenRect(for: ball)
            self.runFluidMorph(
                direction: .split,
                conversationScreen: startConv,
                bubbleScreen: bubbleScreen,
                pillScreen: pillScreen
            ) {
                // Snap both bubble and pill to 100% solid + focused BEHIND the
                // still-opaque overlay (which sits at statusBar + 1), so the
                // overlay dissolves cleanly with zero fade dip or focus flash.
                Self.state.hideBubble = false
                Self.state.hidePill = false
                self.pillPanel?.takeKeyboard()
            } finish: {
                Self.state.morphing = false
            }
            // Overlay now covers startConv identically: hide Conversation behind it.
            Self.state.conversationOpen = false
            self.float(.conversation, open: false)
        }
    }

    /// Expands the pill + bubble into the floating Conversation panel with a
    /// reverse fluid metaball merge transition.
    func switchPillToConversation() {
        guard let ball = panel else {
            Self.state.conversationOpen = true
            return
        }
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            Self.state.conversationOpen = true
            return
        }
        cancelMorph()

        let bubbleScreen = bubbleScreenRect(for: ball)
        let pillWasOpen = Self.pill.isOpen
        let pillScreen = pillWasOpen ? pillCapsuleScreenRect(for: ball) : (bubbleScreen ?? ball.restRect)

        // Prepare Conversation invisibly so we get its exact target screen frame.
        Self.state.morphing = true
        Self.state.hideConversation = true
        Self.state.conversationOpen = true
        sync()

        guard let convPanel = floating[.conversation] else {
            cancelMorph()
            return
        }
        let targetConv = convPanel.frame
        convPanel.alphaValue = 0

        runFluidMorph(
            direction: .merge,
            conversationScreen: targetConv,
            bubbleScreen: bubbleScreen,
            pillScreen: pillScreen
        ) {
            // Make the real Conversation panel 100% solid behind the still-opaque
            // morph overlay, so the overlay dissolves straight into the panel with
            // zero brightness dip or blink.
            Self.state.hideConversation = false
            convPanel.alphaValue = 1
        } finish: {
            convPanel.alphaValue = 1
            Self.pill.close()
            Self.state.morphing = false
            Self.state.hideBubble = false
            Self.state.hidePill = false
            self.sync()
        }
        // Overlay now covers bubble + pill identically: hide them behind it.
        Self.state.hideBubble = true
        Self.state.hidePill = true
    }

    private func pillCapsuleScreenRect(for ball: BallPanel) -> NSRect {
        let rest = ball.restRect
        let x = ball.place.leading
            ? rest.maxX + PillMetrics.gap
            : rest.minX - PillMetrics.gap - PillMetrics.width
        let height = PillMetrics.height(lines: Self.pill.lines)
        let y = ball.place.below
            ? rest.midY + PillMetrics.base / 2 - height
            : rest.midY - PillMetrics.base / 2
        return NSRect(x: x, y: y, width: PillMetrics.width, height: height)
    }

    private func bubbleScreenRect(for ball: BallPanel) -> NSRect? {
        let b = ball.place.bubble
        guard !b.isEmpty else { return nil }
        return NSRect(
            x: ball.frame.minX + b.minX,
            y: ball.frame.maxY - b.maxY,
            width: b.width,
            height: b.height
        )
    }

    private func runFluidMorph(
        direction: FluidMorphModel.Direction,
        conversationScreen: NSRect,
        bubbleScreen: NSRect?,
        pillScreen: NSRect,
        reveal: @escaping @MainActor () -> Void,
        finish: @escaping @MainActor () -> Void
    ) {
        var union = conversationScreen.union(pillScreen)
        if let bubbleScreen { union = union.union(bubbleScreen) }
        let overlayFrame = union.insetBy(dx: -40, dy: -40)
        let duration: TimeInterval = 0.44
        let morphModel = FluidMorphModel(
            direction: direction,
            overlayFrame: overlayFrame,
            conversationScreen: conversationScreen,
            bubbleScreen: bubbleScreen,
            pillScreen: pillScreen,
            duration: duration
        )
        let overlay = FluidMorphPanel(model: morphModel)
        morphPanel?.orderOut(nil)
        morphPanel = overlay
        overlay.orderFrontRegardless()

        morphTask = Task { @MainActor [weak self] in
            // Reveal target UI at 80% while the overlay is still 100% opaque
            // (overlay dissolves from 84% to 100%), so there is never an opacity gap.
            try? await Task.sleep(for: .milliseconds(Int(duration * 800)))
            guard !Task.isCancelled else { return }
            reveal()
            try? await Task.sleep(for: .milliseconds(Int(duration * 230)))
            guard !Task.isCancelled, let self else { return }
            self.morphPanel?.orderOut(nil)
            self.morphPanel = nil
            finish()
        }
    }

    private func cancelMorph() {
        morphTask?.cancel()
        morphTask = nil
        morphPanel?.orderOut(nil)
        morphPanel = nil
        floating[.conversation]?.alphaValue = 1
        Self.state.morphing = false
        Self.state.hideBubble = false
        Self.state.hidePill = false
        Self.state.hideConversation = false
    }

    /// A click on the ball or the global key, text only: open the field,
    /// give it the keyboard back, or close it when it has it.
    func togglePill() {
        if Self.pill.isOpen, pillPanel?.isKeyWindow == true {
            Self.pill.close()
            sync()
        } else {
            openPill()
        }
    }

    /// The conversation panel is open: its field is the one to write in.
    private func typeInConversation() {
        floating[.conversation]?.makeKey()
        Self.state.typeRequests += 1
    }

    /// The ball is being dragged, or was dropped: the field follows.
    func ballMoved() {
        showPill()
    }

    /// Opens the window, or brings it to the front.
    func showWindow(attempt: Int = 0) {
        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
        if let window = mainWindow, window.isVisible || window.isMiniaturized {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        } else if let open = Self.opener {
            open()
        } else if attempt < 20 {
            // The scenes are not up yet: a moment later they are.
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(150))
                self?.showWindow(attempt: attempt + 1)
            }
            return
        }
        NSApp.activate(ignoringOtherApps: true)
    }
}

#if DEBUG
/// `OLYMPIA_TEST_SNAPSHOT=/path/to.png` writes pictures of what the app
/// shows a few seconds after launch (`OLYMPIA_TEST_SNAPSHOT_AFTER`, 6 by
/// default), to look at the Mac app from a script (the Mac has no Device
/// MCP): the window (`to.png`), any sheet over it (`to-2.png`, …, and
/// `to-2-whole.png` when it scrolls), the
/// floating ball on a dark and on a light ground (`to-ball.png`,
/// `to-ball-light.png`), the panels beside it (`to-conversation.png`,
/// `to-workshop.png`) and the menu-bar dot (`to-menubar.png`). It also
/// lists the windows and the menus on the app's error output.
enum MacSnapshot {
    @MainActor
    static func schedule(_ environment: [String: String] = ProcessInfo.processInfo.environment) {
        guard let path = environment["OLYMPIA_TEST_SNAPSHOT"] else { return }
        // One time, or several ("3,9": files `to@3.png`, `to@9.png`, …).
        let delays = (environment["OLYMPIA_TEST_SNAPSHOT_AFTER"] ?? "6").split(separator: ",").compactMap { Double($0) }.sorted()
        let whole = path
        Task { @MainActor in
          var waited = 0.0
          for delay in delays {
            try? await Task.sleep(for: .seconds(delay - waited))
            waited = delay
            let path = delays.count > 1
                ? whole.replacingOccurrences(of: ".png", with: String(format: "@%g.png", delay)) : whole
            func named(_ suffix: String) -> URL {
                URL(fileURLWithPath: path.replacingOccurrences(of: ".png", with: suffix + ".png"))
            }
            var count = 0
            var dotWritten = false
            let windows = NSApp.windows.filter { $0.isVisible && $0.contentView != nil }
                .sorted { !$0.isSheet && $1.isSheet }
            @MainActor func scrolled(in view: NSView) -> NSView? {
                if let scroll = view as? NSScrollView, let document = scroll.documentView,
                   document.bounds.height > scroll.bounds.height + 1 { return document }
                for child in view.subviews {
                    if let found = scrolled(in: child) { return found }
                }
                return nil
            }
            @MainActor func picture(of view: NSView, on ground: NSColor?) -> NSBitmapImageRep? {
                guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
                if let ground, let context = NSGraphicsContext(bitmapImageRep: bitmap) {
                    // The picture starts from this colour instead of white.
                    NSGraphicsContext.saveGraphicsState()
                    NSGraphicsContext.current = context
                    ground.setFill()
                    NSRect(origin: .zero, size: bitmap.size).fill()
                    NSGraphicsContext.restoreGraphicsState()
                }
                view.cacheDisplay(in: view.bounds, to: bitmap)
                return bitmap
            }
            func write(_ bitmap: NSBitmapImageRep?, to url: URL) {
                try? bitmap?.representation(using: .png, properties: [:])?.write(to: url)
            }
            for window in windows {
                guard let view = window.contentView else { continue }
                fputs("OLYMPIA window \(window.className) id=\(window.identifier?.rawValue ?? "-") frame=\(window.frame)\n", stderr)
                if let panel = window as? FloatingPanel {
                    write(picture(of: view, on: NSColor(srgbRed: 0.1, green: 0.12, blue: 0.19, alpha: 1)),
                          to: named("-\(panel.kind.rawValue)"))
                } else if window is PillPanel {
                    write(picture(of: view, on: NSColor(srgbRed: 0.1, green: 0.12, blue: 0.19, alpha: 1)), to: named("-pill"))
                } else if window is BallPanel {
                    write(picture(of: view, on: NSColor(srgbRed: 0.1, green: 0.12, blue: 0.19, alpha: 1)), to: named("-ball"))
                    write(picture(of: view, on: NSColor(srgbRed: 0.84, green: 0.86, blue: 0.9, alpha: 1)), to: named("-ball-light"))
                } else if window.className.contains("StatusBar") {
                    // The menu bar keeps copies of the dot off screen.
                    if !dotWritten { write(picture(of: view, on: nil), to: named("-menubar")) }
                    dotWritten = true
                } else {
                    count += 1
                    write(picture(of: view, on: nil), to: count == 1 ? URL(fileURLWithPath: path) : named("-\(count)"))
                    // A sheet that scrolls: its whole content too.
                    if window.isSheet, let whole = scrolled(in: view) {
                        write(picture(of: whole, on: NSColor(white: 0.12, alpha: 1)), to: named("-\(count)-whole"))
                    }
                }
            }
            let menus = NSApp.mainMenu?.items.map(\.title).joined(separator: ", ") ?? "-"
            fputs("OLYMPIA policy=\(NSApp.activationPolicy().rawValue) menus=[\(menus)]\n", stderr)
            fputs("OLYMPIA hotkey=\(GlobalHotKey.shared.current.rawValue) refused=\(MacShell.state.hotKeyRefused)\n", stderr)
            // The ball and the field as they sit together on the screen.
            let parts = windows.filter { $0 is BallPanel || $0 is PillPanel }
            if parts.contains(where: { $0 is BallPanel }), let first = parts.first {
                let area = parts.reduce(first.frame) { $0.union($1.frame) }
                let together = NSImage(size: area.size, flipped: false) { rect in
                    NSColor(srgbRed: 0.1, green: 0.12, blue: 0.19, alpha: 1).setFill()
                    rect.fill()
                    for window in parts {
                        guard let view = window.contentView, let bitmap = picture(of: view, on: nil) else { continue }
                        bitmap.draw(in: window.frame.offsetBy(dx: -area.minX, dy: -area.minY), from: .zero,
                                    operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil)
                    }
                    return true
                }
                if let data = together.tiffRepresentation {
                    write(NSBitmapImageRep(data: data), to: named("-widget"))
                }
                fputs("OLYMPIA pill \(MacShell.shared?.pillNotes() ?? "-")\n", stderr)
            }
          }
        }
    }

    /// Every menu-bar picture: one column per state (offline, opening, idle,
    /// listening, thinking, speaking, privacy, error); rows: the orb in the
    /// Sphere colours, in the Olympia colours, the dot; each on a dark bar
    /// (left half) and on a light one (right half).
    @MainActor
    static func dotSheet(scale: Int) -> NSBitmapImageRep? {
        let states: [OrbState] = [.offline, .opening, .idle, .listening, .thinking, .speaking, .privacy, .error]
        let rows: [(MenuBarIcon, OrbPalette)] = [(.orb, .sphere), (.orb, .olympia), (.dot, .sphere)]
        let cell = 24, half = states.count * cell
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2 * half * scale, pixelsHigh: rows.count * cell * scale,
                                            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        // Before the context is made: it takes its scale from the size in points.
        bitmap.size = NSSize(width: 2 * half, height: rows.count * cell)
        guard let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        NSColor(srgbRed: 0.13, green: 0.14, blue: 0.18, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: half, height: rows.count * cell).fill()
        NSColor(srgbRed: 0.9, green: 0.91, blue: 0.93, alpha: 1).setFill()
        NSRect(x: half, y: 0, width: half, height: rows.count * cell).fill()
        for (row, look) in rows.enumerated() {
            for (column, state) in states.enumerated() {
                let image = BallDot.image(state, style: look.0, palette: look.1)
                for side in 0..<2 {
                    image.draw(in: NSRect(x: side * half + column * cell + 3, y: (rows.count - 1 - row) * cell + 3, width: 18, height: 18))
                }
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        return bitmap
    }
}
#endif
#endif
