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
}
#endif
