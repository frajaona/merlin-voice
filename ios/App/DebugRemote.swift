#if DEBUG
import AVFoundation
import Foundation
import Network
import OlympiaCore
import os
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// Pilots the app over the network, in debug builds, for one launch:
/// `OLYMPIA_TEST_REMOTE=1` (port 7861) or `OLYMPIA_TEST_REMOTE=<port>`.
///
/// Why it exists: Device MCP sees and touches the iPad through a screen
/// mirror, and while the screen is mirrored iOS hands the app digital
/// silence instead of the microphone. This listener lets an agent on the
/// house's network read the app's state, get a picture the app takes of
/// itself and act on it, with no mirror and so with the microphone alive.
///
/// Every request carries `Authorization: Bearer <token>`: the same token
/// the app uses for the server (`data/auth-token` on the Mac). Without a
/// token in the app, nothing is answered. Plain HTTP, one request per
/// connection. `GET /` lists what it answers; `tools/olympia_remote.py`
/// on the Mac wraps it.
///
/// What it is not: actions go to the model (`orbTapped()`, `send(_:)`…),
/// not through the screen. Where a finger lands, and what a real touch
/// hits, still needs a look with the mirror on.
@MainActor
final class DebugRemote {
    static let shared = DebugRemote()
    static let defaultPort: UInt16 = 7861

    nonisolated private static let log = Logger(subsystem: "com.merlin.olympia", category: "test")

    private weak var model: DialogueModel?
    private var listener: NWListener?
    private var port: UInt16 = 0
    private let started = Date()
    /// How the last picture was taken: `screen` or `layers` (see `screenshot`).
    private var lastPicture: String?

    func start(model: DialogueModel, environment: [String: String] = ProcessInfo.processInfo.environment) {
        guard listener == nil, let value = environment["OLYMPIA_TEST_REMOTE"], value != "0" else { return }
        let port = UInt16(value).flatMap { $0 >= 1024 ? $0 : nil } ?? Self.defaultPort
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        guard let endpoint = NWEndpoint.Port(rawValue: port),
              let listener = try? NWListener(using: parameters, on: endpoint)
        else { return Self.say("OLYMPIA remote could not listen on port \(port)") }
        self.model = model
        self.port = port
        listener.newConnectionHandler = { connection in
            MainActor.assumeIsolated { DebugRemote.shared.accept(connection) }
        }
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready:
                Self.say("OLYMPIA remote listening port=\(port) addresses=\(Self.addresses().joined(separator: ","))")
            case .failed(let error):
                Self.say("OLYMPIA remote failed: \(error.localizedDescription)")
            default:
                break
            }
        }
        listener.start(queue: .main)
        self.listener = listener
    }

    nonisolated private static func say(_ line: String) {
        log.notice("\(line, privacy: .public)")
        fputs(line + "\n", stderr)
    }

    // MARK: Connections

    private func accept(_ connection: NWConnection) {
        connection.start(queue: .main)
        // Nothing here takes long: the longest answer is /levels, 30 s.
        DispatchQueue.main.asyncAfter(deadline: .now() + 45) { connection.cancel() }
        receive(on: connection, buffer: Data())
    }

    private func receive(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, isComplete, error in
            MainActor.assumeIsolated {
                var buffer = buffer
                if let data { buffer.append(data) }
                switch RemoteRequest.parse(buffer) {
                case .request(let request):
                    Task { @MainActor in
                        let response = await self.respond(to: request)
                        Self.say("OLYMPIA remote \(request.method) \(request.path) -> \(response.status)")
                        self.send(response, on: connection)
                    }
                case .invalid:
                    self.send(.failure(400, "requête illisible"), on: connection)
                case .incomplete:
                    if isComplete || error != nil {
                        connection.cancel()
                    } else {
                        self.receive(on: connection, buffer: buffer)
                    }
                }
            }
        }
    }

    private func send(_ response: RemoteResponse, on connection: NWConnection) {
        connection.send(content: response.serialized(), completion: .contentProcessed { _ in connection.cancel() })
    }

    // MARK: Requests

    private static let routes: [String] = [
        "GET  /                     this list",
        "GET  /state                orb, session, microphone, levels, settings, workshop, app",
        "GET  /thread?last=20       the conversation's last entries",
        "GET  /screenshot?scale=1   PNG the app takes of itself (scale 1…3; iPad: &mode=screen|layers; Mac: &window=0…)",
        "GET  /levels?seconds=3     microphone and voice over that time (1…30 s); micSilent = digital silence",
        "POST /orb/tap              what a finger on the orb does",
        "POST /say                  body = text typed to Olympia (session must be up)",
        "POST /stop                 cut the answer in flight",
        "POST /hush   POST /wake    privacy hold on, off",
        "POST /connect   POST /disconnect",
        "POST /mic?on=1   POST /sound?on=1   on=0 or 1; without it, the other way round",
        "POST /sheet?name=settings  settings, workshop or none",
        "POST /settings             JSON body, any of: orbStyle orbPalette orbLarge lang speakReplies keepAwake autoConnect panelOpen speaker (they stay set)",
        "POST /preview              JSON body as the OLYMPIA_TEST_ switches without the prefix: {\"STATE\":\"speaking\",\"AMPLITUDE\":0.8,\"WORKSHOP\":\"ready\"}",
        "POST /preview/clear        back to the real state",
        "POST /certificate/approve  trust the certificate the server presented",
    ]

    private func respond(to request: RemoteRequest) async -> RemoteResponse {
        guard let model else { return .failure(503, "l'app n'est pas prête") }
        guard request.isAuthorized(token: model.settings.token) else {
            return .failure(401, "Authorization: Bearer <token de l'app> attendu")
        }
        switch (request.method, request.path) {
        case ("GET", "/"):
            return .json(["routes": Self.routes])
        case ("GET", "/state"):
            return .json(state(model))
        case ("GET", "/thread"):
            let last = min(Dialogue.maxEntries, max(1, request.query["last"].flatMap(Int.init) ?? 20))
            return .json(["entries": model.dialogue.entries.suffix(last).map(Self.json)])
        case ("GET", "/screenshot"):
            let scale = min(3, max(1, request.query["scale"].flatMap(Double.init) ?? 1))
            return screenshot(scale: scale, window: request.query["window"].flatMap(Int.init), mode: request.query["mode"])
        case ("GET", "/levels"):
            let seconds = min(30, max(1, request.query["seconds"].flatMap(Double.init) ?? 3))
            return .json(await levels(model, seconds: seconds))

        case ("POST", "/orb/tap"):
            model.orbTapped()
        case ("POST", "/say"):
            guard model.dialogue.isConnected else { return .failure(409, "pas de session : rien n'est envoyé") }
            guard !request.text.isEmpty else { return .failure(400, "texte vide") }
            model.send(request.text)
        case ("POST", "/stop"):
            model.stop()
        case ("POST", "/hush"):
            model.hush()
        case ("POST", "/wake"):
            model.wake()
        case ("POST", "/connect"):
            model.connect()
        case ("POST", "/disconnect"):
            model.disconnect()
        case ("POST", "/mic"):
            if request.flag("on") != model.micOn { model.toggleMic() }
        case ("POST", "/sound"):
            if request.flag("on") != model.soundOn { model.toggleSound() }
        case ("POST", "/sheet"):
            guard let name = request.query["name"], ["settings", "workshop", "none"].contains(name) else {
                return .failure(400, "name=settings, workshop ou none")
            }
            model.showSettings = name == "settings"
            model.workshop.showSheet = name == "workshop"
        case ("POST", "/settings"):
            guard let changes = request.object else { return .failure(400, "corps JSON attendu") }
            if let problem = apply(changes, to: model) { return .failure(400, problem) }
        case ("POST", "/preview"):
            guard let switches = request.object else { return .failure(400, "corps JSON attendu") }
            var environment: [String: String] = [:]
            for (name, value) in switches {
                let key = name.hasPrefix("OLYMPIA_TEST_") ? name : "OLYMPIA_TEST_" + name.uppercased()
                environment[key] = (value as? String) ?? "\(value)"
            }
            model.applyPreviewHooks(environment)
        case ("POST", "/preview/clear"):
            model.clearPreview()
        case ("POST", "/certificate/approve"):
            guard model.certificateToApprove != nil else { return .failure(409, "aucun certificat en attente") }
            model.approveCertificate()
        case ("GET", _), ("POST", _):
            return .failure(404, "inconnu : GET / donne la liste")
        default:
            return .failure(405, "GET ou POST")
        }
        // Every action answers with what the app looks like just after.
        try? await Task.sleep(for: .milliseconds(150))
        return .json(state(model))
    }

    /// The settings a request may change. Returns what is wrong, or nil.
    private func apply(_ changes: [String: Any], to model: DialogueModel) -> String? {
        let settings = model.settings
        for (name, value) in changes {
            switch (name, value) {
            case ("orbStyle", let raw as String):
                guard let style = OrbStyle(rawValue: raw) else {
                    return "orbStyle : \(OrbStyle.allCases.map(\.rawValue).joined(separator: ", "))"
                }
                settings.orbStyle = style
            case ("orbPalette", let raw as String):
                guard let palette = OrbPalette(rawValue: raw) else { return "orbPalette : sphere, olympia" }
                settings.orbPalette = palette
            case ("lang", let raw as String):
                guard raw == "fr" || raw == "en" else { return "lang : fr, en" }
                model.setLanguage(raw)
            case ("speaker", let raw as String):
                settings.speaker = raw
            case ("orbLarge", let on as Bool): settings.orbLarge = on
            case ("speakReplies", let on as Bool): settings.speakReplies = on
            case ("keepAwake", let on as Bool): settings.keepAwake = on
            case ("autoConnect", let on as Bool): settings.autoConnect = on
            case ("panelOpen", let on as Bool): settings.panelOpen = on
            default:
                return "réglage refusé : \(name) (GET / donne la liste)"
            }
        }
        return nil
    }

    // MARK: What the app says about itself

    private func state(_ model: DialogueModel) -> [String: Any] {
        let dialogue = model.dialogue
        let settings = model.settings
        let sound = SoundLevel.shared.current()
        var state: [String: Any] = [
            // What the orb shows, and what it would show without a preview.
            "orb": model.orb.rawValue,
            "orbReal": dialogue.orb.rawValue,
            "preview": model.orbOverride != nil,
            "connected": dialogue.isConnected,
            "retrying": model.isRetrying,
            "working": dialogue.isWorking,
            "privacyHold": dialogue.onHold,
            "micOn": model.micOn,
            "soundOn": model.soundOn,
            "levels": ["mic": Self.rounded(sound.mic), "voice": Self.rounded(sound.voice)],
            "entries": dialogue.entries.count,
            "sheet": model.showSettings ? "settings" : model.workshop.showSheet ? "workshop" : "none",
            "certificateToApprove": model.certificateToApprove != nil,
            "settings": [
                "server": settings.server, "configured": settings.isConfigured, "lang": settings.lang,
                "speaker": settings.speaker, "speakReplies": settings.speakReplies, "keepAwake": settings.keepAwake,
                "autoConnect": settings.autoConnect, "panelOpen": settings.panelOpen, "textOnly": settings.textOnly,
                "orbStyle": settings.orbStyle.rawValue, "orbPalette": settings.orbPalette.rawValue,
                "orbLarge": settings.orbLarge,
            ],
            "workshop": [
                "cue": "\(model.workshop.cue)",
                "building": model.workshop.state?.building.map { $0.capability as Any } ?? NSNull(),
                "ready": model.workshop.state?.ready.map(\.capability) ?? [],
                "problem": model.workshop.problem.map { $0 as Any } ?? NSNull(),
            ] as [String: Any],
            "app": appInfo(),
            "remote": ["port": Int(port), "uptime": Int(Date().timeIntervalSince(started)),
                       "lastPicture": lastPicture.map { $0 as Any } ?? NSNull()] as [String: Any],
        ]
        if let note = model.note { state["note"] = note }
        if let error = dialogue.errorMessage { state["error"] = error }
        if let speaker = dialogue.lastSpeaker { state["lastSpeaker"] = speaker }
        if let identity = DeviceIdentity.current { state["identity"] = identity }
        if let last = dialogue.entries.last { state["lastEntry"] = Self.json(last) }
        if let latency = dialogue.latency {
            var numbers: [String: Any] = ["llmRuns": latency.llmRuns, "tools": latency.tools, "firstTurn": latency.firstTurn]
            for (name, value) in [("total", latency.total), ("stt", latency.stt), ("llm", latency.llm), ("tts", latency.tts)] {
                if let value { numbers[name] = Self.rounded(value) }
            }
            state["latency"] = numbers
        }
        return state
    }

    private static func json(_ entry: ThreadEntry) -> [String: Any] {
        var object: [String: Any] = [
            "id": entry.id, "at": ISO8601DateFormatter().string(from: entry.date), "text": entry.text,
        ]
        switch entry.kind {
        case .voice(let speaker):
            object["kind"] = "voice"
            if let speaker { object["speaker"] = speaker }
        case .keyboard:
            object["kind"] = "keyboard"
        case .assistant:
            object["kind"] = "assistant"
        case .filtered(let reason):
            object["kind"] = "filtered"
            object["reason"] = reason
        case .tool(let running, let cancelled):
            object["kind"] = "tool"
            object["running"] = running
            object["cancelled"] = cancelled
        case .notice:
            object["kind"] = "notice"
        }
        return object
    }

    private static func rounded(_ value: Double) -> Double { (value * 1000).rounded() / 1000 }

    /// The microphone and the voice over a few seconds. The orb's levels
    /// (0…1, shaped) say how loud; the connection's own counters say whether
    /// anything came in at all: energy that stays exactly where it was while
    /// the duration advances is digital silence, which a room never gives.
    private func levels(_ model: DialogueModel, seconds: Double) async -> [String: Any] {
        let before = await model.rawAudio()
        var mic: [Double] = []
        var voice: [Double] = []
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            let now = SoundLevel.shared.current()
            mic.append(now.mic)
            voice.append(now.voice)
            try? await Task.sleep(for: .milliseconds(100))
        }
        let after = await model.rawAudio()

        func summary(_ samples: [Double]) -> [String: Any] {
            ["peak": Self.rounded(samples.max() ?? 0),
             "mean": Self.rounded(samples.isEmpty ? 0 : samples.reduce(0, +) / Double(samples.count))]
        }
        func delta(_ direction: String) -> [String: Any]? {
            guard let start = before[direction], let stop = after[direction],
                  let energy0 = start["energy"], let energy1 = stop["energy"],
                  let duration0 = start["duration"], let duration1 = stop["duration"]
            else { return nil }
            // Not rounded: the point is to tell 0 from almost 0.
            return ["energy": energy1 - energy0, "duration": Self.rounded(duration1 - duration0),
                    "level": stop["level"] ?? 0]
        }
        var result: [String: Any] = [
            "seconds": seconds, "samples": mic.count,
            "mic": summary(mic), "voice": summary(voice),
            "micOn": model.micOn, "connected": model.dialogue.isConnected,
            "app": appInfo(),
        ]
        var raw: [String: Any] = [:]
        if let numbers = delta("mic") {
            raw["mic"] = numbers
            // Only a microphone that is open and sent can be called silent.
            if model.micOn, let silent = MicSilence.isDigital(from: before["mic"], to: after["mic"]) {
                result["micSilent"] = silent
            }
        }
        if let numbers = delta("voice") { raw["voice"] = numbers }
        result["raw"] = raw
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        result["audioSession"] = [
            "category": session.category.rawValue, "mode": session.mode.rawValue,
            "inputs": session.currentRoute.inputs.map { "\($0.portType.rawValue)/\($0.portName)" },
            "outputs": session.currentRoute.outputs.map(\.portType.rawValue),
            "inputAvailable": session.isInputAvailable,
            "inputMuted": AVAudioApplication.shared.isInputMuted,
            "sampleRate": session.sampleRate,
        ]
        #endif
        return result
    }

    // MARK: The app as the system sees it

    private func appInfo() -> [String: Any] {
        let bundle = Bundle.main
        var info: [String: Any] = [
            "version": bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
            "bundle": bundle.bundleIdentifier ?? "",
        ]
        #if os(iOS)
        info["platform"] = UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
        info["system"] = UIDevice.current.systemVersion
        switch UIApplication.shared.applicationState {
        case .active: info["phase"] = "active"
        case .inactive: info["phase"] = "inactive"
        default: info["phase"] = "background"
        }
        if let scene = Self.scene {
            // True while the screen is mirrored or recorded: the microphone is then silent.
            info["screenCaptured"] = scene.traitCollection.sceneCaptureState == .active
            info["screen"] = [Int(scene.coordinateSpace.bounds.width), Int(scene.coordinateSpace.bounds.height)]
        }
        #else
        info["platform"] = "Mac"
        info["system"] = ProcessInfo.processInfo.operatingSystemVersionString
        info["phase"] = NSApp.isActive ? "active" : "inactive"
        info["windows"] = Self.windows.enumerated().map { index, window in
            ["index": index, "title": window.title, "size": [Int(window.frame.width), Int(window.frame.height)]]
        }
        #endif
        return info
    }

    // MARK: Picture

    #if os(iOS)
    private static var scene: UIWindowScene? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
    }

    /// The whole screen as the app draws it, sheets included.
    ///
    /// Two ways, and the first that gives something is kept (`mode=screen`
    /// or `mode=layers` forces one; `/state` says which the last picture used):
    /// - `screen`: what the system last put on the display, Metal included.
    ///   Measured on the iPad mini, 2026-12-26: all black, cause not found.
    /// - `layers`: every layer redrawn by the app. Everything SwiftUI draws
    ///   is there; what Metal draws (fluid glass, bubble) and blurred
    ///   materials are not.
    private func screenshot(scale: Double, window: Int?, mode: String?) -> RemoteResponse {
        guard UIApplication.shared.applicationState != .background, let scene = Self.scene else {
            return .failure(409, "l'app n'est pas à l'écran : pas d'image")
        }
        let windows = scene.windows.filter { !$0.isHidden }.sorted { $0.windowLevel < $1.windowLevel }
        guard !windows.isEmpty else { return .failure(409, "aucune fenêtre") }
        let bounds = scene.coordinateSpace.bounds
        let format = UIGraphicsImageRendererFormat.preferred()
        format.scale = scale
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(bounds: bounds, format: format)

        var image: UIImage?
        if mode != "layers" {
            var drawn = true
            let screen = renderer.image { context in
                UIColor.black.setFill()
                context.fill(bounds)
                for window in windows {
                    drawn = window.drawHierarchy(in: window.frame, afterScreenUpdates: false) && drawn
                }
            }
            if mode == "screen" || (drawn && !Self.isBlack(screen)) {
                image = screen
                lastPicture = "screen"
            }
        }
        if image == nil {
            image = renderer.image { context in
                UIColor.black.setFill()
                context.fill(bounds)
                for window in windows {
                    context.cgContext.saveGState()
                    context.cgContext.translateBy(x: window.frame.minX, y: window.frame.minY)
                    window.layer.render(in: context.cgContext)
                    context.cgContext.restoreGState()
                }
            }
            lastPicture = "layers"
        }
        guard let data = image?.pngData() else { return .failure(500, "image non produite") }
        return .png(data)
    }

    /// Nothing lit anywhere: the picture of a display the system did not hand over.
    private static func isBlack(_ image: UIImage) -> Bool {
        guard let source = image.cgImage else { return true }
        let side = 48
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        guard let context = CGContext(data: &pixels, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return false }
        context.interpolationQuality = .high
        context.draw(source, in: CGRect(x: 0, y: 0, width: side, height: side))
        for index in stride(from: 0, to: pixels.count, by: 4) where max(pixels[index], pixels[index + 1], pixels[index + 2]) > 6 {
            return false
        }
        return true
    }
    #else
    /// Visible windows, the largest first: the main window when it is open,
    /// else the ball's panel.
    private static var windows: [NSWindow] {
        NSApp.windows.filter { $0.isVisible && $0.contentView != nil }
            .sorted { $0.frame.width * $0.frame.height > $1.frame.width * $1.frame.height }
    }

    /// One window, as AppKit caches it: what Metal draws (fluid glass,
    /// bubble) is not in it, as with `OLYMPIA_TEST_SNAPSHOT`.
    private func screenshot(scale: Double, window: Int?, mode: String?) -> RemoteResponse {
        let windows = Self.windows
        guard let chosen = windows.indices.contains(window ?? 0) ? windows[window ?? 0] : nil,
              let view = chosen.contentView,
              let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)
        else { return .failure(409, "aucune fenêtre à cet index") }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        guard let data = bitmap.representation(using: .png, properties: [:]) else {
            return .failure(500, "image non produite")
        }
        lastPicture = "layers"
        return .png(data)
    }
    #endif

    // MARK: Where to reach it

    /// This device's IPv4 addresses on its networks, for the launch line.
    nonisolated private static func addresses() -> [String] {
        var found: [String] = []
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return [] }
        defer { freeifaddrs(list) }
        var cursor = list
        while let entry = cursor {
            defer { cursor = entry.pointee.ifa_next }
            let flags = Int32(entry.pointee.ifa_flags)
            guard let address = entry.pointee.ifa_addr, address.pointee.sa_family == UInt8(AF_INET),
                  flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0
            else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count),
                           nil, 0, NI_NUMERICHOST) == 0 {
                found.append(String(cString: host))
            }
        }
        return found
    }
}
#endif
