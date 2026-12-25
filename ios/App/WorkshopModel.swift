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
    /// The full list is on screen, as a sheet or as a floating panel.
    private var listShown: Bool { showSheet || showPanel }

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

    /// Turns a candidate into a tool Olympia uses, from her next conversation.
    func approve(_ request: WorkshopRequest) {
        guard let slug = request.slug else { return }
        act(on: request, path: "/api/workshop/approve", body: ["slug": slug],
            done: "« \(request.capability) » est activé. Olympia s'en sert dès la prochaine conversation.")
    }

    /// Cancels a waiting request, clears a failure, or rejects a candidate.
    func dismiss(_ request: WorkshopRequest) {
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

    #if DEBUG
    /// Shows a workshop that does not exist, to look at the strand and the
    /// sheet without launching a real build.
    func freeze(_ sample: WorkshopState) {
        frozen = true
        stop()
        state = sample
    }

    /// Back to the server's workshop.
    func unfreeze() {
        guard frozen else { return }
        frozen = false
        state = nil
        if visible { restart() }
    }
    #endif
}
