import Foundation

// The workshop: where Olympia has new tools built on request. A request is
// recorded by voice, built by an agent on the Mac when someone confirms,
// checked by automatic gates, then waits for a human to activate it.
// `GET /api/workshop` returns the requests, the active plugins and the tail
// of the workshop log; this file turns that into what the app shows.

/// One request, as the server keeps it in `data/feature-requests.jsonl`.
public struct WorkshopRequest: Equatable, Identifiable, Sendable {
    /// The server's `ts`: the request's id, and what `/dismiss` takes.
    public var id: String
    public var capability: String
    /// What the person said, when it differs from the capability.
    public var userRequest: String?
    /// `pending`, `building`, `built`, `failed`, or whatever comes later.
    public var status: String
    public var slug: String?
    public var worker: String?
    public var requestedAt: Date?
    public var buildingSince: Date?
    public var builtAt: Date?
    public var failedAt: Date?
    /// A revision: the tool in service this request asks to change. Its
    /// candidate replaces that tool when a person approves it.
    public var revises: String?
    public var approvedAt: Date?

    public init(id: String, capability: String, userRequest: String? = nil, status: String,
                slug: String? = nil, worker: String? = nil, requestedAt: Date? = nil,
                buildingSince: Date? = nil, builtAt: Date? = nil, failedAt: Date? = nil,
                revises: String? = nil, approvedAt: Date? = nil) {
        self.revises = revises
        self.approvedAt = approvedAt
        self.id = id
        self.capability = capability
        self.userRequest = userRequest
        self.status = status
        self.slug = slug
        self.worker = worker
        self.requestedAt = requestedAt
        self.buildingSince = buildingSince
        self.builtAt = builtAt
        self.failedAt = failedAt
    }

    /// How long the build took, once it is over.
    public var buildDuration: TimeInterval? {
        guard let start = buildingSince, let end = builtAt ?? failedAt, end >= start else { return nil }
        return end.timeIntervalSince(start)
    }
}

/// Where a request stands, for display.
public enum WorkshopStage: Equatable, Sendable {
    /// Recorded. Nothing starts until someone asks Olympia to build it.
    case queued
    case building
    /// Built and through the gates: waits for a human to activate it.
    case ready
    case active
    case failed
}

/// What the orb shows about the workshop.
public enum WorkshopCue: Equatable, Sendable {
    case none
    /// A tool is being built: the gold strand sweeps around the orb.
    case building
    /// A tool waits for approval: the strand has settled into a band.
    case ready
}

public struct WorkshopState: Equatable, Sendable {
    /// Newest first, without the dismissed ones.
    public var requests: [WorkshopRequest]
    /// Names of the plugins Olympia can use today.
    public var active: Set<String>
    /// Tail of `data/workshop.log`.
    public var log: [String]
    /// Tools in service that have a version to go back to: the one their
    /// last approved revision replaced.
    public var revertible: Set<String>
    /// Among those, the ones someone took back to the version before: the
    /// others run their revision.
    public var reverted: Set<String>

    public init(requests: [WorkshopRequest], active: Set<String> = [], log: [String] = [],
                revertible: Set<String> = [], reverted: Set<String> = []) {
        self.requests = requests
        self.active = active
        self.log = log
        self.revertible = revertible
        self.reverted = reverted
    }

    /// The server writes local times without a zone (`2026-12-23T23:13:20`).
    public init(json: [String: Any], timeZone: TimeZone = .current) {
        let rows = json["requests"] as? [[String: Any]] ?? []
        requests = rows.compactMap { row -> WorkshopRequest? in
            guard let id = row["ts"] as? String, let status = row["status"] as? String,
                  status != "dismissed"
            else { return nil }
            func text(_ key: String) -> String? {
                let value = (row[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                return value?.isEmpty == false ? value : nil
            }
            func date(_ key: String) -> Date? {
                (row[key] as? String).flatMap { Self.date($0, timeZone: timeZone) }
            }
            let capability = text("capability") ?? "?"
            let said = text("user_request")
            return WorkshopRequest(
                id: id, capability: capability, userRequest: said == capability ? nil : said,
                status: status, slug: text("slug"), worker: text("worker"),
                requestedAt: date("ts"), buildingSince: date("building_ts"),
                builtAt: date("built_ts"), failedAt: date("failed_ts"),
                revises: text("revises"), approvedAt: date("approved_ts"))
        }.reversed()
        active = Set(json["active"] as? [String] ?? [])
        log = json["log"] as? [String] ?? []
        revertible = Set(json["revertible"] as? [String] ?? [])
        reverted = Set(json["reverted"] as? [String] ?? []).intersection(revertible)
    }

    static func date(_ text: String, timeZone: TimeZone) -> Date? {
        let parts = text.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
        guard parts.count >= 6 else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar.date(from: DateComponents(
            year: parts[0], month: parts[1], day: parts[2],
            hour: parts[3], minute: parts[4], second: parts[5]))
    }

    public func stage(of request: WorkshopRequest) -> WorkshopStage {
        // A revision carries the name of a tool that is in service all along:
        // it is in service itself only once it has been approved.
        if request.revises != nil {
            switch request.status {
            case "building": return .building
            case "built": return request.approvedAt == nil ? .ready : .active
            case "failed": return .failed
            default: return .queued
            }
        }
        if let slug = request.slug, active.contains(slug) { return .active }
        switch request.status {
        case "building": return .building
        case "built": return .ready
        case "failed": return .failed
        default: return .queued
        }
    }

    public func requests(in stage: WorkshopStage) -> [WorkshopRequest] {
        requests.filter { self.stage(of: $0) == stage }
    }

    /// Everything that is not yet a tool Olympia uses.
    public var open: [WorkshopRequest] { requests.filter { stage(of: $0) != .active } }
    public var building: WorkshopRequest? { requests(in: .building).first }
    public var ready: [WorkshopRequest] { requests(in: .ready) }

    public var cue: WorkshopCue {
        if building != nil { return .building }
        return ready.isEmpty ? .none : .ready
    }

    // MARK: Reading the log

    /// The worker now at the bench, from the log: `agy (claude-…)`.
    public var currentWorker: String? {
        guard let line = log.last(where: { $0.contains("worker ") && $0.hasSuffix(" starting") }),
              let start = line.range(of: "worker ")
        else { return nil }
        return String(line[start.upperBound...].dropLast(" starting".count))
    }

    /// What the worker said when it handed over this candidate: the end of
    /// its report (the server keeps 400 characters), where it states what it
    /// could not check. Nil once the log has moved on.
    public func notes(forSlug slug: String) -> String? {
        guard let end = log.lastIndex(where: { $0.contains("candidate '\(slug)' built by") }),
              let start = log[..<end].lastIndex(where: { $0.contains(" exited rc=") }),
              let tail = log[start].range(of: "tail:")
        else { return nil }
        var lines = [String(log[start][tail.upperBound...])]
        lines.append(contentsOf: log[(start + 1)..<end])
        let text = lines.joined(separator: "\n")
            .replacingOccurrences(of: "**", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    /// Why the last build of this request did not make it, from the log.
    public func failure(of request: WorkshopRequest) -> String? {
        let opening = request.revises == nil ? "processing request: [" : "processing revision: ["
        guard let start = log.lastIndex(where: { $0.contains("\(opening)\(request.capability)]") })
        else { return nil }
        let marks = ["candidate rejected:", "candidate files are missing", "failed to run", "all workers failed", "unknown worker"]
        let reasons = log[start...]
            .filter { line in marks.contains { line.contains($0) } }
            .map { line -> String in
                // Drop the leading timestamp.
                guard let space = line.firstIndex(of: " "), line[..<space].contains("T") else { return line }
                return String(line[line.index(after: space)...])
            }
        return reasons.isEmpty ? nil : reasons.suffix(3).joined(separator: "\n")
    }
}

// MARK: The tools list

/// A tool Olympia has: made at the workshop (with the request it came from)
/// or one of her original ones (a plugin no request ever asked for).
public struct WorkshopTool: Equatable, Identifiable, Sendable {
    public var slug: String
    public var request: WorkshopRequest?
    /// The revision of this tool that is on its way: asked, being built,
    /// waiting for approval, or approved for the next conversation.
    public var revision: WorkshopRequest?
    public var id: String { slug }

    public init(slug: String, request: WorkshopRequest? = nil, revision: WorkshopRequest? = nil) {
        self.slug = slug
        self.request = request
        self.revision = revision
    }
}

/// The workshop sorted by who has to move next, for the tools list of the
/// Mac's window.
public struct WorkshopBoard: Equatable, Sendable {
    /// Waits on a person: candidates to approve, then failures, then
    /// requests nobody has launched.
    public var mine: [WorkshopRequest]
    /// Moves without anyone: the build in progress, then the tools approved
    /// during the conversation, which Olympia gets at her next one.
    public var underway: [WorkshopRequest]
    /// In service, made at the workshop. Newest first.
    public var made: [WorkshopTool]
    /// In service, the original ones. By name.
    public var original: [WorkshopTool]

    public var inService: Int { made.count + original.count }
}

public extension WorkshopState {
    /// `awaiting`: the tools approved while a conversation was on. The
    /// server loads the plugins when a conversation starts, so the one in
    /// progress does not have them yet.
    /// `revised`: the tools whose revision was approved during it. The
    /// version before stays in service until the next conversation.
    func board(awaiting: Set<String> = [], revised: Set<String> = []) -> WorkshopBoard {
        var seen = Set<String>()
        var made: [WorkshopTool] = []
        var approved: [WorkshopRequest] = []
        var onTheWay: [String: WorkshopRequest] = [:]
        for request in requests {
            guard let slug = request.revises, onTheWay[slug] == nil else { continue }
            switch stage(of: request) {
            case .queued, .building, .ready: onTheWay[slug] = request
            case .active where revised.contains(slug):
                onTheWay[slug] = request
                approved.append(request)
            case .active, .failed: break
            }
        }
        // The same capability asked twice gives the same tool: one line.
        for request in requests(in: .active) {
            guard let slug = request.slug else { continue }
            // An approved revision that the conversation does not have yet:
            // the line of the tool keeps the request of the version in service.
            if request.revises != nil, revised.contains(slug) { continue }
            guard seen.insert(slug).inserted else { continue }
            if awaiting.contains(slug) {
                approved.append(request)
            } else {
                made.append(WorkshopTool(slug: slug, request: request, revision: onTheWay[slug]))
            }
        }
        let fromRequests = Set(requests.compactMap(\.slug))
        return WorkshopBoard(
            mine: requests(in: .ready) + requests(in: .failed) + requests(in: .queued),
            underway: requests(in: .building) + approved,
            made: made,
            original: active.subtracting(fromRequests).sorted().map { WorkshopTool(slug: $0) })
    }

    /// The plugins that were not there in `old`: just approved.
    func activated(since old: WorkshopState) -> Set<String> {
        active.subtracting(old.active)
    }

    /// Whether the last build stopped at the automatic checks (the code was
    /// written, then refused) or before (no agent produced a candidate).
    func failedAtChecks(_ request: WorkshopRequest) -> Bool {
        failure(of: request)?.contains("candidate rejected:") ?? false
    }
}

// MARK: Working on a tool

/// One parameter of a tool, as its schema declares it.
public struct ToolParam: Equatable, Identifiable, Sendable {
    public var name: String
    /// `string`, `integer`, `number`, `boolean`, `array`, `object`.
    public var type: String
    public var about: String
    public var required: Bool
    /// The only values the tool takes, when it lists them.
    public var choices: [String]
    public var id: String { name }

    public init(name: String, type: String = "string", about: String = "", required: Bool = false, choices: [String] = []) {
        self.name = name
        self.type = type
        self.about = about
        self.required = required
        self.choices = choices
    }

    /// What goes in the empty field.
    public var hint: String {
        switch type.split(separator: "/").first.map(String.init) ?? type {
        case "integer": "nombre entier"
        case "number": "nombre"
        case "boolean": "oui ou non"
        case "array": "liste JSON"
        case "object": "objet JSON"
        default: ""
        }
    }
}

/// What "Essayer" needs to draw its form: `GET /api/workshop/tool/<slug>`.
public struct ToolSpec: Equatable, Sendable {
    public var slug: String
    public var about: String
    public var params: [ToolParam]
    /// The workshop's own voice tools act on the conversation they are
    /// called from: there is nothing to try without one.
    public var needsConversation: Bool

    public init(slug: String, about: String = "", params: [ToolParam] = [], needsConversation: Bool = false) {
        self.slug = slug
        self.about = about
        self.params = params
        self.needsConversation = needsConversation
    }

    public init?(json: [String: Any]) {
        guard let slug = (json["slug"] ?? json["name"]) as? String else { return nil }
        self.slug = slug
        about = json["description"] as? String ?? ""
        needsConversation = json["needs_conversation"] as? Bool ?? false
        params = (json["params"] as? [[String: Any]] ?? []).compactMap { row in
            guard let name = row["name"] as? String else { return nil }
            return ToolParam(name: name, type: row["type"] as? String ?? "string",
                             about: row["description"] as? String ?? "",
                             required: row["required"] as? Bool ?? false,
                             choices: row["choices"] as? [String] ?? [])
        }
    }

    /// The values typed, in the order of the form, without the empty ones:
    /// `lieu = Bordeaux · date = demain`.
    public func summary(of values: [String: String]) -> String {
        let filled = params.compactMap { param -> String? in
            guard let value = values[param.name]?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty
            else { return nil }
            return "\(param.name) = \(value)"
        }
        return filled.isEmpty ? "sans paramètre" : filled.joined(separator: " · ")
    }

    /// The first required field left empty.
    public func missing(in values: [String: String]) -> String? {
        params.first { param in
            param.required && (values[param.name] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }?.name
    }
}

/// One run of a tool outside a conversation: `POST /api/workshop/try`.
public struct ToolTrial: Equatable, Sendable {
    public var ok: Bool
    /// False when the values were refused before the tool was called.
    public var ran: Bool
    public var error: String?
    /// What the tool would have said while working.
    public var said: [String]
    public var elapsed: Double
    /// Tasks the tool left running, stopped at the end of the try (a timer).
    public var background: Int
    /// The values as typed, and in one line.
    public var arguments: [String: String]
    public var summary: String
    /// What the tool hands back to Olympia, as JSON and as lines to read.
    public var resultJSON: String?
    public var lines: [String]

    public init(json: [String: Any], arguments: [String: String] = [:], summary: String = "") {
        ok = json["ok"] as? Bool ?? false
        ran = json["ran"] as? Bool ?? false
        error = (json["error"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        said = json["said"] as? [String] ?? []
        elapsed = (json["elapsed"] as? NSNumber)?.doubleValue ?? 0
        background = (json["background"] as? NSNumber)?.intValue ?? 0
        self.arguments = arguments
        self.summary = summary
        let result = json["result"]
        if let result, !(result is NSNull) {
            resultJSON = Self.compact(result)
            lines = Self.lines(of: result)
        } else {
            resultJSON = nil
            lines = []
        }
    }

    /// `0,8 s`, `12 s`.
    public var took: String {
        elapsed < 10 ? String(format: "%.1f s", elapsed).replacingOccurrences(of: ".", with: ",") : "\(Int(elapsed.rounded())) s"
    }

    /// What goes with a revision request, so the agent sees what was judged.
    public var forRevision: [String: Any] {
        var body: [String: Any] = ["arguments": arguments, "said": said]
        if let error { body["error"] = error }
        if let resultJSON, let data = resultJSON.data(using: .utf8),
           let value = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) {
            body["result"] = value
        }
        return body
    }

    static func compact(_ value: Any) -> String {
        if let text = value as? String { return text }
        if let number = value as? NSNumber {
            return CFGetTypeID(number) == CFBooleanGetTypeID() ? (number.boolValue ? "oui" : "non") : number.stringValue
        }
        guard JSONSerialization.isValidJSONObject(value),
              let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes])
        else { return String(describing: value) }
        return String(decoding: data, as: UTF8.self)
    }

    /// A flat answer reads as `key : value` lines; anything else as JSON.
    static func lines(of result: Any) -> [String] {
        guard let fields = result as? [String: Any] else {
            return compact(result).split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        }
        return fields.keys.sorted().map { "\($0) : \(compact(fields[$0] ?? NSNull()))" }
    }
}
