import XCTest
@testable import OlympiaCore

final class RTVITests: XCTestCase {
    func testDecodesSpeakingEvents() {
        XCTAssertEqual(RTVI.decode(#"{"label":"rtvi-ai","type":"bot-started-speaking"}"#), .botStartedSpeaking)
        XCTAssertEqual(RTVI.decode(#"{"label":"rtvi-ai","type":"user-stopped-speaking","data":{}}"#), .userStoppedSpeaking)
    }

    func testIgnoresForeignLabelsAndGarbage() {
        XCTAssertNil(RTVI.decode(#"{"label":"signalling","type":"bot-ready"}"#))
        XCTAssertNil(RTVI.decode("ping"))
        XCTAssertNil(RTVI.decode(#"{"label":"rtvi-ai","type":"metrics"}"#))
    }

    func testDecodesGateDecision() {
        let text = #"{"label":"rtvi-ai","type":"server-message","data":{"event":"gate-decision","accepted":true,"reason":"éveil","speaker":"fred","text":"Olympia, quelle heure est-il ?","ts":"x"}}"#
        XCTAssertEqual(RTVI.decode(text), .gateDecision(GateDecision(
            accepted: true, reason: "éveil", speaker: "fred", text: "Olympia, quelle heure est-il ?")))
    }

    func testDecodesRejectedGateDecisionWithNullSpeaker() {
        let text = #"{"label":"rtvi-ai","type":"server-message","data":{"event":"gate-decision","accepted":false,"reason":"pas d'éveil","speaker":null,"text":"bla"}}"#
        XCTAssertEqual(RTVI.decode(text), .gateDecision(GateDecision(
            accepted: false, reason: "pas d'éveil", speaker: nil, text: "bla")))
    }

    func testDecodesLatency() {
        let text = #"{"label":"rtvi-ai","type":"server-message","data":{"event":"latency","total":1.4,"stt":0.04,"llm":0.6,"tts":null,"llm_runs":2,"tools":["meteo"],"tools_secs":0.3,"first_turn":false}}"#
        XCTAssertEqual(RTVI.decode(text), .latency(Latency(
            total: 1.4, stt: 0.04, llm: 0.6, tts: nil, llmRuns: 2, tools: ["meteo"], toolsSecs: 0.3, firstTurn: false)))
    }

    func testDecodesToolCalls() {
        XCTAssertEqual(
            RTVI.decode(#"{"label":"rtvi-ai","type":"llm-function-call-in-progress","data":{"tool_call_id":"c1","function_name":"meteo","arguments":{"ville":"Paris"}}}"#),
            .toolStarted(id: "c1", name: "meteo"))
        XCTAssertEqual(
            RTVI.decode(#"{"label":"rtvi-ai","type":"llm-function-call-stopped","data":{"tool_call_id":"c1","cancelled":true}}"#),
            .toolStopped(id: "c1", cancelled: true))
    }

    func testChatMessageMatchesTheDashboardShape() throws {
        let text = RTVI.chat(text: "Bonjour", speak: false, speaker: "fred", id: "chat-1")
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        XCTAssertEqual(object["label"] as? String, "rtvi-ai")
        XCTAssertEqual(object["type"] as? String, "client-message")
        let data = try XCTUnwrap(object["data"] as? [String: Any])
        XCTAssertEqual(data["t"] as? String, "chat")
        let d = try XCTUnwrap(data["d"] as? [String: Any])
        XCTAssertEqual(d["text"] as? String, "Bonjour")
        XCTAssertEqual(d["speak"] as? Bool, false)
        XCTAssertEqual(d["speaker"] as? String, "fred")
    }

    func testInterruptIsAClientMessage() throws {
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(RTVI.interrupt(id: "cut-1").utf8)) as? [String: Any])
        XCTAssertEqual(object["label"] as? String, "rtvi-ai")
        XCTAssertEqual(object["type"] as? String, "client-message")
        XCTAssertEqual((object["data"] as? [String: Any])?["t"] as? String, "interrupt")
    }

    func testClientReadyCarriesTheProtocolVersion() throws {
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(RTVI.clientReady(id: "cr-1").utf8)) as? [String: Any])
        XCTAssertEqual(object["type"] as? String, "client-ready")
        XCTAssertEqual((object["data"] as? [String: Any])?["version"] as? String, "1.4.0")
    }
}

final class DialogueTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private func at(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }

    private func connected() -> Dialogue {
        var dialogue = Dialogue()
        dialogue.linkOpening()
        dialogue.linkUp()
        return dialogue
    }

    private func accepted(_ text: String = "Olympia, la météo ?", speaker: String? = "fred") -> RTVIEvent {
        .gateDecision(GateDecision(accepted: true, reason: "éveil", speaker: speaker, text: text))
    }

    private func rejected(_ text: String = "bruit", reason: String = "pas d'éveil") -> RTVIEvent {
        .gateDecision(GateDecision(accepted: false, reason: reason, speaker: nil, text: text))
    }

    func testLinkLifecycle() {
        var dialogue = Dialogue()
        XCTAssertEqual(dialogue.orb, .offline)
        dialogue.linkOpening()
        XCTAssertEqual(dialogue.orb, .opening)
        dialogue.linkUp()
        XCTAssertEqual(dialogue.orb, .idle)
        dialogue.linkDown()
        XCTAssertEqual(dialogue.orb, .offline)
        dialogue.linkFailed("Token refusé")
        XCTAssertEqual(dialogue.orb, .error)
        XCTAssertEqual(dialogue.errorMessage, "Token refusé")
    }

    func testEventsAreIgnoredWhileOffline() {
        var dialogue = Dialogue()
        dialogue.apply(.botStartedSpeaking, now: t0)
        XCTAssertEqual(dialogue.orb, .offline)
    }

    func testAFullSpokenTurn() {
        var dialogue = connected()
        dialogue.apply(.userStartedSpeaking, now: at(0))
        XCTAssertEqual(dialogue.orb, .listening)
        dialogue.apply(.userStoppedSpeaking, now: at(2))
        XCTAssertEqual(dialogue.orb, .listening)
        dialogue.apply(accepted(), now: at(2.3))
        XCTAssertEqual(dialogue.orb, .thinking)
        XCTAssertEqual(dialogue.lastSpeaker, "fred")
        dialogue.apply(.botLLMStarted, now: at(2.4))
        dialogue.apply(.botLLMText(" Il fait"), now: at(2.8))
        dialogue.apply(.botLLMText(" beau."), now: at(2.9))
        dialogue.apply(.botLLMStopped, now: at(3.0))
        dialogue.apply(.botStartedSpeaking, now: at(3.1))
        XCTAssertEqual(dialogue.orb, .speaking)
        XCTAssertNil(dialogue.deadline)
        dialogue.apply(.botStoppedSpeaking, now: at(5))
        XCTAssertEqual(dialogue.orb, .listening, "follow-up window: no wake word needed")
        dialogue.tick(now: at(16.9))
        XCTAssertEqual(dialogue.orb, .listening)
        dialogue.tick(now: at(17.1))
        XCTAssertEqual(dialogue.orb, .idle)

        XCTAssertEqual(dialogue.entries.map(\.text), ["Olympia, la météo ?", "Il fait beau."])
        XCTAssertEqual(dialogue.entries.map(\.kind), [.voice(speaker: "fred"), .assistant])
    }

    func testARejectedTurnFallsBackToIdle() {
        var dialogue = connected()
        dialogue.apply(.userStartedSpeaking, now: at(0))
        dialogue.apply(.userStoppedSpeaking, now: at(1))
        dialogue.apply(rejected(), now: at(1.2))
        XCTAssertEqual(dialogue.orb, .idle)
        XCTAssertEqual(dialogue.entries.last?.kind, .filtered(reason: "pas d'éveil"))
    }

    func testARejectedTurnInsideTheFollowUpWindowKeepsListening() {
        var dialogue = connected()
        dialogue.apply(accepted(), now: at(0))
        dialogue.apply(.botStartedSpeaking, now: at(1))
        dialogue.apply(.botStoppedSpeaking, now: at(2))
        dialogue.apply(.userStartedSpeaking, now: at(4))
        dialogue.apply(.userStoppedSpeaking, now: at(5))
        dialogue.apply(rejected(), now: at(5.2))
        XCTAssertEqual(dialogue.orb, .listening)
        dialogue.tick(now: at(14.1))
        XCTAssertEqual(dialogue.orb, .idle)
    }

    func testSilenceWithoutAVerdictLapses() {
        var dialogue = connected()
        dialogue.apply(.userStartedSpeaking, now: at(0))
        dialogue.apply(.userStoppedSpeaking, now: at(1))
        dialogue.tick(now: at(4.9))
        XCTAssertEqual(dialogue.orb, .listening)
        dialogue.tick(now: at(5.1))
        XCTAssertEqual(dialogue.orb, .idle)
    }

    func testAToolCallKeepsThinkingThroughTheSpokenFiller() {
        var dialogue = connected()
        dialogue.apply(accepted(), now: at(0))
        dialogue.apply(.botLLMStarted, now: at(0.1))
        dialogue.apply(.toolStarted(id: "c1", name: "sonos_musique"), now: at(0.5))
        dialogue.apply(.botLLMStopped, now: at(0.6))
        dialogue.apply(.botStartedSpeaking, now: at(0.7))
        XCTAssertEqual(dialogue.orb, .speaking)
        dialogue.apply(.botStoppedSpeaking, now: at(1.5))
        XCTAssertEqual(dialogue.orb, .thinking, "the filler ended, the tool has not")
        dialogue.apply(.toolStopped(id: "c1", cancelled: false), now: at(3))
        dialogue.apply(.botLLMStarted, now: at(3.1))
        dialogue.apply(.botStartedSpeaking, now: at(3.6))
        dialogue.apply(.botLLMStopped, now: at(3.8))
        dialogue.apply(.botStoppedSpeaking, now: at(6))
        XCTAssertEqual(dialogue.orb, .listening)

        let tool = dialogue.entries.first { $0.text == "sonos_musique" }
        XCTAssertEqual(tool?.kind, .tool(running: false, cancelled: false))
    }

    func testASilentTypedAnswerEndsThinking() {
        var dialogue = connected()
        dialogue.typed("Combien font 2 + 2 ?", now: at(0))
        dialogue.apply(.botLLMStarted, now: at(0.1))
        XCTAssertEqual(dialogue.orb, .thinking)
        dialogue.apply(.botLLMText("Quatre."), now: at(0.5))
        dialogue.apply(.botLLMStopped, now: at(0.6))
        dialogue.tick(now: at(1.0))
        XCTAssertEqual(dialogue.orb, .thinking)
        dialogue.tick(now: at(2.2))
        XCTAssertEqual(dialogue.orb, .idle)
        XCTAssertEqual(dialogue.entries.map(\.kind), [.keyboard, .assistant])
    }

    func testEachLLMRunOpensItsOwnEntry() {
        var dialogue = connected()
        dialogue.apply(.botLLMStarted, now: at(0))
        dialogue.apply(.botLLMText("Un."), now: at(0.1))
        dialogue.apply(.botLLMStarted, now: at(1))
        dialogue.apply(.botLLMText("   "), now: at(1.1))
        dialogue.apply(.botLLMText(" Deux."), now: at(1.2))
        XCTAssertEqual(dialogue.entries.map(\.text), ["Un.", "Deux."])
    }

    func testPrivacyHoldAndBothWaysOut() {
        var dialogue = connected()
        dialogue.apply(accepted(), now: at(0))
        dialogue.apply(.botStartedSpeaking, now: at(1))
        dialogue.apply(rejected("(stop manuel — fred)", reason: "stop → mode privé (requête HTTP)"), now: at(2))
        XCTAssertEqual(dialogue.orb, .privacy)
        XCTAssertTrue(dialogue.onHold)
        dialogue.apply(.botStoppedSpeaking, now: at(2.1))
        XCTAssertEqual(dialogue.orb, .privacy)

        // Speech under the hold: no content, no state change.
        dialogue.apply(.userStartedSpeaking, now: at(3))
        dialogue.apply(rejected("(privé)", reason: "privé"), now: at(4))
        XCTAssertEqual(dialogue.orb, .privacy)
        XCTAssertFalse(dialogue.entries.contains { $0.text == "(privé)" })

        // Way out 1: the button.
        dialogue.apply(rejected("(reprise manuelle)", reason: "fin du mode privé (requête HTTP)"), now: at(5))
        XCTAssertEqual(dialogue.orb, .idle)
        XCTAssertFalse(dialogue.onHold)

        // Way out 2: the voice wake, which is also an accepted turn.
        dialogue.apply(rejected("Olympia chut", reason: "stop → mode privé"), now: at(6))
        XCTAssertEqual(dialogue.orb, .privacy)
        dialogue.apply(.gateDecision(GateDecision(
            accepted: true, reason: "éveil par fred, fin du mode privé (sim=0.71)",
            speaker: "fred", text: "Olympia, tu es là ?")), now: at(8))
        XCTAssertEqual(dialogue.orb, .thinking)
        XCTAssertFalse(dialogue.onHold)

        XCTAssertEqual(dialogue.entries.filter { $0.kind == .notice }.map(\.text),
                       ["Mode privé", "Fin du mode privé", "Mode privé", "Fin du mode privé"])
    }

    func testALinkDropCancelsRunningTools() {
        var dialogue = connected()
        dialogue.apply(.toolStarted(id: "c1", name: "meteo"), now: at(0))
        dialogue.linkDown()
        XCTAssertEqual(dialogue.entries.last?.kind, .tool(running: false, cancelled: true))
        XCTAssertEqual(dialogue.orb, .offline)
    }

    func testTheThreadIsCapped() {
        var dialogue = connected()
        for index in 0..<(Dialogue.maxEntries + 25) {
            dialogue.typed("message \(index)", now: at(Double(index)))
        }
        XCTAssertEqual(dialogue.entries.count, Dialogue.maxEntries)
        XCTAssertEqual(dialogue.entries.first?.text, "message 25")
    }
}

final class GeometryTests: XCTestCase {
    func testTheShapeIsTheSameOnEveryLaunch() {
        let a = OrbGeometry(seed: 42, pointCount: 80, signalCount: 6)
        let b = OrbGeometry(seed: 42, pointCount: 80, signalCount: 6)
        XCTAssertEqual(a.points.map(\.x), b.points.map(\.x))
        XCTAssertEqual(a.links, b.links)
        XCTAssertNotEqual(a.points.map(\.x), OrbGeometry(seed: 43, pointCount: 80, signalCount: 6).points.map(\.x))
    }

    func testPointsStayInTheUnitSphereAndLinksAreValid() {
        let geometry = OrbGeometry.standard
        XCTAssertEqual(geometry.points.count, 150)
        for point in geometry.points {
            XCTAssertLessThanOrEqual((point.x * point.x + point.y * point.y + point.z * point.z).squareRoot(), 1.0001)
        }
        XCTAssertGreaterThan(geometry.links.count, geometry.points.count)
        XCTAssertEqual(Set(geometry.links).count, geometry.links.count, "no duplicate link")
        for link in geometry.links {
            XCTAssertLessThan(link.a, link.b)
            XCTAssertTrue(geometry.points.indices.contains(link.b))
        }
        for signal in geometry.signals {
            XCTAssertTrue(geometry.links.indices.contains(signal.link))
        }
    }
}

final class ServerAddressTests: XCTestCase {
    func testBareHostGetsHTTPSAndTheBotPort() {
        XCTAssertEqual(ServerAddress.normalize("192.168.1.20")?.absoluteString, "https://192.168.1.20:7860")
        XCTAssertEqual(ServerAddress.normalize("  thor.local ")?.absoluteString, "https://thor.local:7860")
    }

    func testExplicitPortSchemeAndPathAreRespectedOrDropped() {
        XCTAssertEqual(ServerAddress.normalize("thor.local:8443")?.absoluteString, "https://thor.local:8443")
        XCTAssertEqual(ServerAddress.normalize("http://localhost:7860/")?.absoluteString, "http://localhost:7860")
        XCTAssertEqual(ServerAddress.normalize("https://thor.local:7860/#token=abc")?.absoluteString, "https://thor.local:7860")
    }

    func testRejectsNonsense() {
        XCTAssertNil(ServerAddress.normalize(""))
        XCTAssertNil(ServerAddress.normalize("ftp://thor.local"))
    }
}

final class WorkshopTests: XCTestCase {
    private let paris = TimeZone(identifier: "Europe/Paris")!

    /// What `GET /api/workshop` returns: oldest request first.
    private func sample(lastStatus: String = "pending") -> [String: Any] {
        [
            "requests": [
                ["ts": "2026-08-13T16:05:00", "capability": "mettre un minuteur", "status": "built",
                 "slug": "mettre_un_minuteur", "worker": "agy"],
                ["ts": "2026-09-01T10:00:00", "capability": "horaires de marée", "status": "dismissed",
                 "dismissed_ts": "2026-09-01T10:30:00"],
                ["ts": "2026-12-23T23:12:39", "capability": "voir les listes de lecture Sonos disponibles",
                 "user_request": "Quelles playlists j'ai sur Sonos ?", "status": "built",
                 "slug": "voir_listes_lecture_sonos", "worker": "agy",
                 "building_ts": "2026-12-23T23:13:30", "built_ts": "2026-12-23T23:14:21"],
                ["ts": "2026-12-23T23:13:20", "capability": "Donner l'heure", "user_request": "Donner l'heure",
                 "status": lastStatus, "building_ts": "2026-12-23T23:20:00"],
            ],
            "active": ["mettre_un_minuteur", "web_search"],
            "log": [
                "2026-12-23T23:13:30 processing request: [voir les listes de lecture Sonos disponibles] -> voir_listes_lecture_sonos",
                "2026-12-23T23:13:30 notify: sent",
                "2026-12-23T23:13:30 worker agy (claude-sonnet-5-5-high) starting",
                "2026-12-23T23:14:20 worker agy (claude-sonnet-5-5-high) exited rc=0; tail:  injoignable.",
                "  - **Limite :** Home Assistant est simulé.",
                "",
                "Pour les favoris, c'est une heuristique.",
                "2026-12-23T23:14:21 candidate 'voir_listes_lecture_sonos' built by agy (committed=True); approve with: venv/bin/python tools/approve_skill.py voir_listes_lecture_sonos",
                "2026-12-23T23:14:21 notify: sent",
            ],
        ]
    }

    func testDecodesNewestFirstWithoutTheDismissed() {
        let state = WorkshopState(json: sample(), timeZone: paris)
        XCTAssertEqual(state.requests.map(\.id), ["2026-12-23T23:13:20", "2026-12-23T23:12:39", "2026-08-13T16:05:00"])
        let sonos = state.requests[1]
        XCTAssertEqual(sonos.slug, "voir_listes_lecture_sonos")
        XCTAssertEqual(sonos.userRequest, "Quelles playlists j'ai sur Sonos ?")
        XCTAssertEqual(sonos.buildDuration, 51)
        XCTAssertNil(state.requests[0].userRequest, "the same words twice are shown once")
    }

    func testTimesAreLocalToTheServer() throws {
        let state = WorkshopState(json: sample(), timeZone: paris)
        let requested = try XCTUnwrap(state.requests[0].requestedAt)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        XCTAssertEqual(calendar.component(.hour, from: requested), 22, "23:13 in Paris in winter is 22:13 UTC")
    }

    func testStagesFollowStatusAndTheActivePlugins() {
        let state = WorkshopState(json: sample(), timeZone: paris)
        XCTAssertEqual(state.requests.map(state.stage(of:)), [.queued, .ready, .active])
        XCTAssertEqual(state.open.count, 2)
        XCTAssertEqual(state.ready.map(\.slug), ["voir_listes_lecture_sonos"])
        XCTAssertNil(state.building)
    }

    func testTheCuePrefersABuildInProgress() {
        XCTAssertEqual(WorkshopState(json: sample(), timeZone: paris).cue, .ready)
        XCTAssertEqual(WorkshopState(json: sample(lastStatus: "building"), timeZone: paris).cue, .building)
        XCTAssertEqual(WorkshopState(json: ["requests": [], "active": [], "log": []]).cue, .none)
        var queuedOnly = sample()
        queuedOnly["requests"] = [["ts": "2026-12-23T23:13:20", "capability": "Donner l'heure", "status": "pending"]]
        XCTAssertEqual(WorkshopState(json: queuedOnly).cue, .none, "a request nobody launched is not progress")
    }

    func testAnUnknownStatusIsShownAsQueued() {
        let state = WorkshopState(json: sample(lastStatus: "nouveau-statut"), timeZone: paris)
        XCTAssertEqual(state.stage(of: state.requests[0]), .queued)
    }

    func testReadsTheWorkerAndItsNotesFromTheLog() {
        let state = WorkshopState(json: sample(), timeZone: paris)
        XCTAssertEqual(state.currentWorker, "agy (claude-sonnet-5-5-high)")
        XCTAssertEqual(state.notes(forSlug: "voir_listes_lecture_sonos"),
                       "injoignable.\n  - Limite : Home Assistant est simulé.\n\nPour les favoris, c'est une heuristique.")
        XCTAssertNil(state.notes(forSlug: "mettre_un_minuteur"), "the log has moved on")
    }

    func testReadsWhyABuildFailed() {
        var json = sample(lastStatus: "failed")
        json["log"] = [
            "2026-12-23T23:20:00 processing request: [Donner l'heure] -> donner_heure",
            "2026-12-23T23:20:00 worker agy (claude-sonnet-5-5-high) starting",
            "2026-12-23T23:21:00 worker agy candidate rejected: import interdit: subprocess",
            "2026-12-23T23:22:00 worker codex finished but candidate files are missing",
            "2026-12-23T23:22:00 all workers failed for 'donner_heure'",
        ]
        let state = WorkshopState(json: json, timeZone: paris)
        XCTAssertEqual(state.stage(of: state.requests[0]), .failed)
        XCTAssertEqual(state.failure(of: state.requests[0]), """
            worker agy candidate rejected: import interdit: subprocess
            worker codex finished but candidate files are missing
            all workers failed for 'donner_heure'
            """)
        XCTAssertNil(state.failure(of: state.requests[1]))
    }
}
