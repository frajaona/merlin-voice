import Foundation
import Observation
import OlympiaCore

/// The workshop as the app sees it: polled from `GET /api/workshop`, the
/// endpoint the web dashboard uses. It needs the server and the token, not a
/// voice session, so the strand can be there before anyone connects.
@MainActor
@Observable
final class WorkshopModel {
    private(set) var state: WorkshopState?
    /// The last approve / dismiss that went wrong, shown in the sheet.
    private(set) var problem: String?
    /// The last one that went right.
    private(set) var notice: String?
    /// Requests with an approve / dismiss in flight.
    private(set) var working: Set<String> = []
    var showSheet = false { didSet { opened(showSheet) } }
    /// The Mac's floating workshop panel: the same list, outside the window.
    var showPanel = false { didSet { opened(showPanel) } }
    /// The "Outils" tab of the Mac window's side panel is the one shown.
    var showTab = false { didSet { opened(showTab) } }
    /// The full list is on screen: as a sheet, a floating panel or that tab.
    private var listShown: Bool { showSheet || showPanel || showTab }

    /// Tools approved while a conversation was on. The server loads the
    /// plugins when a conversation starts, so Olympia has these at her next
    /// one: until then the list shows them as approved, not in service.
    private(set) var awaiting: Set<String> = []
    /// Whether a conversation is on now. Set by the dialogue model.
    var conversationOn: @MainActor () -> Bool = { false }

    /// Tools whose revision was approved while a conversation was on: the
    /// version before stays in service until the next one.
    private(set) var revised: Set<String> = []

    /// A conversation just started: Olympia has every approved tool.
    func conversationStarted() {
        if !awaiting.isEmpty { awaiting = [] }
        if !revised.isEmpty { revised = [] }
    }

    /// The workshop sorted for the tools list.
    var board: WorkshopBoard? { state?.board(awaiting: awaiting, revised: revised) }

    /// The tool on the bench: being tried, or about to be revised. One at a
    /// time, in the "Outils" tab of the Mac's window.
    private(set) var bench: ToolBench?

    private func opened(_ open: Bool) {
        if open {
            poke()
        } else if !listShown {
            problem = nil
            notice = nil
        }
    }

    /// The request a "build" button starts: the oldest one waiting, and
    /// nothing while a build is running (the Mac builds one tool at a time).
    var nextToBuild: WorkshopRequest? {
        guard let state, state.building == nil else { return nil }
        return state.requests(in: .queued).last
    }

    var cue: WorkshopCue { state?.cue ?? .none }

    private let api: ServerAPI
    private let settings: AppSettings
    private var loop: Task<Void, Never>?
    private var fadeTask: Task<Void, Never>?
    private var visible = false
    private var fastUntil = Date.distantPast
    private var failures = 0
    /// Test hook: a made-up state, never replaced by the server's.
    private var frozen = false

    init(api: ServerAPI, settings: AppSettings) {
        self.api = api
        self.settings = settings
    }

    /// The app came to the front, or left it. Nothing is polled in the
    /// background: nobody is looking.
    func setVisible(_ visible: Bool) {
        self.visible = visible
        if visible { restart() } else { stop() }
    }

    /// Something just happened that may have changed the workshop (a build
    /// launched by voice, a button, the sheet opening): look now, and keep
    /// looking closely for a while.
    func poke() {
        fastUntil = Date().addingTimeInterval(45)
        if visible { restart() }
    }

    private var interval: Double {
        state?.building != nil || listShown || Date() < fastUntil ? 3 : 15
    }

    private func restart() {
        stop()
        guard !frozen else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.fetch()
                guard !Task.isCancelled else { return }
                try? await Task.sleep(for: .seconds(self.interval))
            }
        }
    }

    private func stop() {
        loop?.cancel()
        loop = nil
    }

    private func fetch() async {
        guard let base = settings.baseURL, !settings.token.isEmpty else {
            state = nil
            return
        }
        do {
            let json = try await api.get(base: base, path: "/api/workshop", token: settings.token)
            guard !Task.isCancelled, !frozen else { return }
            failures = 0
            let fresh = WorkshopState(json: json)
            var waiting = awaiting
            if let old = state, conversationOn() { waiting.formUnion(fresh.activated(since: old)) }
            waiting.formIntersection(fresh.active)
            if waiting != awaiting { awaiting = waiting }
            if let old = state, conversationOn() {
                // A revision approved since the last look, from anywhere.
                let before = Set(old.requests.filter { $0.approvedAt == nil }.map(\.id))
                let now = fresh.requests.filter { $0.approvedAt != nil && before.contains($0.id) }.compactMap(\.revises)
                if !now.isEmpty { revised.formUnion(now) }
            }
            if fresh != state { state = fresh }
        } catch {
            guard !Task.isCancelled else { return }
            // A strand that says "being built" for hours because the Mac went
            // to sleep would be a lie: after three misses, show nothing.
            failures += 1
            if failures >= 3, state != nil { state = nil }
        }
    }

    // MARK: Decisions

    /// Starts the build of a waiting request on the Mac.
    func build(_ request: WorkshopRequest) {
        act(on: request, path: "/api/workshop/build", body: ["ts": request.id],
            done: "Construction de « \(request.capability) » lancée.")
        poke()
    }

    /// Turns a candidate into a tool Olympia uses, from her next
    /// conversation. A revision takes the place of the tool it revises.
    func approve(_ request: WorkshopRequest) {
        guard let slug = request.slug else { return }
        if bench?.slug == slug { bench = nil }
        act(on: request, path: "/api/workshop/approve", body: ["slug": slug],
            done: request.revises == nil
                ? "« \(request.capability) » est activé. Olympia s'en sert dès la prochaine conversation."
                : "La révision de « \(request.capability) » remplace l'outil, dès la prochaine conversation.")
    }

    /// Puts back the version a revision replaced. Doing it twice undoes it.
    func revert(_ request: WorkshopRequest) {
        guard let slug = request.slug else { return }
        if bench?.slug == slug { bench = nil }
        act(on: request, path: "/api/workshop/revert", body: ["slug": slug],
            done: "« \(request.capability) » est revenu à sa version d'avant, dès la prochaine conversation.")
    }

    /// Cancels a waiting request, clears a failure, or rejects a candidate.
    func dismiss(_ request: WorkshopRequest) {
        if bench?.slug == request.slug, bench?.candidate == true { bench = nil }
        act(on: request, path: "/api/workshop/dismiss", body: ["ts": request.id],
            done: "« \(request.capability) » est écarté.")
    }

    private func act(on request: WorkshopRequest, path: String, body: [String: Any], done: String) {
        guard let base = settings.baseURL, !settings.token.isEmpty, !working.contains(request.id) else { return }
        let token = settings.token
        working.insert(request.id)
        problem = nil
        notice = nil
        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.api.post(base: base, path: path, token: token, body: body)
                self.notice = done
            } catch {
                self.problem = (error as? LinkError)?.message ?? error.localizedDescription
            }
            await self.fetch()
            self.working.remove(request.id)
            self.fade()
        }
    }

    /// The chip shows a result for a few seconds; the sheet, while it is open.
    private func fade() {
        fadeTask?.cancel()
        fadeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(7))
            guard !Task.isCancelled, let self, !self.listShown else { return }
            self.problem = nil
            self.notice = nil
        }
    }

    // MARK: The bench

    /// Puts a tool on the bench to try it: reads its parameters from the
    /// server, then shows one field for each. `candidate`: the version that
    /// waits for approval, not the one in service.
    func openTry(slug: String, candidate: Bool, title: String) {
        var fresh = ToolBench(slug: slug, candidate: candidate, title: title, step: .form)
        // The same tool again: what was typed is still there.
        if let bench, bench.slug == slug, bench.candidate == candidate {
            fresh.spec = bench.spec
            fresh.values = bench.values
            fresh.trial = bench.trial
        }
        bench = fresh
        guard fresh.spec == nil, let base = settings.baseURL, !settings.token.isEmpty, !frozen else { return }
        let token = settings.token
        Task { [weak self] in
            guard let self else { return }
            do {
                let json = try await self.api.get(
                    base: base, path: "/api/workshop/tool/\(slug)" + (candidate ? "?candidate=1" : ""), token: token)
                guard self.onBench(slug, candidate) else { return }
                if let spec = ToolSpec(json: json) {
                    self.bench?.spec = spec
                } else {
                    self.bench?.problem = "Le serveur n'a pas décrit cet outil."
                }
            } catch {
                guard self.onBench(slug, candidate) else { return }
                self.bench?.problem = Self.reason(error)
            }
        }
    }

    private func onBench(_ slug: String, _ candidate: Bool) -> Bool {
        bench?.slug == slug && bench?.candidate == candidate
    }

    /// A route the server does not have yet: it was started before this
    /// version of the workshop.
    private static func reason(_ error: Error) -> String {
        if case LinkError.server(let code, let detail) = error {
            if code == 404, detail == nil || detail == "Not Found" {
                return "Le serveur ne connaît pas encore cette fonction : il faut le redémarrer."
            }
            if code == 405 { return "Le serveur ne connaît pas encore cette fonction : il faut le redémarrer." }
        }
        return (error as? LinkError)?.message ?? error.localizedDescription
    }

    func setValue(_ value: String, for name: String) {
        bench?.values[name] = value
    }

    /// "Lancer": asks first, unless this tool was told not to ask again. A
    /// candidate always asks: nobody has read its code.
    func askToRun() {
        guard var bench, bench.step == .form || bench.step == .result, let spec = bench.spec else { return }
        if let missing = spec.missing(in: bench.values) {
            bench.problem = "\(missing) : obligatoire"
            bench.step = .form
            self.bench = bench
            return
        }
        bench.problem = nil
        self.bench = bench
        if !bench.candidate, runsWithoutAsking(bench.slug) {
            run()
        } else {
            self.bench?.step = .confirm
        }
    }

    /// Runs the tool for real, on the server, outside any conversation.
    func run(askNoMore: Bool = false) {
        guard let bench, let spec = bench.spec, bench.step != .running,
              let base = settings.baseURL, !settings.token.isEmpty
        else { return }
        if askNoMore, !bench.candidate { setRunsWithoutAsking(bench.slug) }
        let token = settings.token
        let (slug, candidate, values) = (bench.slug, bench.candidate, bench.values)
        let typed = values.filter { !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        self.bench?.step = .running
        self.bench?.problem = nil
        Task { [weak self] in
            guard let self else { return }
            do {
                let json = try await self.api.post(
                    base: base, path: "/api/workshop/try", token: token,
                    body: ["slug": slug, "candidate": candidate, "arguments": typed], patient: true)
                guard self.onBench(slug, candidate), self.bench?.step == .running else { return }
                self.bench?.trial = ToolTrial(json: json, arguments: typed, summary: spec.summary(of: values))
                self.bench?.step = .result
            } catch {
                guard self.onBench(slug, candidate), self.bench?.step == .running else { return }
                self.bench?.problem = Self.reason(error)
                self.bench?.step = .form
            }
        }
    }

    /// Back to the form, from the question or the result.
    func backToForm() {
        guard bench?.step != .running, bench?.step != .sending else { return }
        bench?.step = .form
    }

    /// Puts a tool in service on the bench to say what should change. The
    /// last try of that tool goes with the request, unless it is taken off.
    func openPrompt(slug: String, title: String) {
        var fresh = ToolBench(slug: slug, candidate: false, title: title, step: .prompt)
        if let bench, bench.slug == slug, !bench.candidate {
            fresh.spec = bench.spec
            fresh.values = bench.values
            fresh.trial = bench.trial
            fresh.instruction = bench.instruction
        }
        fresh.attached = fresh.trial?.ran == true
        bench = fresh
    }

    func setInstruction(_ text: String) {
        bench?.instruction = text
    }

    func detachTrial() {
        bench?.attached = false
    }

    /// Sends the revision to the workshop, which starts on it at once. The
    /// tool in service is not touched until a person approves the result.
    func sendRevision() {
        guard let bench, bench.step == .prompt, let base = settings.baseURL, !settings.token.isEmpty else { return }
        let instruction = bench.instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard instruction.count >= 3 else {
            self.bench?.problem = "Dis en quelques mots ce qu'il faut changer."
            return
        }
        var body: [String: Any] = ["slug": bench.slug, "instruction": instruction]
        if bench.attached, let trial = bench.trial { body["test"] = trial.forRevision }
        let token = settings.token
        let (slug, title) = (bench.slug, bench.title)
        self.bench?.step = .sending
        self.bench?.problem = nil
        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.api.post(base: base, path: "/api/workshop/revise", token: token, body: body)
                if self.onBench(slug, false) { self.bench = nil }
                self.problem = nil
                self.notice = "Révision de « \(title) » envoyée à l'atelier. L'outil actuel reste en service."
                self.poke()
            } catch {
                guard self.onBench(slug, false) else { return }
                self.bench?.problem = Self.reason(error)
                self.bench?.step = .prompt
            }
        }
    }

    func closeBench() {
        bench = nil
    }

    /// Tools that run from "Lancer" without the question, because their
    /// owner ticked "Ne plus demander pour cet outil".
    private static let noQuestionKey = "workshop.triesWithoutAsking"

    func runsWithoutAsking(_ slug: String) -> Bool {
        (UserDefaults.standard.stringArray(forKey: Self.noQuestionKey) ?? []).contains(slug)
    }

    private func setRunsWithoutAsking(_ slug: String) {
        var slugs = UserDefaults.standard.stringArray(forKey: Self.noQuestionKey) ?? []
        guard !slugs.contains(slug), !frozen else { return }
        slugs.append(slug)
        UserDefaults.standard.set(slugs, forKey: Self.noQuestionKey)
    }

    #if DEBUG
    /// Shows a workshop that does not exist, to look at the strand and the
    /// sheet without launching a real build.
    func freeze(_ sample: WorkshopState, awaiting: Set<String> = [], revised: Set<String> = []) {
        frozen = true
        stop()
        state = sample
        self.awaiting = awaiting
        self.revised = revised
    }

    /// Shows a made-up moment of the bench, without a server.
    func freeze(bench: ToolBench) {
        self.bench = bench
    }

    /// Back to the server's workshop.
    func unfreeze() {
        guard frozen else { return }
        frozen = false
        state = nil
        awaiting = []
        revised = []
        bench = nil
        if visible { restart() }
    }
    #endif
}

/// A tool on the bench, and where the person is with it.
struct ToolBench: Equatable {
    enum Step: Equatable {
        /// One field per parameter.
        case form
        /// "This runs for real": the last look before it does.
        case confirm
        case running
        case result
        /// What should change, in words.
        case prompt
        case sending
    }

    var slug: String
    /// The version that waits for approval, not the one in service.
    var candidate: Bool
    var title: String
    var step: Step
    /// Nil until the server has described the tool.
    var spec: ToolSpec?
    var values: [String: String] = [:]
    var trial: ToolTrial?
    var problem: String?
    var instruction = ""
    /// The last try goes with the revision request.
    var attached = false

    /// Trying, as opposed to writing what should change.
    var trying: Bool { step != .prompt && step != .sending }
}
