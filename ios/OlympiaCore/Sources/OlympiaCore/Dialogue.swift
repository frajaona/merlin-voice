import Foundation

/// What the orb shows. The server never sends these: they are derived from
/// the link state and the RTVI events by `Dialogue`.
public enum OrbState: String, Equatable, Sendable, CaseIterable {
    /// No session. Touch the orb to connect.
    case offline
    /// Connecting (or reconnecting after a drop).
    case opening
    /// Connected, waiting for the wake word. Nothing said now is acted on.
    case idle
    /// Someone is talking, or the follow-up window is open: you can speak.
    case listening
    /// The turn was accepted: the LLM or a tool is working.
    case thinking
    /// Olympia is speaking.
    case speaking
    /// Privacy hold ("Olympia chut"): connected, deliberately deaf.
    case privacy
    /// The link failed and will not retry by itself (bad token, untrusted
    /// certificate, microphone refused).
    case error
}

public struct ThreadEntry: Identifiable, Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// A spoken turn the gate accepted, attributed to an enrolled person.
        case voice(speaker: String?)
        /// A turn typed in the app.
        case keyboard
        case assistant
        /// A turn the gate dropped, with its reason.
        case filtered(reason: String)
        case tool(running: Bool, cancelled: Bool)
        /// A state change worth a line (privacy hold on/off).
        case notice
    }

    public let id: Int
    public let date: Date
    public var kind: Kind
    public var text: String
}

/// The dialogue state machine: link events and RTVI events in, orb state and
/// conversation thread out. Pure value type; time is always passed in, so
/// every transition is testable without a clock.
public struct Dialogue: Equatable, Sendable {
    public struct Timing: Equatable, Sendable {
        /// Follow-up window after Olympia stops speaking (MERLIN_FOLLOWUP_SECS).
        public var followUp: TimeInterval = 12
        /// How long the orb stays green after the user stops, waiting for the
        /// gate's verdict (STT + gate take well under a second).
        public var verdictWait: TimeInterval = 4
        /// Safety net for "thinking" when no speech ever follows.
        public var thinkingMax: TimeInterval = 60
        /// After the LLM finishes, time left for the voice to start before a
        /// silent (typed, muted) answer is considered done.
        public var speechGrace: TimeInterval = 1.5

        public init() {}
    }

    public static let maxEntries = 200

    public private(set) var orb: OrbState = .offline
    public private(set) var entries: [ThreadEntry] = []
    /// Current activator: the person `/api/stop` must be scoped to.
    public private(set) var lastSpeaker: String?
    public private(set) var latency: Latency?
    public private(set) var errorMessage: String?
    public private(set) var onHold = false
    /// When the current transient state lapses (see `tick`). The owner
    /// schedules a wake-up for it; nil when the state is stable.
    public private(set) var deadline: Date?

    public var timing = Timing()

    private var followUpUntil: Date?
    private var activeTools: Set<String> = []
    private var llmRunning = false
    private var openAssistantEntry: Int?
    private var toolEntries: [String: Int] = [:]
    private var nextID = 1

    public init() {}

    public var isConnected: Bool {
        switch orb {
        case .offline, .opening, .error: return false
        default: return true
        }
    }

    // MARK: Link

    public mutating func linkOpening() {
        resetTransient()
        errorMessage = nil
        orb = .opening
    }

    public mutating func linkUp() {
        resetTransient()
        errorMessage = nil
        onHold = false
        orb = .idle
    }

    public mutating func linkDown() {
        resetTransient()
        onHold = false
        orb = .offline
    }

    public mutating func linkFailed(_ message: String) {
        resetTransient()
        onHold = false
        errorMessage = message
        orb = .error
    }

    // MARK: Events

    public mutating func apply(_ event: RTVIEvent, now: Date) {
        guard isConnected else { return }
        switch event {
        case .botReady:
            break

        case .userStartedSpeaking:
            // Barge-in and mid-work speech keep their state: the server
            // decides whether the bot stops, and says so.
            if orb == .idle || orb == .listening {
                orb = .listening
                deadline = nil
            }

        case .userStoppedSpeaking:
            if orb == .listening {
                deadline = max(now.addingTimeInterval(timing.verdictWait), followUpUntil ?? .distantPast)
            }

        case .gateDecision(let decision):
            applyGate(decision, now: now)

        case .botLLMStarted:
            llmRunning = true
            openAssistantEntry = nil
            if orb != .speaking && orb != .privacy { think(now) }

        case .botLLMStopped:
            llmRunning = false
            if orb == .thinking && activeTools.isEmpty {
                deadline = now.addingTimeInterval(timing.speechGrace)
            }

        case .botLLMText(let token):
            appendAssistant(token, now: now)

        case .toolStarted(let id, let name):
            guard !activeTools.contains(id) else { return }
            activeTools.insert(id)
            toolEntries[id] = append(.tool(running: true, cancelled: false), name, now)
            if orb != .speaking && orb != .privacy { think(now) }

        case .toolStopped(let id, let cancelled):
            activeTools.remove(id)
            if let entryID = toolEntries.removeValue(forKey: id),
               let index = entries.firstIndex(where: { $0.id == entryID }) {
                entries[index].kind = .tool(running: false, cancelled: cancelled)
            }

        case .botStartedSpeaking:
            if orb != .privacy {
                orb = .speaking
                deadline = nil
            }

        case .botStoppedSpeaking:
            openAssistantEntry = nil
            guard orb == .speaking else { return }
            if llmRunning || !activeTools.isEmpty {
                // A spoken filler ("je cherche…") ended; the work has not.
                think(now)
            } else {
                followUpUntil = now.addingTimeInterval(timing.followUp)
                orb = .listening
                deadline = followUpUntil
            }

        case .latency(let value):
            latency = value
        }
    }

    /// A turn typed in the app (already sent to the server).
    public mutating func typed(_ text: String, now: Date) {
        guard isConnected else { return }
        openAssistantEntry = nil
        append(.keyboard, text, now)
    }

    /// Lapses a transient state whose deadline has passed.
    public mutating func tick(now: Date) {
        guard let due = deadline, now >= due else { return }
        deadline = nil
        if let until = followUpUntil, until <= now { followUpUntil = nil }
        switch orb {
        case .listening, .thinking:
            orb = rest
        default:
            break
        }
    }

    // MARK: Internals

    private var rest: OrbState { onHold ? .privacy : .idle }

    private mutating func think(_ now: Date) {
        orb = .thinking
        deadline = now.addingTimeInterval(timing.thinkingMax)
    }

    private mutating func applyGate(_ decision: GateDecision, now: Date) {
        let reason = decision.reason
        let endsHold = reason.contains("fin du mode privé")
        let startsHold = !endsHold && reason.contains("mode privé")
        let duringHold = reason == "privé"

        if startsHold || duringHold {
            let wasOnHold = onHold
            onHold = true
            followUpUntil = nil
            deadline = nil
            activeTools.removeAll()
            llmRunning = false
            orb = .privacy
            if !wasOnHold { append(.notice, "Mode privé", now) }
            return
        }
        if endsHold {
            if onHold { append(.notice, "Fin du mode privé", now) }
            onHold = false
            if orb == .privacy { orb = .idle }
            // A voice wake that lifts the hold is also an accepted turn.
            guard decision.accepted else { return }
        }

        if decision.accepted {
            if let speaker = decision.speaker, !speaker.isEmpty { lastSpeaker = speaker }
            openAssistantEntry = nil
            append(.voice(speaker: decision.speaker), decision.text, now)
            if orb != .speaking { think(now) }
        } else {
            append(.filtered(reason: reason), decision.text, now)
            guard orb == .listening else { return }
            if let until = followUpUntil, until > now {
                deadline = until
            } else {
                orb = rest
                deadline = nil
            }
        }
    }

    private mutating func appendAssistant(_ token: String, now: Date) {
        if let id = openAssistantEntry, let index = entries.firstIndex(where: { $0.id == id }) {
            entries[index].text += token
            return
        }
        // LLM tokens carry their own spacing; a bubble never opens on blanks.
        let trimmed = String(token.drop(while: { $0.isWhitespace }))
        guard !trimmed.isEmpty else { return }
        openAssistantEntry = append(.assistant, trimmed, now)
    }

    @discardableResult
    private mutating func append(_ kind: ThreadEntry.Kind, _ text: String, _ now: Date) -> Int {
        let id = nextID
        nextID += 1
        entries.append(ThreadEntry(id: id, date: now, kind: kind, text: text))
        if entries.count > Self.maxEntries {
            entries.removeFirst(entries.count - Self.maxEntries)
        }
        return id
    }

    private mutating func resetTransient() {
        deadline = nil
        followUpUntil = nil
        activeTools.removeAll()
        toolEntries.removeAll()
        llmRunning = false
        openAssistantEntry = nil
        // A tool that was running when the link dropped will never report.
        for index in entries.indices {
            if case .tool(running: true, _) = entries[index].kind {
                entries[index].kind = .tool(running: false, cancelled: true)
            }
        }
    }
}
