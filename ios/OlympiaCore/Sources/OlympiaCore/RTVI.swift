import Foundation

/// One VoiceGate verdict, as pushed by `voice_guard.py` (and by `/api/stop`,
/// `/api/resume`) in a `server-message` with `event: "gate-decision"`.
public struct GateDecision: Equatable, Sendable {
    public var accepted: Bool
    public var reason: String
    public var speaker: String?
    public var text: String

    public init(accepted: Bool, reason: String, speaker: String?, text: String) {
        self.accepted = accepted
        self.reason = reason
        self.speaker = speaker
        self.text = text
    }
}

/// Per-turn latency summary (`latency_metrics.to_message`), seconds.
public struct Latency: Equatable, Sendable {
    public var total: Double?
    public var stt: Double?
    public var llm: Double?
    public var tts: Double?
    public var llmRuns: Int
    public var tools: [String]
    public var toolsSecs: Double?
    public var firstTurn: Bool

    public init(total: Double? = nil, stt: Double? = nil, llm: Double? = nil, tts: Double? = nil,
                llmRuns: Int = 1, tools: [String] = [], toolsSecs: Double? = nil, firstTurn: Bool = false) {
        self.total = total
        self.stt = stt
        self.llm = llm
        self.tts = tts
        self.llmRuns = llmRuns
        self.tools = tools
        self.toolsSecs = toolsSecs
        self.firstTurn = firstTurn
    }
}

/// What the server tells a client over the `pipecat` data channel. Only the
/// messages `static/index.html` relies on, plus `bot-llm-stopped` (standard
/// RTVI) which lets a silent typed answer end the "thinking" state.
public enum RTVIEvent: Equatable, Sendable {
    case botReady
    case userStartedSpeaking
    case userStoppedSpeaking
    case botStartedSpeaking
    case botStoppedSpeaking
    case botLLMStarted
    case botLLMStopped
    case botLLMText(String)
    case toolStarted(id: String, name: String)
    case toolStopped(id: String, cancelled: Bool)
    case toolStatus(id: String, tool: String, text: String)
    case gateDecision(GateDecision)
    case latency(Latency)
}

public enum RTVI {
    public static let label = "rtvi-ai"
    public static let dataChannelLabel = "pipecat"
    /// Raw keep-alive: once the server has seen any data-channel message it
    /// declares the connection dead after 3 s of silence and drops outgoing
    /// audio. The literal `ping` never reaches the RTVI parser.
    public static let ping = "ping"
    public static let protocolVersion = "1.4.0"

    /// Decodes one data-channel text frame. Returns nil for anything that is
    /// not an RTVI message this client acts on (signalling, unknown types).
    public static func decode(_ text: String) -> RTVIEvent? {
        guard let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              object["label"] as? String == label,
              let type = object["type"] as? String
        else { return nil }
        let d = object["data"] as? [String: Any] ?? [:]

        switch type {
        case "bot-ready": return .botReady
        case "user-started-speaking": return .userStartedSpeaking
        case "user-stopped-speaking": return .userStoppedSpeaking
        case "bot-started-speaking": return .botStartedSpeaking
        case "bot-stopped-speaking": return .botStoppedSpeaking
        case "bot-llm-started": return .botLLMStarted
        case "bot-llm-stopped": return .botLLMStopped
        case "bot-llm-text":
            guard let token = d["text"] as? String, !token.isEmpty else { return nil }
            return .botLLMText(token)
        case "llm-function-call-in-progress":
            guard let id = d["tool_call_id"] as? String else { return nil }
            return .toolStarted(id: id, name: d["function_name"] as? String ?? "?")
        case "llm-function-call-stopped":
            guard let id = d["tool_call_id"] as? String else { return nil }
            return .toolStopped(id: id, cancelled: d["cancelled"] as? Bool ?? false)
        case "server-message":
            switch d["event"] as? String {
            case "gate-decision":
                return .gateDecision(GateDecision(
                    accepted: d["accepted"] as? Bool ?? false,
                    reason: d["reason"] as? String ?? "",
                    speaker: d["speaker"] as? String,
                    text: d["text"] as? String ?? ""))
            case "latency":
                return .latency(Latency(
                    total: number(d["total"]), stt: number(d["stt"]),
                    llm: number(d["llm"]), tts: number(d["tts"]),
                    llmRuns: (d["llm_runs"] as? NSNumber)?.intValue ?? 1,
                    tools: d["tools"] as? [String] ?? [],
                    toolsSecs: number(d["tools_secs"]),
                    firstTurn: d["first_turn"] as? Bool ?? false))
            case "tool-status":
                guard let text = d["text"] as? String, !text.isEmpty else { return nil }
                return .toolStatus(
                    id: d["id"] as? String ?? "",
                    tool: d["tool"] as? String ?? "",
                    text: text)
            default:
                return nil
            }
        default:
            return nil
        }
    }

    /// First message after the data channel opens.
    public static func clientReady(id: String) -> String {
        encode([
            "label": label, "type": "client-ready", "id": id,
            "data": ["version": protocolVersion, "about": ["library": "olympia-ios"]],
        ])
    }

    /// Typed chat. Deliberately the custom `chat` client-message and not
    /// RTVI's `send-text`: see docs/DECISIONS.md 2026-08-17 (sticky
    /// spoken/silent mode across tool-call turns).
    public static func chat(
        text: String,
        speak: Bool,
        speaker: String?,
        id: String,
        openclawMode: String? = nil,
        openclawSession: String? = nil
    ) -> String {
        var payload: [String: Any] = ["text": text, "speak": speak]
        if let speaker, !speaker.isEmpty { payload["speaker"] = speaker }
        if let openclawMode, !openclawMode.isEmpty { payload["openclaw_mode"] = openclawMode }
        if let openclawSession, !openclawSession.isEmpty { payload["openclaw_session"] = openclawSession }
        return encode([
            "label": label, "type": "client-message", "id": id,
            "data": ["t": "chat", "d": payload],
        ])
    }

    /// Cuts the answer in flight (bot.py `interrupt` client-message). A
    /// server that predates it ignores the message.
    public static func interrupt(id: String) -> String {
        encode([
            "label": label, "type": "client-message", "id": id,
            "data": ["t": "interrupt", "d": [String: Any]()],
        ])
    }

    /// Not RTVI: the transport's own signalling on the same channel
    /// (pipecat SmallWebRTC `trackStatus`). Tells the server whether the
    /// client sends audio on its first receiver.
    public static func audioInput(enabled: Bool) -> String {
        encode([
            "type": "signalling",
            "message": ["type": "trackStatus", "receiver_index": 0, "enabled": enabled],
        ])
    }

    private static func number(_ value: Any?) -> Double? {
        // JSON booleans bridge to NSNumber too; a latency is never a boolean.
        guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
        return n.doubleValue
    }

    private static func encode(_ object: [String: Any]) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }
}
