import Foundation
import Network
import Observation
import OlympiaCore
import os

/// How typed turns on the Mac reach OpenClaw.
enum OpenClawMode: String, CaseIterable, Identifiable {
    /// Merlin routes local tools vs OpenClaw; `/oc …` forces direct anytime.
    case auto
    /// Every typed turn skips Merlin's LLM and streams straight from OpenClaw;
    /// `/merlin …` forces Merlin for one turn.
    case direct

    var id: String { rawValue }
    var title: String {
        switch self {
        case .auto: return "Auto (Merlin décide)"
        case .direct: return "Direct OpenClaw"
        }
    }
}

/// Which OpenClaw conversation thread the Mac writes to.
enum OpenClawSession: String, CaseIterable, Identifiable {
    /// Isolated thread that rotates automatically after 30 min idle (or `/new`).
    case ephemeral
    /// Shared persistent `agent:main:main` thread (Control UI & OpenClaw iOS).
    case main

    var id: String { rawValue }
    var title: String {
        switch self {
        case .ephemeral: return "Éphémère (reset après 30 min)"
        case .main: return "Partagé (main)"
        }
    }
}

/// What the person chose, kept across launches. The token is in the Keychain.
@MainActor
@Observable
final class AppSettings {
    var server: String { didSet { defaults.set(server, forKey: "server") } }
    var token: String { didSet { Keychain.write(token, account: "token") } }
    /// Session language, `fr` or `en`: sent with the offer, the server builds
    /// the whole pipeline for it.
    var lang: String { didSet { defaults.set(lang, forKey: "lang") } }
    /// Enrolled first name typed turns are attributed to (optional). Unused on
    /// the Mac, which speaks for one person: `DeviceIdentity`.
    var speaker: String { didSet { defaults.set(speaker, forKey: "speaker") } }
    /// Typed questions answered out loud, or only in the thread.
    var speakReplies: Bool { didSet { defaults.set(speakReplies, forKey: "speakReplies") } }
    var keepAwake: Bool { didSet { defaults.set(keepAwake, forKey: "keepAwake") } }
    /// Open the session, microphone included, as soon as the app opens.
    var autoConnect: Bool { didSet { defaults.set(autoConnect, forKey: "autoConnect") } }
    var panelOpen: Bool { didSet { defaults.set(panelOpen, forKey: "panelOpen") } }
    /// Which animation the orb wears, and how: to compare them on the device.
    var orbStyle: OrbStyle { didSet { defaults.set(orbStyle.rawValue, forKey: "orbStyle") } }
    var orbPalette: OrbPalette { didSet { defaults.set(orbPalette.rawValue, forKey: "orbPalette") } }
    var orbLarge: Bool { didSet { defaults.set(orbLarge, forKey: "orbLarge") } }
    /// The Mac's floating ball: shown or not, how it is framed, its size
    /// (1 = 64 points at rest, 104 in a dialogue). Unused on iPhone and iPad.
    var widgetOn: Bool { didSet { defaults.set(widgetOn, forKey: "widgetOn") } }
    var ballFrame: BallFrame { didSet { defaults.set(ballFrame.rawValue, forKey: "ballFrame") } }
    var ballScale: Double { didSet { defaults.set(ballScale, forKey: "ballScale") } }
    /// What the Mac's menu bar shows: the orb in small, or the first dot.
    var menuBarIcon: MenuBarIcon { didSet { defaults.set(menuBarIcon.rawValue, forKey: "menuBarIcon") } }
    /// The Mac's global key: does what a click on the ball does, from any app.
    var hotKey: BallHotKey { didSet { defaults.set(hotKey.rawValue, forKey: "hotKey") } }
    /// The Mac's ball is written to, not spoken to: the session opens without
    /// the microphone, and a click on the ball opens a field to type in.
    /// Changed through `DialogueModel.setTextOnly`, which reopens the session.
    var textOnly: Bool { didSet { defaults.set(textOnly, forKey: "textOnly") } }
    /// How typed Mac turns route to OpenClaw (`auto` or `direct`).
    var openclawMode: OpenClawMode { didSet { defaults.set(openclawMode.rawValue, forKey: "openclawMode") } }
    /// Which OpenClaw thread Mac turns use (`ephemeral` or `main`).
    var openclawSession: OpenClawSession { didSet { defaults.set(openclawSession.rawValue, forKey: "openclawSession") } }

    private let defaults = UserDefaults.standard

    init() {
        defaults.register(defaults: ["lang": "fr", "speakReplies": true, "keepAwake": true, "autoConnect": true, "panelOpen": true,
                                     "widgetOn": true, "ballScale": 1.0])
        server = defaults.string(forKey: "server") ?? ""
        token = Keychain.read("token")
        lang = defaults.string(forKey: "lang") == "en" ? "en" : "fr"
        speaker = defaults.string(forKey: "speaker") ?? ""
        speakReplies = defaults.bool(forKey: "speakReplies")
        keepAwake = defaults.bool(forKey: "keepAwake")
        autoConnect = defaults.bool(forKey: "autoConnect")
        panelOpen = defaults.bool(forKey: "panelOpen")
        orbStyle = OrbStyle(rawValue: defaults.string(forKey: "orbStyle") ?? "") ?? .ribbons
        orbPalette = OrbPalette(rawValue: defaults.string(forKey: "orbPalette") ?? "") ?? .sphere
        orbLarge = defaults.bool(forKey: "orbLarge")
        var widget = defaults.bool(forKey: "widgetOn")
        var frame = BallFrame(rawValue: defaults.string(forKey: "ballFrame") ?? "") ?? .metal
        var scale = defaults.double(forKey: "ballScale")
        var icon = MenuBarIcon(rawValue: defaults.string(forKey: "menuBarIcon") ?? "") ?? .orb
        var text = defaults.bool(forKey: "textOnly")
        #if DEBUG
        // For one launch only: set here, these are not written back.
        let environment = ProcessInfo.processInfo.environment
        if let value = environment["OLYMPIA_TEST_WIDGET"] { widget = value == "1" }
        if let value = environment["OLYMPIA_TEST_FRAME"].flatMap(BallFrame.init(rawValue:)) { frame = value }
        if let value = environment["OLYMPIA_TEST_BALL_SCALE"].flatMap(Double.init) { scale = value }
        if let value = environment["OLYMPIA_TEST_MENUBAR"].flatMap(MenuBarIcon.init(rawValue:)) { icon = value }
        if let value = environment["OLYMPIA_TEST_TEXT_ONLY"] { text = value == "1" }
        #endif
        var key = BallHotKey(rawValue: defaults.string(forKey: "hotKey") ?? "") ?? .controlOptionSpace
        #if DEBUG
        if let value = ProcessInfo.processInfo.environment["OLYMPIA_TEST_HOTKEY"].flatMap(BallHotKey.init(rawValue:)) { key = value }
        #endif
        hotKey = key
        widgetOn = widget
        ballFrame = frame
        ballScale = min(3, max(0.5, scale))
        menuBarIcon = icon
        textOnly = text
        openclawMode = OpenClawMode(rawValue: defaults.string(forKey: "openclawMode") ?? "") ?? .auto
        openclawSession = OpenClawSession(rawValue: defaults.string(forKey: "openclawSession") ?? "") ?? .ephemeral
    }

    var baseURL: URL? { ServerAddress.normalize(server) }
    var isConfigured: Bool { baseURL != nil && !token.isEmpty }
}

/// The one observable state of the app: link ↔ dialogue ↔ screen.
@MainActor
@Observable
final class DialogueModel {
    let settings = AppSettings()
    private(set) var dialogue = Dialogue()

    private(set) var micOn = true
    private(set) var soundOn = true
    /// A retry is pending or running after a drop (the orb says "reconnexion").
    private(set) var isRetrying = false
    /// A short message under the buttons (result of Chut / Réveiller).
    private(set) var note: String?
    /// A certificate the server presented that nobody approved yet.
    var certificateToApprove: String?
    var showSettings = false

    /// Test hook: shows a state without a server.
    var orbOverride: OrbState?
    var orb: OrbState { orbOverride ?? dialogue.orb }

    private let api = ServerAPI()
    /// Tools being built for Olympia: the gold strand on the orb, the sheet.
    let workshop: WorkshopModel
    /// Olympia's own tools that change the workshop: when she calls one,
    /// the app looks at the workshop at once instead of at its next round.
    private static let workshopTools: Set<String> = ["request_feature", "build_skill", "approve_skill", "workshop_status"]
    private let link: WebRTCLink
    private let pathMonitor = NWPathMonitor()
    private var wantsLink = false
    private var activeConfig: LinkConfig?
    private var attempt = 0
    private var connectTask: Task<Void, Never>?
    private var retryTask: Task<Void, Never>?
    private var tickTask: Task<Void, Never>?
    private var noteTask: Task<Void, Never>?
    /// The voice was cut by a touch on the orb; it returns with the next answer.
    private var cutUntilQuiet = false
    /// Checks the microphone after a screen capture (`screenCaptureChanged`).
    private var captureTask: Task<Void, Never>?
    private static let captureLog = Logger(subsystem: "com.merlin.olympia", category: "capture")
    /// Called each time a session comes up (the Mac's pill sends what waited).
    var onLinkUp: (@MainActor () -> Void)?

    init() {
        link = WebRTCLink(api: api)
        workshop = WorkshopModel(api: api, settings: settings)
        workshop.conversationOn = { [weak self] in self?.dialogue.isConnected ?? false }
        // Text only is silent until "Voix" is ticked.
        soundOn = !settings.textOnly
        link.onEvent = { [weak self] event in self?.handle(event) }
        pathMonitor.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            Task { @MainActor in self?.networkReturned() }
        }
        pathMonitor.start(queue: .main)
    }

    // MARK: Gestures

    /// One finger on the orb. Offline: connect. Speaking: cut her off.
    /// Microphone off: give the floor back to the voice.
    func orbTapped() {
        switch dialogue.orb {
        case .offline, .error:
            connect()
        case .speaking:
            stop()
        case .opening:
            break
        case .idle, .listening, .thinking, .privacy:
            if !micOn { toggleMic() }
        }
    }

    /// Stops the answer in flight, spoken or still being written.
    func stop() {
        guard dialogue.isConnected else { return }
        if dialogue.orb == .speaking {
            // Silence the app at once, and ask the bot to stop: it answers
            // with bot-stopped-speaking, which gives the sound back. With a
            // server that predates the interrupt message, the app just stays
            // silent until the sentence ends.
            cutUntilQuiet = true
            link.soundEnabled = false
        }
        link.send(RTVI.interrupt(id: "cut-\(Int(Date().timeIntervalSince1970 * 1000))"))
        dialogue.stopped(now: Date())
        refresh()
    }

    func toggleMic() {
        micOn.toggle()
        link.micEnabled = micOn
    }

    func toggleSound() {
        soundOn.toggle()
        cutUntilQuiet = false
        link.soundEnabled = soundOn
    }

    func setLanguage(_ lang: String) {
        guard lang != settings.lang else { return }
        settings.lang = lang
        if wantsLink { connect() }
    }

    /// Text only on or off (the Mac's ball). A live session is reopened:
    /// the microphone is part of what is negotiated when it opens.
    func setTextOnly(_ on: Bool) {
        guard on != settings.textOnly else { return }
        settings.textOnly = on
        soundOn = !on
        cutUntilQuiet = false
        link.soundEnabled = soundOn
        if wantsLink { connect() }
    }

    // MARK: Link

    private func config(_ base: URL) -> LinkConfig {
        LinkConfig(base: base, token: settings.token, lang: settings.lang, mic: !settings.textOnly,
                   identity: DeviceIdentity.current)
    }

    func connect() {
        guard let base = settings.baseURL, !settings.token.isEmpty else {
            showSettings = true
            return
        }
        activeConfig = config(base)
        wantsLink = true
        attempt = 0
        open()
    }

    /// The app just opened: connect without waiting for a touch, when the
    /// person wants that and the server is known. "Déconnecter" then holds
    /// until the next touch on the orb or the next opening of the app.
    func connectOnLaunch() {
        #if DEBUG
        // A launch that sets test switches decides for itself. The remote
        // alone changes nothing to the launch: the app opens as it always does.
        guard !ProcessInfo.processInfo.environment.keys.contains(where: {
            $0.hasPrefix("OLYMPIA_TEST_") && $0 != "OLYMPIA_TEST_REMOTE"
        }) else { return }
        #endif
        guard settings.autoConnect, settings.isConfigured, !wantsLink, dialogue.orb == .offline else { return }
        connect()
    }

    func disconnect() {
        wantsLink = false
        isRetrying = false
        connectTask?.cancel()
        retryTask?.cancel()
        link.close()
        dialogue.linkDown()
        refresh()
    }

    /// Settings were closed: apply what changed to a live session.
    func settingsClosed() {
        workshop.poke()
        guard wantsLink || dialogue.orb == .error else { return }
        guard let base = settings.baseURL, !settings.token.isEmpty else { return disconnect() }
        if activeConfig != config(base) || dialogue.orb == .error {
            connect()
        }
    }

    func approveCertificate() {
        guard let fingerprint = certificateToApprove, let base = settings.baseURL else { return }
        ServerAPI.storePin(fingerprint, for: base)
        certificateToApprove = nil
        connect()
    }

    private func open() {
        guard let config = activeConfig else { return }
        connectTask?.cancel()
        retryTask?.cancel()
        dialogue.listens = config.mic
        dialogue.linkOpening()
        refresh()
        connectTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.link.connect(config)
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                self.failed(error as? LinkError ?? .unreachable(error.localizedDescription))
            }
        }
    }

    private func handle(_ event: WebRTCLink.Event) {
        switch event {
        case .up:
            attempt = 0
            isRetrying = false
            link.micEnabled = micOn
            link.soundEnabled = soundOn
            cutUntilQuiet = false
            dialogue.linkUp()
            workshop.conversationStarted()
            workshop.poke()
            refresh()
            onLinkUp?()
            return
        case .down:
            failed(.timeout)
            return
        case .message(let message):
            #if DEBUG
            if Self.logsEvents { fputs(String(format: "OLYMPIA event %.2f %@\n", Date().timeIntervalSince(Self.launched), "\(message)"), stderr) }
            #endif
            dialogue.apply(message, now: Date())
            if case .toolStarted(_, let name) = message, Self.workshopTools.contains(name) {
                workshop.poke()
            } else if case .toolStopped = message {
                workshop.poke()
            }
            if cutUntilQuiet, message == .botStoppedSpeaking {
                cutUntilQuiet = false
                link.soundEnabled = soundOn
            }
        }
        refresh()
    }

    private func failed(_ error: LinkError) {
        link.close()
        if error.needsAttention {
            wantsLink = false
            isRetrying = false
            dialogue.linkFailed(error.message)
            switch error {
            case .untrustedCertificate(let fingerprint): certificateToApprove = fingerprint
            case .unauthorized, .notConfigured: showSettings = true
            default: break
            }
        } else if wantsLink {
            // Bot restarting, Wi-Fi roam, Mac asleep: keep trying, gently.
            attempt += 1
            isRetrying = true
            dialogue.linkOpening()
            let delay = min(15, pow(2, Double(attempt - 1)))
            retryTask?.cancel()
            retryTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled else { return }
                self?.open()
            }
        } else {
            dialogue.linkFailed(error.message)
        }
        refresh()
    }

    private func networkReturned() {
        // Waiting out a back-off while the network just came back is silly.
        guard wantsLink, isRetrying, dialogue.orb == .opening, retryTask != nil else { return }
        open()
    }

    // MARK: Talking to the bot

    /// Who typed turns are attributed to: the device's one identity, or on a
    /// shared device the first name in Settings (optional).
    private var writer: String {
        DeviceIdentity.current ?? settings.speaker.trimmingCharacters(in: .whitespaces)
    }

    func send(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, dialogue.isConnected else { return }
        // Text only: "Voix" alone decides, and it starts unticked.
        #if os(macOS)
        let ocMode: String? = settings.openclawMode.rawValue
        let ocSession: String? = settings.openclawSession.rawValue
        #else
        let ocMode: String? = nil
        let ocSession: String? = nil
        #endif
        link.send(RTVI.chat(
            text: text,
            speak: (settings.textOnly || settings.speakReplies) && soundOn,
            speaker: writer,
            id: "chat-\(Int(Date().timeIntervalSince1970 * 1000))",
            openclawMode: ocMode,
            openclawSession: ocSession))
        dialogue.typed(text, now: Date())
        refresh()
    }

    /// "Olympia chut" as a button: privacy hold for the current exchange.
    func hush() {
        guard let speaker = DeviceIdentity.current ?? dialogue.lastSpeaker ?? (writer.isEmpty ? nil : writer) else {
            return show("Aucun échange en cours à arrêter")
        }
        call("/api/stop", body: ["speaker": speaker]) { json in
            (json["stopped"] as? Int ?? 0) > 0
                ? "Mode privé pour \(speaker)"
                : "Aucune session active pour \(speaker)"
        }
    }

    /// The guaranteed way out of the privacy hold.
    func wake() {
        call("/api/resume", body: nil) { json in
            (json["resumed"] as? Int ?? 0) > 0 ? "Mode privé levé" : "Aucune session en mode privé"
        }
    }

    private func call(_ path: String, body: [String: Any]?, summary: @escaping ([String: Any]) -> String) {
        guard let base = settings.baseURL, !settings.token.isEmpty else { return }
        let token = settings.token
        Task { [weak self] in
            guard let self else { return }
            do {
                let json = try await self.api.post(base: base, path: path, token: token, body: body)
                self.show(summary(json))
            } catch {
                self.show((error as? LinkError)?.message ?? error.localizedDescription)
            }
        }
    }

    private func show(_ text: String) {
        note = text
        noteTask?.cancel()
        noteTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            self?.note = nil
        }
    }

    // MARK: Screen capture

    /// The live session's own audio counters (`WebRTCLink.rawAudio`).
    func rawAudio() async -> [String: [String: Double]] { await link.rawAudio() }

    /// The screen started or stopped being mirrored or recorded.
    ///
    /// While it is mirrored, iOS hands the app silence in place of the
    /// microphone, and the session stays deaf once the mirror has stopped:
    /// only a new session hears again (measured 2026-12-26). So when a
    /// capture ends, listen to the microphone's counters for a moment, and
    /// if they have not moved, reopen the session. Nothing is done while
    /// the capture runs: a new session would be just as deaf.
    func screenCaptureChanged(_ captured: Bool) {
        captureTask?.cancel()
        guard !captured else { return }
        captureTask = Task { [weak self] in
            // The audio route settles first.
            try? await Task.sleep(for: .seconds(1))
            guard let self, !Task.isCancelled, self.hearsThroughMic else { return }
            let before = await self.link.rawAudio()["mic"]
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, self.hearsThroughMic else { return }
            let after = await self.link.rawAudio()["mic"]
            guard MicSilence.isDigital(from: before, to: after, atLeast: 1) == true else { return }
            // Not in the middle of an answer: a typed turn may be running.
            for _ in 0..<120 where self.dialogue.isWorking || self.dialogue.orb == .speaking {
                try? await Task.sleep(for: .milliseconds(500))
            }
            guard !Task.isCancelled, self.hearsThroughMic else { return }
            Self.captureLog.notice("OLYMPIA capture ended, microphone silent: session reopened")
            self.show("Micro coupé par la recopie d’écran : session rouverte")
            self.connect()
        }
    }

    /// A session is up and its microphone is meant to be heard.
    private var hearsThroughMic: Bool {
        wantsLink && dialogue.isConnected && micOn && activeConfig?.mic == true
    }

    // MARK: Housekeeping

    /// After every change: wake up when the current transient state lapses,
    /// and keep the screen on while a session is live.
    private func refresh() {
        tickTask?.cancel()
        if let deadline = dialogue.deadline {
            tickTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow) + 0.02))
                guard !Task.isCancelled, let self else { return }
                self.dialogue.tick(now: Date())
                self.refresh()
            }
        }
        KeepAwake.set(settings.keepAwake && dialogue.isConnected)
    }

    // MARK: Test hooks

    #if DEBUG
    /// `OLYMPIA_TEST_EVENTS=1`: every event of the server on the error output.
    static var logsEvents = false
    static let launched = Date()

    /// `OLYMPIA_TEST_PILL_SCENE`: a moment of the Mac's pill without a
    /// server. Returns the thread entry of the question asked, whether the
    /// field is open and what is written in it.
    func pillScene(_ name: String) -> (turn: Int?, open: Bool, draft: String) {
        let question = "Qu’est-ce qu’il reste à acheter ?"
        let short = "Il reste du beurre, des œufs, du café et des éponges."
        let long = "Lundi, rien de prévu. Mardi à 18 h, réunion à l’école. Mercredi, piscine à 14 h. Jeudi soir, dîner chez les voisins à 19 h 30. Vendredi, les encombrants passent : il faut sortir le vieux fauteuil la veille. Samedi matin, marché, puis l’anniversaire de Léa à 15 h."
        let now = Date()
        var sample = Dialogue()
        sample.listens = !settings.textOnly
        sample.timing.thinkingMax = 3600
        sample.linkOpening()
        sample.linkUp()
        var turn: Int?
        var open = true
        var draft = ""
        func ask(_ events: [RTVIEvent]) {
            sample.typed(question, now: now)
            turn = sample.entries.last?.id
            for event in events { sample.apply(event, now: now) }
        }
        switch name {
        case "typing":
            draft = question
        case "long":
            draft = "Ajoute du lait, des œufs et de la farine à la liste de courses, et rappelle-moi d’acheter des piles en rentrant"
        case "thinking":
            ask([.botLLMStarted])
        case "tool":
            ask([.botLLMStarted, .toolStarted(id: "t1", name: "family_lists")])
        case "answering":
            ask([.botLLMStarted, .botLLMText("Il reste du beurre, des œufs,")])
        case "answer", "closed", "next":
            ask([.botLLMStarted, .botLLMText(short), .botLLMStopped])
            sample.tick(now: now.addingTimeInterval(5))
            open = name != "closed"
            if name == "next" { draft = "Ajoute des piles à la liste\nEt du lait" }
        case "more":
            ask([.botLLMStarted, .botLLMText(long), .botLLMStopped])
            sample.tick(now: now.addingTimeInterval(5))
        case "error", "down":
            sample.linkFailed(LinkError.timeout.message)
            if name == "error" { draft = question }
        case "rest":
            open = false
        default:
            break
        }
        dialogue = sample
        refresh()
        return (turn, open, draft)
    }

    /// The part of the test switches that only changes what is shown: the
    /// orb's state, a simulated voice, a made-up workshop. Also behind the
    /// Mac app's "Aperçu" menu.
    func applyPreviewHooks(_ environment: [String: String]) {
        if let style = environment["OLYMPIA_TEST_ORB"].flatMap(OrbStyle.init(rawValue:)) {
            settings.orbStyle = style
        }
        if let palette = environment["OLYMPIA_TEST_PALETTE"].flatMap(OrbPalette.init(rawValue:)) {
            settings.orbPalette = palette
        }
        if let sheet = environment["OLYMPIA_TEST_SHEET"] {
            showSettings = sheet == "settings"
            workshop.showSheet = sheet == "workshop"
        }
        if environment["OLYMPIA_TEST_WORKSHOP"] == "board" {
            // One request in every state, for the tools list.
            let now = Date()
            func request(_ name: String, _ capability: String, _ said: String?, _ status: String,
                         slug: String? = nil, minutes: Double) -> WorkshopRequest {
                WorkshopRequest(
                    id: "essai-\(name)", capability: capability, userRequest: said, status: status, slug: slug,
                    worker: status == "pending" ? nil : "agy",
                    requestedAt: now.addingTimeInterval(-minutes * 60),
                    buildingSince: status == "pending" ? nil : now.addingTimeInterval(-minutes * 60 + 90),
                    builtAt: status == "built" ? now.addingTimeInterval(-minutes * 60 + 141) : nil,
                    failedAt: status == "failed" ? now.addingTimeInterval(-minutes * 60 + 250) : nil)
            }
            workshop.freeze(WorkshopState(
                requests: Self.sampleRevisions(environment["OLYMPIA_TEST_REVISION"], now: now) + [
                    // One build at a time: with a revision in the picture, this one waits its turn.
                    request("cantine", "lire le menu de la cantine (essai)", "Qu'est-ce que les enfants mangent à la cantine demain ?",
                            environment["OLYMPIA_TEST_REVISION"] == nil ? "building" : "pending", minutes: 2.1),
                    request("salon", "lire la température du salon (essai)", "Olympia, il fait combien dans le salon ?", "pending", minutes: 95),
                    request("maree", "donner les horaires de marée (essai)", "La marée est haute à quelle heure demain à Arcachon ?", "built", slug: "essai_horaires_maree", minutes: 190),
                    request("train", "donner les horaires de train (essai)", "Le prochain train pour Paris part à quelle heure ?", "failed", minutes: 1500),
                    request("air", "dire la qualité de l'air (essai)", "Est-ce que l'air est bon dehors aujourd'hui ?", "built", slug: "essai_qualite_air", minutes: 2900),
                    request("heure", "donner l'heure et la date (essai)", nil, "built", slug: "essai_heure", minutes: 5800),
                    request("meteo", "voir la météo d'un lieu (essai)", "Quel temps fera-t-il demain à Bordeaux ?", "built", slug: "essai_meteo", minutes: 9000),
                    request("minuteur", "mettre un minuteur (essai)", "Peux-tu mettre un minuteur de 10 minutes ?", "built", slug: "essai_minuteur", minutes: 190000),
                ],
                active: ["essai_qualite_air", "essai_heure", "essai_meteo", "essai_minuteur", "sonos_controle", "sonos_musique",
                         "home_assistant", "family_lists", "brain_search", "web_search", "outil_sans_nom_connu"],
                log: [
                    "2026-12-26T09:41:00 processing request: [donner les horaires de train (essai)] -> essai_horaires_train",
                    "2026-12-26T09:41:00 worker agy (essai) starting",
                    "2026-12-26T09:44:10 worker agy candidate rejected: import interdit: socket",
                    "2026-12-26T09:44:10 all workers failed for 'essai_horaires_train'",
                    "2026-12-27T18:06:00 processing request: [donner les horaires de marée (essai)] -> essai_horaires_maree",
                    "2026-12-27T18:06:00 worker agy (essai) starting",
                    "2026-12-27T18:06:51 worker agy (essai) exited rc=0; tail: Limite : aucune source de marée réelle n'a été interrogée.",
                    "2026-12-27T18:06:52 candidate 'essai_horaires_maree' built by agy (committed=True)",
                    "2026-12-27T21:04:00 processing request: [lire le menu de la cantine (essai)] -> essai_menu_cantine",
                    "2026-12-27T21:04:00 worker agy (essai) starting",
                ],
                revertible: environment["OLYMPIA_TEST_REVISION"] == "done" ? ["essai_meteo"] : []),
                awaiting: ["essai_qualite_air"])
            if let moment = environment["OLYMPIA_TEST_BENCH"], let bench = Self.sampleBench(moment) {
                workshop.freeze(bench: bench)
            }
        } else if let stage = environment["OLYMPIA_TEST_WORKSHOP"] {
            let status = ["building": "building", "ready": "built", "failed": "failed"][stage] ?? "pending"
            let now = Date()
            workshop.freeze(WorkshopState(
                requests: [
                    WorkshopRequest(
                        id: "essai-1", capability: "horaires de marée (essai)",
                        userRequest: "Olympia, à quelle heure est la marée haute ?", status: status,
                        slug: status == "built" ? "essai_horaires_de_maree" : nil,
                        worker: status == "built" ? "agy" : nil,
                        requestedAt: now.addingTimeInterval(-600),
                        buildingSince: status == "pending" ? nil : now.addingTimeInterval(-42),
                        builtAt: status == "built" ? now : nil,
                        failedAt: status == "failed" ? now : nil),
                    WorkshopRequest(id: "essai-0", capability: "mettre un minuteur (essai)", status: "built",
                                    slug: "essai_minuteur", worker: "agy"),
                ],
                active: ["essai_minuteur"],
                log: [
                    "2026-12-23T23:13:30 processing request: [horaires de marée (essai)] -> essai_horaires_de_maree",
                    "2026-12-23T23:13:30 worker agy (essai) starting",
                    status == "failed"
                        ? "2026-12-23T23:14:20 worker agy candidate rejected: import interdit: subprocess"
                        : "2026-12-23T23:14:20 worker agy (essai) exited rc=0; tail: Limite : aucune source de marée réelle n'a été interrogée.",
                    status == "built"
                        ? "2026-12-23T23:14:21 candidate 'essai_horaires_de_maree' built by agy (committed=True)"
                        : "2026-12-23T23:14:21 notify: sent",
                ]))
        }
        if let amplitude = environment["OLYMPIA_TEST_AMPLITUDE"].flatMap(Double.init) {
            SoundLevel.shared.simulate(amplitude)
        }
        if let state = environment["OLYMPIA_TEST_STATE"].flatMap(OrbState.init(rawValue:)) {
            orbOverride = state
        }
    }

    /// With the made-up board: a revision of the weather tool, on its way
    /// (`building`), waiting for approval (`ready`) or approved (`done`).
    private static func sampleRevisions(_ moment: String?, now: Date) -> [WorkshopRequest] {
        guard let moment, ["building", "ready", "done"].contains(moment) else { return [] }
        return [WorkshopRequest(
            id: "essai-meteo-revision", capability: "voir la météo d'un lieu (essai)",
            userRequest: "Annonce aussi le vent, et dis s'il faut un parapluie.",
            status: moment == "building" ? "building" : "built",
            slug: moment == "building" ? nil : "essai_meteo", worker: "agy",
            requestedAt: now.addingTimeInterval(-400), buildingSince: now.addingTimeInterval(-395),
            builtAt: moment == "building" ? nil : now.addingTimeInterval(-250),
            revises: "essai_meteo", approvedAt: moment == "done" ? now.addingTimeInterval(-60) : nil)]
    }

    /// A made-up moment of the bench, on the made-up board's weather tool.
    private static func sampleBench(_ moment: String) -> ToolBench? {
        let spec = ToolSpec(slug: "essai_meteo", about: "Météo d'un lieu.", params: [
            ToolParam(name: "lieu", about: "Ville ou lieu, comme on le dit.", required: true),
            ToolParam(name: "date", about: "Jour voulu : aujourd'hui, demain, ou une date. Vide : aujourd'hui."),
        ])
        let values = ["lieu": "Bordeaux", "date": "demain"]
        func trial(_ json: [String: Any]) -> ToolTrial {
            ToolTrial(json: json, arguments: values, summary: spec.summary(of: values))
        }
        let good = trial(["ok": true, "ran": true, "said": ["Je regarde la météo."], "elapsed": 0.84,
                          "result": ["lieu": "Bordeaux", "date": "2026-12-29", "matin": "9 °C, couvert",
                                     "apres_midi": "13 °C, éclaircies", "pluie": "20 %"]])
        var bench = ToolBench(slug: "essai_meteo", candidate: false, title: "voir la météo d'un lieu (essai)",
                              step: .form, spec: spec, values: values)
        switch moment {
        case "form": break
        case "empty":
            bench.values = ["date": "demain"]
            bench.problem = "lieu : obligatoire"
        case "confirm": bench.step = .confirm
        case "running": bench.step = .running
        case "result":
            bench.step = .result
            bench.trial = good
        case "failed":
            bench.step = .result
            bench.trial = trial(["ok": false, "ran": true, "elapsed": 10.2, "said": ["Je regarde la météo."],
                                 "error": "TimeoutError : le service météo n'a pas répondu"])
        case "prompt":
            bench.step = .prompt
            bench.trial = good
            bench.attached = true
            bench.instruction = "Annonce aussi le vent, et dis s'il faut un parapluie."
        case "revision":
            bench.candidate = true
            bench.step = .result
            bench.trial = trial(["ok": true, "ran": true, "said": ["Je regarde la météo."], "elapsed": 1.1,
                                 "result": ["lieu": "Bordeaux", "date": "2026-12-29", "matin": "9 °C, couvert",
                                            "apres_midi": "13 °C, éclaircies", "pluie": "20 %",
                                            "vent": "15 km/h, ouest", "parapluie": "non"]])
        default: return nil
        }
        return bench
    }

    /// Back to the real state, the real sound and the real workshop.
    func clearPreview() {
        orbOverride = nil
        SoundLevel.shared.simulate(nil)
        workshop.unfreeze()
    }

    /// Looks at any state in the simulator without a server, or drives a
    /// real session without touching the screen. Debug builds only.
    ///
    ///     OLYMPIA_TEST_STATE=speaking        orb state to show
    ///     OLYMPIA_TEST_ORB=fluid             orb animation (ribbons, fluid, dots, mesh, bubble, atlas); it stays chosen
    ///     OLYMPIA_TEST_PALETTE=olympia       colours of the ribbons and the bubble (sphere, olympia); it stays chosen
    ///     OLYMPIA_TEST_SHEET=settings        opens a sheet: settings or workshop
    ///     OLYMPIA_TEST_AMPLITUDE=0.6         simulated speech level, 0…1
    ///     OLYMPIA_TEST_THREAD=1              sample conversation
    ///     OLYMPIA_TEST_TYPED="un|deux"       with _THREAD and no server: typed turns, each answered (_TYPED_AFTER=2 s)
    ///     OLYMPIA_TEST_SERVER / _TOKEN       connect on launch with these
    ///     OLYMPIA_TEST_TRUST=1               approve the server certificate
    ///     OLYMPIA_TEST_TEXT="…"              typed (silent) once connected
    ///     OLYMPIA_TEST_CUT_AFTER=1.5         with _TEXT: answer out loud, touch the orb after 1.5 s of speech
    ///     OLYMPIA_TEST_NO_AUDIO=1            session without microphone or voice
    ///     OLYMPIA_TEST_CONNECT=0             store server and token, do not connect
    ///     OLYMPIA_TEST_LEVELS=1              log the audio levels every second
    ///     OLYMPIA_TEST_RAWMIC=1              measure the raw microphone before connecting
    ///     OLYMPIA_TEST_WORKSHOP=building     a made-up workshop: building, ready, failed or queued; board: one request in every state
    ///     OLYMPIA_TEST_TAB=tools             Mac: the window's side panel opens on its "Outils" tab
    ///     OLYMPIA_TEST_TOOL=essai-train      Mac: the line open in that tab (a request's id, tool-<file> for an original tool; none: all closed)
    ///     OLYMPIA_TEST_REVISION=ready        with _WORKSHOP=board: a revision of the weather tool (building, ready, done)
    ///     OLYMPIA_TEST_BENCH=result          with _WORKSHOP=board: a moment of the bench on the weather tool (form, empty,
    ///                                        confirm, running, result, failed, prompt; revision: the candidate's try)
    ///     OLYMPIA_TEST_WIDGET=0              Mac: floating ball on (1) or off (0), for this launch only
    ///     OLYMPIA_TEST_FRAME=glass           Mac: the ball's frame (metal, glass, state, bare), for this launch only
    ///     OLYMPIA_TEST_BALL_SCALE=1.5        Mac: the ball's size, 0.5…3, for this launch only
    ///     OLYMPIA_TEST_MENUBAR=dot           Mac: the menu bar's picture (orb, dot), for this launch only
    ///     OLYMPIA_TEST_DOTS=/tmp/dots.png    Mac: write every menu-bar picture to that file and quit, showing nothing
    ///     OLYMPIA_TEST_BALL_AT=150,1040      Mac: where the ball's bottom-right corner is, for this launch only
    ///     OLYMPIA_TEST_HOTKEY=none           Mac: the global key (controlOptionSpace, optionSpace, controlOptionA, f5, none), for this launch only
    ///     OLYMPIA_TEST_PANEL=both            Mac: floating panels open at launch (conversation, workshop, both)
    ///     OLYMPIA_TEST_TEXT_ONLY=1           Mac: text only on (1) or off (0), for this launch only
    ///     OLYMPIA_TEST_PILL=open             Mac: the field beside the ball, shown (open) or with the keyboard (key)
    ///     OLYMPIA_TEST_PILL_SCENE=answer     Mac: a moment of the pill without a server (open, typing, long, thinking,
    ///                                        tool, answering, answer, next, more, closed, rest, error, down)
    ///     OLYMPIA_TEST_PILL_KEYS="Salut↩"    Mac: typed in the field once connected (↩ Return, ⇧↩ Shift-Return, ⎋ Escape)
    ///     OLYMPIA_TEST_PILL_KEYS_AFTER=2     Mac: seconds before those keys (default 2)
    ///     OLYMPIA_TEST_PILL_STOP_AFTER=1     Mac: press the pill's Stop that long after she starts on the answer
    ///     OLYMPIA_TEST_PILL_CLOSE_AFTER=5    Mac: close the field that long after launch
    ///     OLYMPIA_TEST_PILL_CLICK_AFTER=5    Mac: click the bubble that long after launch
    ///     OLYMPIA_TEST_PILL_PRESS_AFTER=5    Mac: a mouse press sent to the ball's panel that long after launch, on the answer's cross
    ///     OLYMPIA_TEST_PILL_PRESS=bubble     Mac: … or on the middle of the bubble, or slide (down on the cross, up on the bubble)
    ///     OLYMPIA_TEST_BALL_CLICK_AFTER=1,3  Mac: click the ball at those times after launch
    ///     OLYMPIA_TEST_PILL_HOVER=ball       Mac: the pointer is on the ball, near the bubble (near), on it (bubble) or on its cross (close), until it really moves there
    ///     OLYMPIA_TEST_EVENTS=1              every event of the server on the error output
    ///     OLYMPIA_TEST_REMOTE=1              pilot the app over the network for this launch (port 7861, or the port given):
    ///                                        state, picture, levels, actions, with no screen mirror (`DebugRemote.swift`)
    func applyTestHooks(_ environment: [String: String] = ProcessInfo.processInfo.environment) {
        applyPreviewHooks(environment)
        DebugRemote.shared.start(model: self, environment: environment)
        Self.logsEvents = environment["OLYMPIA_TEST_EVENTS"] == "1"
        _ = Self.launched
        if environment["OLYMPIA_TEST_THREAD"] == "1" {
            var sample = Dialogue()
            let start = Date().addingTimeInterval(-240)
            sample.linkOpening()
            sample.linkUp()
            let script: [(TimeInterval, RTVIEvent)] = [
                (0, .gateDecision(GateDecision(accepted: true, reason: "éveil", speaker: "fred", text: "Olympia, quel temps fait-il demain ?"))),
                (0.2, .botLLMStarted),
                (0.4, .toolStarted(id: "t1", name: "meteo")),
                (1.6, .toolStopped(id: "t1", cancelled: false)),
                (1.7, .botLLMStarted),
                (2.0, .botLLMText("Demain à Bordeaux : 9 degrés le matin, 14 l'après-midi, avec des éclaircies. Pas de pluie prévue.")),
                (2.1, .botLLMStopped),
                (60, .gateDecision(GateDecision(accepted: false, reason: "pas d'éveil", speaker: nil, text: "et tu as pensé au pain"))),
                (120, .gateDecision(GateDecision(accepted: true, reason: "éveil", speaker: "camille", text: "Olympia, ajoute du beurre à la liste de courses"))),
                (120.3, .botLLMStarted),
                (120.6, .botLLMText("C'est noté, le beurre est sur la liste.")),
                (120.7, .botLLMStopped),
            ]
            for (offset, event) in script { sample.apply(event, now: start.addingTimeInterval(offset)) }
            sample.typed("Et la liste complète ?", now: start.addingTimeInterval(200))
            sample.apply(.botLLMStarted, now: start.addingTimeInterval(200.2))
            sample.apply(.botLLMText("Beurre, œufs, farine, sucre vergeoise."), now: start.addingTimeInterval(200.6))
            sample.apply(.latency(Latency(total: 1.4, stt: 0.04, llm: 0.62, tts: 0.31)), now: start.addingTimeInterval(201))
            dialogue = sample
        }
        // OLYMPIA_TEST_TYPED="un|deux": with the sample conversation and no
        // server, each text is typed in turn and answered a moment later.
        if let typed = environment["OLYMPIA_TEST_TYPED"] {
            let after = environment["OLYMPIA_TEST_TYPED_AFTER"].flatMap(Double.init) ?? 2
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(after))
                for text in typed.split(separator: "|").map(String.init) {
                    guard let self else { return }
                    self.send(text)
                    try? await Task.sleep(for: .milliseconds(350))
                    self.dialogue.apply(.botLLMStarted, now: Date())
                    self.dialogue.apply(.botLLMText("Réponse d'essai à « \(text) » : assez longue pour tenir sur deux lignes dans le panneau flottant."), now: Date())
                    self.dialogue.apply(.botLLMStopped, now: Date())
                    self.refresh()
                    try? await Task.sleep(for: .milliseconds(350))
                }
            }
        }
        if let server = environment["OLYMPIA_TEST_SERVER"], let token = environment["OLYMPIA_TEST_TOKEN"] {
            settings.server = server
            settings.token = token
            let text = environment["OLYMPIA_TEST_TEXT"]
            let trust = environment["OLYMPIA_TEST_TRUST"] == "1"
            WebRTCLink.audioDisabled = environment["OLYMPIA_TEST_NO_AUDIO"] == "1"
            WebRTCLink.logsLevels = environment["OLYMPIA_TEST_LEVELS"] == "1"
            guard environment["OLYMPIA_TEST_CONNECT"] != "0" else { return }
            let probesMic = environment["OLYMPIA_TEST_RAWMIC"] == "1"
            Task { [weak self] in
                if probesMic {
                    for _ in 0..<3 { await MicProbe.run() }
                }
                self?.connect()
                for _ in 0..<60 {
                    try? await Task.sleep(for: .milliseconds(250))
                    guard let self else { return }
                    if trust, self.certificateToApprove != nil { self.approveCertificate() }
                    if self.dialogue.isConnected { break }
                }
                if let text, let self, self.dialogue.isConnected {
                    let cutAfter = environment["OLYMPIA_TEST_CUT_AFTER"].flatMap(Double.init)
                    self.settings.speakReplies = cutAfter != nil
                    self.send(text)
                    guard let cutAfter else { return }
                    for _ in 0..<80 where self.dialogue.orb != .speaking {
                        try? await Task.sleep(for: .milliseconds(250))
                    }
                    try? await Task.sleep(for: .seconds(cutAfter))
                    if self.dialogue.orb == .speaking { self.orbTapped() }
                }
            }
        }
    }
    #endif
}
