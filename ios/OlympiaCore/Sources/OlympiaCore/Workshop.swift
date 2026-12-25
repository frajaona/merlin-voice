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

    public init(id: String, capability: String, userRequest: String? = nil, status: String,
                slug: String? = nil, worker: String? = nil, requestedAt: Date? = nil,
                buildingSince: Date? = nil, builtAt: Date? = nil, failedAt: Date? = nil) {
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

    public init(requests: [WorkshopRequest], active: Set<String> = [], log: [String] = []) {
        self.requests = requests
        self.active = active
        self.log = log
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
                builtAt: date("built_ts"), failedAt: date("failed_ts"))
        }.reversed()
        active = Set(json["active"] as? [String] ?? [])
        log = json["log"] as? [String] ?? []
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
        guard let start = log.lastIndex(where: { $0.contains("processing request: [\(request.capability)]") })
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
