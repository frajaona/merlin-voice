import OlympiaCore
import SwiftUI

// The rest of the Mac widget (MacWidget.swift has the ball): the key that
// works in every app, and the two panels that float beside the ball.
// After Fred's Atlas Studio (sections 3.6 and 4.4 of his write-up) and the
// "Mac widget" artboard of the canvas, 2026-12-25.

/// The key that does what a click on the ball does, whatever app is in
/// front (Réglages → Boule flottante). A short list, not a free entry.
enum BallHotKey: String, CaseIterable, Identifiable {
    case controlOptionSpace
    case optionSpace
    case controlOptionA
    case f5
    case none

    var id: String { rawValue }

    var title: String {
        switch self {
        case .controlOptionSpace: return "⌃⌥ Espace"
        case .optionSpace: return "⌥ Espace"
        case .controlOptionA: return "⌃⌥ A"
        case .f5: return "F5"
        case .none: return "Aucun"
        }
    }
}

#if os(macOS)
import AppKit
import Carbon.HIToolbox

/// What the widget shows besides the ball.
@MainActor
@Observable
final class WidgetState {
    var conversationOpen = false
    var workshopOpen = false
    /// The chosen key could not be taken: another app holds it.
    var hotKeyRefused = false
    /// Counts up each time the conversation's field must take the keyboard.
    var typeRequests = 0
    /// True while a fluid split/merge overlay is animating between the
    /// Conversation panel and the pill + bubble.
    var morphing = false
    /// Individual visibility flags driven by the fluid morph handoff.
    var hideBubble = false
    var hidePill = false
    var hideConversation = false

    var anyPanelOpen: Bool { conversationOpen || workshopOpen }
}

// MARK: The global key

/// One system-wide key, through Carbon's `RegisterEventHotKey`: old, but it
/// asks for no permission (a global event monitor needs Accessibility).
@MainActor
final class GlobalHotKey {
    static let shared = GlobalHotKey()

    var onPress: () -> Void = {}
    private(set) var current = BallHotKey.none
    private var registration: EventHotKeyRef?
    private var handler: EventHandlerRef?

    /// Takes this key and gives the previous one back. False when the
    /// system refuses it.
    func take(_ key: BallHotKey) -> Bool {
        if let registration { UnregisterEventHotKey(registration) }
        registration = nil
        current = key
        guard let (code, modifiers) = Self.keys(key) else { return true }
        if handler == nil {
            var kind = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
                Task { @MainActor in GlobalHotKey.shared.onPress() }
                return noErr
            }, 1, &kind, nil, &handler)
        }
        let id = EventHotKeyID(signature: 0x4F4C_594D, id: 1)  // "OLYM"
        let status = RegisterEventHotKey(UInt32(code), UInt32(modifiers), id, GetApplicationEventTarget(), 0, &registration)
        if status != noErr { registration = nil }
        return status == noErr
    }

    private static func keys(_ key: BallHotKey) -> (Int, Int)? {
        switch key {
        case .controlOptionSpace: return (kVK_Space, controlKey | optionKey)
        case .optionSpace: return (kVK_Space, optionKey)
        case .controlOptionA: return (letterA, controlKey | optionKey)
        case .f5: return (kVK_F5, 0)
        case .none: return nil
        }
    }

    /// Key codes name places on the keyboard, not letters: the key marked A
    /// is `kVK_ANSI_Q` on a French keyboard. This asks the current layout.
    private static var letterA: Int {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return kVK_ANSI_A }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        return data.withUnsafeBytes { bytes -> Int in
            guard let layout = bytes.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return kVK_ANSI_A }
            for code in [kVK_ANSI_A, kVK_ANSI_Q] {
                var dead: UInt32 = 0
                var length = 0
                var typed = [UniChar](repeating: 0, count: 4)
                let status = UCKeyTranslate(layout, UInt16(code), UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                                            OptionBits(1 << kUCKeyTranslateNoDeadKeysBit), &dead, 4, &length, &typed)
                if status == noErr, length > 0, String(utf16CodeUnits: typed, count: length).lowercased() == "a" {
                    return code
                }
            }
            return kVK_ANSI_A
        }
    }
}

// MARK: The floating panels

/// The conversation or the workshop in a panel of its own, beside the ball
/// and one level under it: above ordinary windows, never over the ball. It
/// takes the keyboard only when clicked (to type, to copy a text), and
/// never brings the app to the front.
final class FloatingPanel: NSPanel {
    enum Kind: String, CaseIterable {
        case conversation
        case workshop

        var title: String { self == .conversation ? "Conversation" : "Atelier" }
        var size: NSSize {
            self == .conversation ? NSSize(width: 360, height: 430) : NSSize(width: 400, height: 440)
        }
    }

    let kind: Kind

    init(kind: Kind, model: DialogueModel, state: WidgetState) {
        self.kind = kind
        super.init(contentRect: NSRect(origin: .zero, size: kind.size),
                   styleMask: [.borderless, .nonactivatingPanel, .resizable], backing: .buffered, defer: false)
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        becomesKeyOnlyIfNeeded = true
        minSize = NSSize(width: 320, height: 220)
        let host = NSHostingView(rootView: AnyView(PanelFrame(kind: kind).environment(model).environment(state)))
        host.sizingOptions = []
        contentView = host
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// Beside the ball, its bottom on the ball's: on the left of a ball
    /// that sits in the right half of the screen, on its right otherwise.
    /// `past` is the width already taken by the other panel: the second
    /// one opens beyond it, not over it.
    func place(beside ball: NSRect, in area: NSRect, past: CGFloat) {
        var origin = NSPoint(x: ball.midX > area.midX ? ball.minX - 14 - frame.width - past : ball.maxX + 14 + past,
                             y: ball.minY)
        origin.x = min(max(origin.x, area.minX + 8), area.maxX - frame.width - 8)
        origin.y = min(max(origin.y, area.minY + 8), area.maxY - frame.height - 8)
        setFrameOrigin(origin)
    }

    /// Moves off the field one writes in beside the ball, if the panel lies
    /// across it. `field` is the room the field can grow into (three
    /// lines). Above it when the screen has the room, its side toward the
    /// ball in line with the field's; else under it; else beyond it.
    func makeWay(for field: NSRect, ball: NSRect, in area: NSRect) {
        guard frame.intersects(field) else { return }
        let leading = ball.midX <= area.midX
        var origin = frame.origin
        let above = field.maxY + 10
        let under = field.minY - 10 - frame.height
        if above + frame.height <= area.maxY - 8 || under >= area.minY + 8 {
            origin.y = above + frame.height <= area.maxY - 8 ? above : under
            origin.x = leading ? field.minX : field.maxX - frame.width
        } else {
            origin.x = leading ? field.maxX + 14 : field.minX - 14 - frame.width
        }
        origin.x = min(max(origin.x, area.minX + 8), area.maxX - frame.width - 8)
        setFrameOrigin(origin)
    }
}

/// A panel's look: near-black, round corners, a thin light edge, and a
/// head with its name that also moves it.
private struct PanelFrame: View {
    @Environment(DialogueModel.self) private var model
    @Environment(WidgetState.self) private var state
    var kind: FloatingPanel.Kind
    @FocusState private var typing: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        VStack(spacing: 0) {
            head
            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
            switch kind {
            case .conversation:
                ConversationPanel(typing: $typing, showsTitle: false, metrics: .compact, newestLast: true)
            case .workshop:
                WorkshopList(compact: true)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.sRGB, red: 8 / 255, green: 8 / 255, blue: 10 / 255, opacity: 0.95))
        .clipShape(shape)
        .overlay { shape.strokeBorder(Color.white.opacity(0.16), lineWidth: 1) }
        .environment(\.colorScheme, .dark)
        .onChange(of: state.typeRequests) { _, _ in
            if kind == .conversation { typing = true }
        }
    }

    private var head: some View {
        HStack(spacing: 10) {
            dot
            Text(kind.title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color(.sRGB, red: 0.91, green: 0.91, blue: 0.93, opacity: 1))
            Spacer(minLength: 8)
            if kind == .conversation {
                Text(model.orb.word)
                    .font(.system(size: 12))
                    .foregroundStyle(Color(.sRGB, red: 0.6, green: 0.63, blue: 0.69, opacity: 1))
                Button(action: switchToPill) {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.down.right.and.arrow.up.left")
                            .font(.system(size: 9, weight: .bold))
                        Text("Pilule")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .foregroundStyle(Color(white: 0.8))
                    .padding(.horizontal, 8)
                    .frame(height: 20)
                    .background(Color.white.opacity(0.1), in: Capsule())
                }
                .buttonStyle(.plain)
                .help("Fermer Conversation et revenir à la pilule")
                .accessibilityLabel("Revenir à la pilule")
            }
            Button(action: close) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(Color(white: 0.75))
                    .frame(width: 20, height: 20)
                    .background(Color.white.opacity(0.1), in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Fermer \(kind.title)")
        }
        .padding(.horizontal, 16)
        .frame(height: 46)
        .contentShape(Rectangle())
        .gesture(WindowDragGesture())
    }

    @ViewBuilder
    private var dot: some View {
        let color = kind == .workshop ? OrbColor(0xFFD479).color() : model.orb.signal.color()
        if kind == .conversation, model.orb == .offline || model.orb == .error {
            Circle().strokeBorder(color, lineWidth: 1.5).frame(width: 9, height: 9)
        } else {
            Circle().fill(color).frame(width: 9, height: 9)
        }
    }

    private func close() {
        switch kind {
        case .conversation: state.conversationOpen = false
        case .workshop: state.workshopOpen = false
        }
    }

    private func switchToPill() {
        MacShell.shared?.switchConversationToPill()
    }
}

// MARK: Fluid split / merge transition

/// Drives a transient liquid-metaball overlay between the Conversation panel
/// and the split (Bubble + Entry Pill) state, in either direction.
@MainActor
@Observable
final class FluidMorphModel {
    enum Direction { case split, merge }

    let direction: Direction
    let overlayFrame: NSRect
    let conversationRect: CGRect
    let bubbleRect: CGRect?
    let pillRect: CGRect
    let startTime: Date
    let duration: TimeInterval

    init(
        direction: Direction,
        overlayFrame: NSRect,
        conversationScreen: NSRect,
        bubbleScreen: NSRect?,
        pillScreen: NSRect,
        duration: TimeInterval = 0.44
    ) {
        self.direction = direction
        self.overlayFrame = overlayFrame
        self.conversationRect = Self.toLocal(conversationScreen, in: overlayFrame)
        self.bubbleRect = bubbleScreen.map { Self.toLocal($0, in: overlayFrame) }
        self.pillRect = Self.toLocal(pillScreen, in: overlayFrame)
        self.startTime = Date()
        self.duration = duration
    }

    private static func toLocal(_ rect: NSRect, in overlay: NSRect) -> CGRect {
        CGRect(
            x: rect.minX - overlay.minX,
            y: overlay.maxY - rect.maxY,
            width: rect.width,
            height: rect.height
        )
    }
}

/// Transparent, click-through overlay panel that renders the liquid split/merge.
final class FluidMorphPanel: NSPanel {
    init(model: FluidMorphModel) {
        super.init(
            contentRect: model.overlayFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        let host = NSHostingView(rootView: AnyView(FluidMorphView(morph: model)))
        host.sizingOptions = []
        contentView = host
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private struct FluidMorphView: View {
    var morph: FluidMorphModel

    private static let surface = Color(.sRGB, red: 8 / 255, green: 8 / 255, blue: 10 / 255, opacity: 0.94)
    private static let rim = Color.white.opacity(0.18)

    var body: some View {
        TimelineView(.animation) { timeline in
            let elapsed = timeline.date.timeIntervalSince(morph.startTime)
            let raw = min(max(elapsed / morph.duration, 0), 1)
            // Complete the geometric morph by 84% so the target panel underneath
            // is 100% opaque before the overlay dissolves over the final 16%
            // (eliminates any brightness dip or blink at handoff).
            let geom = min(raw / 0.84, 1)
            let t = morph.direction == .split ? geom : (1 - geom)
            let handoffAlpha = raw > 0.84 ? max(0, 1 - (raw - 0.84) / 0.16) : 1.0

            metaballCanvas(t: t)
                .opacity(handoffAlpha)
                .shadow(color: .black.opacity(0.4 * handoffAlpha), radius: 5, y: 3)
        }
        .frame(width: morph.overlayFrame.width, height: morph.overlayFrame.height)
        .allowsHitTesting(false)
    }

    private func metaballCanvas(t: Double) -> some View {
        // Gentle phase offset: upper bubble starts pulling slightly ahead of
        // the bottom entry pill so the split feels organic and fluid.
        let topP = easeInOutCubic(min(max(t * 1.05, 0), 1))
        let botP = easeInOutCubic(min(max((t - 0.04) / 0.96, 0), 1))
        let unifiedP = easeInOutCubic(t)

        let conv = morph.conversationRect
        let topStart = CGRect(x: conv.minX, y: conv.minY, width: conv.width, height: conv.height * 0.78)
        let botStart = CGRect(x: conv.minX, y: conv.maxY - conv.height * 0.36, width: conv.width, height: conv.height * 0.36)

        let topEnd = morph.bubbleRect ?? morph.pillRect
        let botEnd = morph.pillRect

        let topRect = lerpRect(topStart, topEnd, morph.bubbleRect == nil ? unifiedP : topP)
        let botRect = lerpRect(botStart, botEnd, morph.bubbleRect == nil ? unifiedP : botP)

        let topRadius = lerp(22, morph.bubbleRect == nil ? PillMetrics.base / 2 : 17, topP)
        let botRadius = lerp(22, PillMetrics.base / 2, botP)

        // Metaball surface-tension blur peaks mid-flight and settles to crisp edges.
        let goo = sin(min(max(t, 0), 1) * .pi)
        let blur = morph.bubbleRect == nil ? goo * 6.0 : goo * 16.0

        return ZStack {
            if blur > 0.6 {
                // Continuous glass rim following the entire liquid silhouette & neck.
                Canvas { context, _ in
                    context.addFilter(.alphaThreshold(min: 0.42, color: Self.rim))
                    context.addFilter(.blur(radius: blur))
                    context.drawLayer { layer in
                        layer.fill(roundedPath(topRect, radius: topRadius), with: .color(.white))
                        layer.fill(roundedPath(botRect, radius: botRadius), with: .color(.white))
                    }
                }
                // Dark liquid interior right inside the glass rim.
                Canvas { context, _ in
                    context.addFilter(.alphaThreshold(min: 0.50, color: Self.surface))
                    context.addFilter(.blur(radius: blur))
                    context.drawLayer { layer in
                        layer.fill(roundedPath(topRect, radius: topRadius), with: .color(.white))
                        layer.fill(roundedPath(botRect, radius: botRadius), with: .color(.white))
                    }
                }
            } else if t < 0.5 {
                // Unified Conversation endpoint: one single clean rounded panel (no inner seam).
                Canvas { context, _ in
                    let p = roundedPath(conv, radius: 22)
                    context.fill(p, with: .color(Self.surface))
                    context.stroke(p, with: .color(Self.rim), lineWidth: 1)
                }
            } else {
                // Split endpoint: crisp bubble (if present) and entry pill.
                Canvas { context, _ in
                    if morph.bubbleRect != nil {
                        let p1 = roundedPath(topRect, radius: topRadius)
                        context.fill(p1, with: .color(Self.surface))
                        context.stroke(p1, with: .color(Self.rim), lineWidth: 1)
                    }
                    let p2 = roundedPath(botRect, radius: botRadius)
                    context.fill(p2, with: .color(Self.surface))
                    context.stroke(p2, with: .color(Self.rim), lineWidth: 1)
                }
            }
        }
    }

    private func roundedPath(_ rect: CGRect, radius: CGFloat) -> Path {
        let r = min(radius, rect.width / 2, rect.height / 2)
        return Path(roundedRect: rect, cornerSize: CGSize(width: r, height: r), style: .circular)
    }

    private func easeInOutCubic(_ x: Double) -> Double {
        x < 0.5 ? 4 * x * x * x : 1 - pow(-2 * x + 2, 3) / 2
    }

    private func lerp(_ a: CGFloat, _ b: CGFloat, _ t: Double) -> CGFloat {
        a + (b - a) * CGFloat(t)
    }

    private func lerpRect(_ a: CGRect, _ b: CGRect, _ t: Double) -> CGRect {
        CGRect(
            x: lerp(a.minX, b.minX, t),
            y: lerp(a.minY, b.minY, t),
            width: lerp(a.width, b.width, t),
            height: lerp(a.height, b.height, t)
        )
    }
}
#endif
