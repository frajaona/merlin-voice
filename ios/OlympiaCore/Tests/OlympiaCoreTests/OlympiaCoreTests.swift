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

    func testAudioInputIsTheTransportsTrackStatus() throws {
        let data = try XCTUnwrap(RTVI.audioInput(enabled: false).data(using: .utf8))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(json["type"] as? String, "signalling")
        let message = try XCTUnwrap(json["message"] as? [String: Any])
        XCTAssertEqual(message["type"] as? String, "trackStatus")
        XCTAssertEqual(message["receiver_index"] as? Int, 0)
        XCTAssertEqual(message["enabled"] as? Bool, false)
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

    func testATypedTurnThinksAtOnce() {
        var dialogue = connected()
        XCTAssertFalse(dialogue.isWorking)
        dialogue.typed("Combien font 2 + 2 ?", now: at(0))
        XCTAssertEqual(dialogue.orb, .thinking)
        XCTAssertTrue(dialogue.isWorking)
        dialogue.apply(.botLLMStarted, now: at(0.1))
        dialogue.apply(.botLLMText("Quatre."), now: at(0.5))
        XCTAssertTrue(dialogue.isWorking)
        dialogue.apply(.botLLMStopped, now: at(0.6))
        XCTAssertFalse(dialogue.isWorking)
    }

    func testStoppingKeepsWhatIsWrittenAndDropsTheRest() {
        var dialogue = connected()
        dialogue.typed("Raconte une histoire", now: at(0))
        dialogue.apply(.botLLMStarted, now: at(0.1))
        dialogue.apply(.botLLMText("Il était"), now: at(0.3))
        dialogue.apply(.toolStarted(id: "t1", name: "brain_search"), now: at(0.4))
        dialogue.stopped(now: at(0.5))
        XCTAssertEqual(dialogue.orb, .idle)
        XCTAssertFalse(dialogue.isWorking)
        XCTAssertNil(dialogue.deadline)
        // The tail of the stopped answer still on its way.
        dialogue.apply(.botLLMText(" une fois"), now: at(0.6))
        dialogue.apply(.toolStopped(id: "t1", cancelled: true), now: at(0.7))
        dialogue.apply(.botLLMStopped, now: at(0.8))
        XCTAssertEqual(dialogue.entries.map(\.text), ["Raconte une histoire", "Il était", "brain_search"])
        XCTAssertEqual(dialogue.entries.last?.kind, .tool(running: false, cancelled: true))
        XCTAssertEqual(dialogue.orb, .idle)
        // The next turn is heard again.
        dialogue.typed("Et 2 + 2 ?", now: at(5))
        dialogue.apply(.botLLMStarted, now: at(5.1))
        dialogue.apply(.botLLMText("Quatre."), now: at(5.2))
        XCTAssertEqual(dialogue.entries.last?.text, "Quatre.")
    }

    func testAReplyGathersEveryRunUpToTheNextTurn() throws {
        var dialogue = connected()
        dialogue.typed("Qu'est-ce qu'il reste à acheter ?", now: at(0))
        let question = try XCTUnwrap(dialogue.entries.last?.id)
        XCTAssertEqual(dialogue.reply(to: question), Reply(text: "", tool: nil))
        dialogue.apply(.botLLMStarted, now: at(0.1))
        dialogue.apply(.botLLMText("Je regarde. "), now: at(0.2))
        dialogue.apply(.toolStarted(id: "t1", name: "family_lists"), now: at(0.3))
        XCTAssertEqual(dialogue.reply(to: question), Reply(text: "Je regarde.", tool: "family_lists"))
        dialogue.apply(.toolStopped(id: "t1", cancelled: false), now: at(1))
        dialogue.apply(.botLLMStarted, now: at(1.1))
        dialogue.apply(.botLLMText("Il reste du beurre."), now: at(1.3))
        XCTAssertEqual(dialogue.reply(to: question), Reply(text: "Je regarde. Il reste du beurre.", tool: nil))
        // Someone else's turn and its answer are not part of it.
        dialogue.apply(accepted("Olympia, quelle heure est-il ?"), now: at(30))
        dialogue.apply(.botLLMStarted, now: at(30.1))
        dialogue.apply(.botLLMText("Midi."), now: at(30.2))
        XCTAssertEqual(dialogue.reply(to: question)?.text, "Je regarde. Il reste du beurre.")
        XCTAssertNil(dialogue.reply(to: 9999))
    }

    func testWithoutAMicrophoneNothingListensAfterSheSpeaks() {
        var dialogue = connected()
        dialogue.listens = false
        dialogue.typed("Bonjour", now: at(0))
        dialogue.apply(.botLLMStarted, now: at(0.1))
        dialogue.apply(.botLLMStopped, now: at(0.4))
        dialogue.apply(.botStartedSpeaking, now: at(0.5))
        XCTAssertEqual(dialogue.orb, .speaking)
        dialogue.apply(.botStoppedSpeaking, now: at(2))
        XCTAssertEqual(dialogue.orb, .idle)
        XCTAssertNil(dialogue.deadline)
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

final class OrbTests: XCTestCase {
    /// Runs the orb for a while at sixty frames a second.
    private func run(_ animator: OrbAnimator, from start: inout Double, seconds: Double,
                     state: OrbState, level: Double = 0, cue: WorkshopCue = .none) {
        let frames = Int((seconds * 60).rounded())
        for _ in 0..<frames {
            start += 1.0 / 60
            animator.advance(to: start, state: state, rawLevel: level, cue: cue)
        }
    }

    private func assertFinite(_ strip: OrbStrip, _ message: String, file: StaticString = #filePath, line: UInt = #line) {
        for values in [strip.x, strip.y, strip.z, strip.light, strip.width, strip.nx, strip.ny] {
            XCTAssertTrue(values.allSatisfy(\.isFinite), message, file: file, line: line)
        }
    }

    func testTheShapeIsTheOneOfTheDesignCanvas() {
        // Values printed by the canvas's own generator (seed 0x4F4C594D).
        let shape = OrbShape.standard
        XCTAssertEqual(shape.ribbons.count, 6)
        XCTAssertEqual(shape.ghosts.count, 3)
        XCTAssertEqual(shape.embers.count, 60)
        XCTAssertEqual(shape.ribbons[0].u, 0.1)
        XCTAssertEqual(shape.ribbons[0].beta0, 5.681403022886234, accuracy: 1e-12)
        XCTAssertEqual(shape.ribbons[0].v, -0.8975803090957926, accuracy: 1e-12)
        XCTAssertEqual(shape.ribbons[0].side, -1)
        XCTAssertEqual(shape.ribbons[5].u, 0.2965667605400086, accuracy: 1e-12)
        XCTAssertEqual(shape.ribbons[5].wide, 0.07839752440340816, accuracy: 1e-12)
        XCTAssertEqual(shape.ribbons[5].cph, 2.8906275254162828, accuracy: 1e-12)
        XCTAssertEqual(shape.ghosts[2].rad, 1.122332861525938, accuracy: 1e-12)
        XCTAssertEqual(shape.ghosts[2].p1, 6.274119147411927, accuracy: 1e-12)
        XCTAssertEqual(shape.embers[59].phi, 0.4949934045650142, accuracy: 1e-12)
        XCTAssertEqual(shape.embers[59].size, 1.0047606705736474, accuracy: 1e-12)
        XCTAssertEqual(shape.embers[59].warm, 0.5325156215112656, accuracy: 1e-12)
        XCTAssertNotEqual(OrbShape(seed: 43, ribbonCount: 6).ribbons[1].beta0, shape.ribbons[1].beta0)
    }

    func testTheLookGlidesToTheNewStateAndNeverJumps() {
        let animator = OrbAnimator()
        var now = 100.0
        animator.advance(to: now, state: .idle, rawLevel: 0, cue: .none)
        XCTAssertEqual(animator.look, OrbLook.of(.idle), "the first frame starts in the state")

        run(animator, from: &now, seconds: 1.0 / 60, state: .thinking)
        XCTAssertLessThan(animator.look.spread - OrbLook.of(.thinking).spread, 0.28)
        XCTAssertGreaterThan(animator.look.spread, 0.35, "one frame later the ribbons have barely moved")
        run(animator, from: &now, seconds: 3, state: .thinking)
        XCTAssertEqual(animator.look.spread, OrbLook.of(.thinking).spread, accuracy: 0.001)
        XCTAssertEqual(animator.look.embers, 1, accuracy: 0.001)
    }

    func testTheOrbFollowsTheVoiceOnlyWhenListeningOrSpeaking() {
        let animator = OrbAnimator()
        var now = 0.0
        run(animator, from: &now, seconds: 2, state: .listening, level: 0.8)
        XCTAssertEqual(animator.voiceLevel, 0.8, accuracy: 0.01)
        XCTAssertGreaterThan(animator.spread, OrbLook.of(.listening).spread + 0.25)
        XCTAssertGreaterThan(animator.swell, 1.02)

        run(animator, from: &now, seconds: 3, state: .thinking, level: 0.8)
        XCTAssertEqual(animator.voiceLevel, 0, accuracy: 0.001)
        XCTAssertEqual(animator.spread, OrbLook.of(.thinking).spread, accuracy: 0.001)
    }

    func testThePaletteChangesColoursNotMotion() {
        for state in OrbState.allCases {
            let sphere = OrbLook.of(state), olympia = OrbLook.of(state, palette: .olympia)
            XCTAssertEqual(sphere.speed, olympia.speed)
            XCTAssertEqual(sphere.spread, olympia.spread)
            XCTAssertEqual(sphere.glow, olympia.glow)
            XCTAssertNotEqual(sphere, olympia, "\(state)")
        }
        // Green listens, red speaks: the app's first colours.
        XCTAssertEqual(OrbLook.of(.listening, palette: .olympia).ribbonB, OrbColor(0x57ED7D))
        XCTAssertEqual(OrbLook.of(.speaking, palette: .olympia).ribbonA, OrbColor(0xA5121C))

        let animator = OrbAnimator()
        var now = 0.0
        for _ in 0..<180 {
            now += 1.0 / 60
            animator.advance(to: now, state: .listening, rawLevel: 0, cue: .none, palette: .olympia)
        }
        XCTAssertEqual(animator.look.ribbonB.g, OrbColor(0x57ED7D).g, accuracy: 0.001)
    }

    func testAStoppedOrbDoesNotTurn() {
        let animator = OrbAnimator()
        var now = 0.0
        run(animator, from: &now, seconds: 3, state: .error)
        let (spin, flow, breath) = (animator.spin, animator.flow, animator.breath)
        run(animator, from: &now, seconds: 3, state: .error)
        XCTAssertEqual(animator.spin, spin, accuracy: 1e-6)
        XCTAssertEqual(animator.flow, flow, accuracy: 1e-6)
        XCTAssertEqual(animator.breath, breath, accuracy: 1e-6)
    }

    func testEveryRibbonStaysOnTheCanvasInEveryState() {
        let shape = OrbShape.standard
        var strip = OrbStrip()
        for state in OrbState.allCases {
            let animator = OrbAnimator()
            var now = 0.0
            for _ in 0..<40 {
                run(animator, from: &now, seconds: 0.25, state: state, level: 1, cue: .building)
                for ribbon in shape.ribbons + shape.ghosts {
                    animator.shape(ribbon, into: &strip)
                    assertFinite(strip, "\(state)")
                    for k in 0..<OrbShape.segments {
                        // The canvas reaches 1.87 sphere radii from the centre.
                        let reach = (strip.x[k] * strip.x[k] + strip.y[k] * strip.y[k]).squareRoot() + strip.width[k] / 2
                        XCTAssertLessThan(reach, 1.85, "\(state)")
                        XCTAssertEqual(strip.nx[k] * strip.nx[k] + strip.ny[k] * strip.ny[k], 1, accuracy: 1e-6)
                    }
                }
                if animator.shapeStrand(into: &strip) != nil { assertFinite(strip, "strand, \(state)") }
            }
        }
    }

    func testTheStrandRisesSettlesAndSinks() throws {
        let animator = OrbAnimator()
        var strip = OrbStrip()
        var now = 0.0
        run(animator, from: &now, seconds: 2, state: .idle)
        XCTAssertNil(animator.shapeStrand(into: &strip), "no workshop, no strand")

        // Building: it rises from the pool and sweeps.
        run(animator, from: &now, seconds: 0.3, state: .idle, cue: .building)
        let rising = try XCTUnwrap(animator.shapeStrand(into: &strip))
        XCTAssertLessThan(rising.ease, 0.5)
        XCTAssertGreaterThan(strip.y.reduce(0, +) / Double(OrbShape.segments), 0.2, "it starts low, in the pool")
        run(animator, from: &now, seconds: 6, state: .idle, cue: .building)
        let sweeping = try XCTUnwrap(animator.shapeStrand(into: &strip))
        XCTAssertEqual(sweeping.ease, 1, accuracy: 0.001)
        XCTAssertEqual(animator.cueSettle, 0, accuracy: 0.001)
        XCTAssertEqual(sweeping.readyPulse, 0, accuracy: 0.001)
        XCTAssertLessThan(strip.light.min() ?? 1, 0.1, "an open arc: most of the ring is dark")

        // Ready: one ring of light, then a full, steady band outside the sphere.
        run(animator, from: &now, seconds: 1.0 / 60, state: .idle, cue: .ready)
        XCTAssertGreaterThan(animator.readyPulse, 0.95)
        run(animator, from: &now, seconds: 8, state: .idle, cue: .ready)
        let settled = try XCTUnwrap(animator.shapeStrand(into: &strip))
        XCTAssertEqual(animator.cueSettle, 1, accuracy: 0.001)
        XCTAssertLessThan(settled.readyPulse, 0.001, "the ring of light does not come back")
        XCTAssertGreaterThan(strip.light.min() ?? 0, 0.4, "a full band")
        XCTAssertGreaterThan(settled.radius, 1.15)

        // Gone: it sinks back, and the pool flares once.
        run(animator, from: &now, seconds: 1.5, state: .idle)
        XCTAssertTrue(animator.cueLeaving)
        run(animator, from: &now, seconds: 1, state: .idle)
        XCTAssertGreaterThan(animator.poolFlash, 0.05)
        run(animator, from: &now, seconds: 6, state: .idle)
        XCTAssertNil(animator.shapeStrand(into: &strip))
        XCTAssertLessThan(animator.poolFlash, 0.001)
    }

    func testAStrandAlreadyReadyAtLaunchDoesNotFlash() {
        let animator = OrbAnimator()
        var now = 0.0
        run(animator, from: &now, seconds: 1, state: .idle, cue: .ready)
        XCTAssertEqual(animator.readyPulse, 0)
    }

    func testTheStrandStaysVisibleWhenTheRibbonsPullTight() throws {
        // Thinking packs the ribbons into one bright band: the strand must
        // leave that band and be drawn over the glow (Fred, 2026-12-24).
        var strip = OrbStrip()
        var now = 0.0
        let idle = OrbAnimator()
        run(idle, from: &now, seconds: 8, state: .idle, cue: .building)
        let calm = try XCTUnwrap(idle.shapeStrand(into: &strip))
        let calmDepth = strip.z.map(abs).max() ?? 0

        now = 0
        let thinking = OrbAnimator()
        run(thinking, from: &now, seconds: 8, state: .thinking, cue: .building)
        let tight = try XCTUnwrap(thinking.shapeStrand(into: &strip))
        XCTAssertGreaterThan(tight.crisp, calm.crisp + 0.3)
        XCTAssertGreaterThan(tight.bright, calm.bright * 1.2)
        XCTAssertGreaterThan(strip.z.map(abs).max() ?? 0, calmDepth, "it swings more steeply through the sphere")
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
        XCTAssertTrue(state.failedAtChecks(state.requests[0]), "the code was written, then refused")
        json["log"] = [
            "2026-12-23T23:20:00 processing request: [Donner l'heure] -> donner_heure",
            "2026-12-23T23:22:00 all workers failed for 'donner_heure'",
        ]
        let none = WorkshopState(json: json, timeZone: paris)
        XCTAssertFalse(none.failedAtChecks(none.requests[0]), "no candidate at all")
    }

    func testSortsTheToolsByWhoMovesNext() {
        let board = WorkshopState(json: sample(), timeZone: paris).board()
        XCTAssertEqual(board.mine.map(\.capability), ["voir les listes de lecture Sonos disponibles", "Donner l'heure"],
                       "what waits for an approval before what waits to be launched")
        XCTAssertTrue(board.underway.isEmpty)
        XCTAssertEqual(board.made.map(\.slug), ["mettre_un_minuteur"])
        XCTAssertEqual(board.made.first?.request?.capability, "mettre un minuteur")
        XCTAssertEqual(board.original, [WorkshopTool(slug: "web_search")])
        XCTAssertEqual(board.inService, 2)

        let building = WorkshopState(json: sample(lastStatus: "building"), timeZone: paris).board()
        XCTAssertEqual(building.underway.map(\.capability), ["Donner l'heure"])
        XCTAssertEqual(building.mine.count, 1)
    }

    func testAToolApprovedDuringAConversationWaitsForTheNextOne() {
        let before = WorkshopState(json: sample(), timeZone: paris)
        var json = sample()
        json["active"] = ["mettre_un_minuteur", "web_search", "voir_listes_lecture_sonos"]
        let after = WorkshopState(json: json, timeZone: paris)
        XCTAssertEqual(after.activated(since: before), ["voir_listes_lecture_sonos"])
        XCTAssertTrue(before.activated(since: after).isEmpty)

        let live = after.board(awaiting: after.activated(since: before))
        XCTAssertEqual(live.underway.map(\.slug), ["voir_listes_lecture_sonos"])
        XCTAssertEqual(live.made.map(\.slug), ["mettre_un_minuteur"], "not in service in this conversation")
        XCTAssertEqual(live.mine.map(\.capability), ["Donner l'heure"])
        // No conversation was on: she has it at once.
        XCTAssertEqual(after.board().made.map(\.slug), ["voir_listes_lecture_sonos", "mettre_un_minuteur"])
    }

    func testARevisionWaitsBesideTheToolItRevises() {
        func state(_ status: String, approved: Bool = false) -> WorkshopState {
            var json = sample()
            var rows = json["requests"] as! [[String: Any]]
            var revision: [String: Any] = ["ts": "2026-12-28T21:00:00", "capability": "mettre un minuteur",
                                           "user_request": "Dis l'heure de fin.", "status": status,
                                           "revises": "mettre_un_minuteur"]
            if status == "built" { revision["slug"] = "mettre_un_minuteur" }
            if approved { revision["approved_ts"] = "2026-12-28T21:09:00" }
            rows.append(revision)
            json["requests"] = rows
            json["revertible"] = approved ? ["mettre_un_minuteur"] : []
            json["log"] = ["2026-12-28T21:00:01 processing revision: [mettre un minuteur] -> mettre_un_minuteur",
                           "2026-12-28T21:02:00 worker agy candidate rejected: banned import: socket",
                           "2026-12-28T21:02:00 all workers failed for 'mettre_un_minuteur'"]
            return WorkshopState(json: json, timeZone: paris)
        }

        // Being built: the tool stays in service, the revision is on its way.
        var board = state("building").board()
        XCTAssertEqual(board.underway.map(\.revises), ["mettre_un_minuteur"])
        XCTAssertEqual(board.made.map(\.slug), ["mettre_un_minuteur"])
        XCTAssertEqual(board.made.first?.request?.revises, nil, "the line of the tool is the version in service")
        XCTAssertEqual(board.made.first?.revision?.userRequest, "Dis l'heure de fin.")

        // Through the gates: it waits on a person, although a tool of that name is active.
        let ready = state("built")
        XCTAssertEqual(ready.stage(of: ready.requests[0]), .ready)
        XCTAssertEqual(ready.board().mine.first?.revises, "mettre_un_minuteur")
        XCTAssertEqual(ready.cue, .ready)
        XCTAssertEqual(ready.board().made.count, 1)

        // Refused: the reason is read under the revision's own heading.
        let failed = state("failed")
        XCTAssertEqual(failed.stage(of: failed.requests[0]), .failed)
        XCTAssertTrue(failed.failedAtChecks(failed.requests[0]))
        XCTAssertNil(failed.board().made.first?.revision)

        // Approved during a conversation: one line under way, and the tool keeps its line.
        let approved = state("built", approved: true)
        XCTAssertEqual(approved.stage(of: approved.requests[0]), .active)
        XCTAssertEqual(approved.revertible, ["mettre_un_minuteur"])
        board = approved.board(revised: ["mettre_un_minuteur"])
        XCTAssertEqual(board.underway.map(\.revises), ["mettre_un_minuteur"])
        XCTAssertEqual(board.made.map(\.slug), ["mettre_un_minuteur"])
        XCTAssertNil(board.made.first?.request?.revises)
        // At the next conversation it is simply the tool, named by its newest request.
        board = approved.board()
        XCTAssertTrue(board.underway.isEmpty)
        XCTAssertEqual(board.made.map(\.slug), ["mettre_un_minuteur"])
        XCTAssertEqual(board.made.first?.request?.userRequest, "Dis l'heure de fin.")
        XCTAssertNil(board.made.first?.revision)
    }

    func testReadsAToolsFormAndATry() throws {
        let spec = try XCTUnwrap(ToolSpec(json: [
            "slug": "voir_la_meteo_d", "description": "Météo d'un lieu.", "needs_conversation": false,
            "params": [["name": "lieu", "type": "string", "description": "Le lieu.", "required": true, "choices": [String]()],
                       ["name": "jours", "type": "integer", "required": false]]]))
        XCTAssertEqual(spec.params.map(\.name), ["lieu", "jours"])
        XCTAssertEqual(spec.params.map(\.hint), ["", "nombre entier"])
        XCTAssertEqual(spec.missing(in: ["lieu": "  "]), "lieu")
        XCTAssertNil(spec.missing(in: ["lieu": "Bordeaux"]))
        XCTAssertEqual(spec.summary(of: ["jours": "2", "lieu": "Bordeaux", "autre": "x"]), "lieu = Bordeaux · jours = 2")
        XCTAssertEqual(ToolSpec(slug: "x").summary(of: [:]), "sans paramètre")
        XCTAssertNil(ToolSpec(json: ["description": "sans nom"]))

        let data = Data(#"{"ok": true, "ran": true, "error": null, "said": ["Je regarde."], "elapsed": 0.84, "background": 1,"#.utf8)
            + Data(#" "result": {"lieu": "Bordeaux", "matin": 9, "pluie": false, "jours": [{"t": 14}]}}"#.utf8)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let trial = ToolTrial(json: json, arguments: ["lieu": "Bordeaux"], summary: "lieu = Bordeaux")
        XCTAssertTrue(trial.ok)
        XCTAssertEqual(trial.took, "0,8 s")
        XCTAssertEqual(trial.said, ["Je regarde."])
        XCTAssertEqual(trial.background, 1)
        XCTAssertEqual(trial.lines, [#"jours : [{"t":14}]"#, "lieu : Bordeaux", "matin : 9", "pluie : non"])
        let sent = trial.forRevision
        XCTAssertEqual((sent["result"] as? [String: Any])?["lieu"] as? String, "Bordeaux")
        XCTAssertEqual(sent["arguments"] as? [String: String], ["lieu": "Bordeaux"])

        let refused = ToolTrial(json: ["ok": false, "ran": false, "error": "lieu : obligatoire"])
        XCTAssertEqual([refused.ok, refused.ran], [false, false])
        XCTAssertEqual(refused.error, "lieu : obligatoire")
        XCTAssertTrue(refused.lines.isEmpty)
        XCTAssertEqual(ToolTrial(json: ["ok": true, "elapsed": 12.4, "result": "fait"]).took, "12 s")
        XCTAssertEqual(ToolTrial(json: ["ok": true, "result": "fait"]).lines, ["fait"])
    }

    func testTheSameToolAskedTwiceIsOneLine() {
        var json = sample()
        var rows = json["requests"] as! [[String: Any]]
        rows.append(["ts": "2026-12-24T09:00:00", "capability": "minuteur de cuisine", "status": "built",
                     "slug": "mettre_un_minuteur"])
        json["requests"] = rows
        let board = WorkshopState(json: json, timeZone: paris).board()
        XCTAssertEqual(board.made.map(\.slug), ["mettre_un_minuteur"])
        XCTAssertEqual(board.made.first?.request?.capability, "minuteur de cuisine", "the newest request names it")
    }
}

final class RemoteHTTPTests: XCTestCase {
    private func parse(_ text: String) -> RemoteRequest.Parsed { RemoteRequest.parse(Data(text.utf8)) }

    func testParsesAGetWithQueryAndHeaders() {
        guard case .request(let request) = parse("GET /levels?seconds=5&x=a%20b HTTP/1.1\r\nHost: ipad:7861\r\nAuthorization: Bearer abc\r\n\r\n") else {
            return XCTFail("not parsed")
        }
        XCTAssertEqual(request.method, "GET")
        XCTAssertEqual(request.path, "/levels")
        XCTAssertEqual(request.query, ["seconds": "5", "x": "a b"])
        XCTAssertEqual(request.headers["host"], "ipad:7861")
        XCTAssertTrue(request.body.isEmpty)
    }

    func testWaitsForTheWholeBody() {
        let head = "POST /say HTTP/1.1\r\nContent-Length: 12\r\n\r\n"
        XCTAssertEqual(parse("POST /say HTTP/1.1\r\nContent-Le"), .incomplete)
        XCTAssertEqual(parse(head + "Bonjour"), .incomplete)
        guard case .request(let request) = parse(head + "Bonjour à toi, et le reste est ignoré") else {
            return XCTFail("not parsed")
        }
        // 12 bytes: « à » takes two.
        XCTAssertEqual(request.text, "Bonjour à t")
    }

    func testReadsAJSONBodyAndFlags() {
        let body = #"{"orbStyle":"fluid","orbLarge":true}"#
        guard case .request(let request) = parse("post /settings?on=0&loud=yes HTTP/1.1\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)") else {
            return XCTFail("not parsed")
        }
        XCTAssertEqual(request.method, "POST")
        XCTAssertEqual(request.object?["orbStyle"] as? String, "fluid")
        XCTAssertEqual(request.object?["orbLarge"] as? Bool, true)
        XCTAssertEqual(request.flag("on"), false)
        XCTAssertEqual(request.flag("loud"), true)
        XCTAssertNil(request.flag("absent"))
    }

    func testRefusesWhatIsNotARequest() {
        XCTAssertEqual(parse("bonjour\r\n\r\n"), .invalid)
        XCTAssertEqual(parse("GET state HTTP/1.1\r\n\r\n"), .invalid)
        XCTAssertEqual(parse("GET /state HTTP/1.1\r\nsans deux-points\r\n\r\n"), .invalid)
        XCTAssertEqual(parse("POST /say HTTP/1.1\r\nContent-Length: -4\r\n\r\n"), .invalid)
        XCTAssertEqual(parse("POST /say HTTP/1.1\r\nContent-Length: 99999999\r\n\r\n"), .invalid)
        // A head that never ends is cut off, not kept forever.
        XCTAssertEqual(RemoteRequest.parse(Data(repeating: 65, count: 20_000)), .invalid)
    }

    func testOnlyTheExactTokenOpens() {
        func request(_ authorization: String?) -> RemoteRequest {
            RemoteRequest(method: "GET", path: "/state", headers: authorization.map { ["authorization": $0] } ?? [:])
        }
        XCTAssertTrue(request("Bearer s3cret").isAuthorized(token: "s3cret"))
        XCTAssertTrue(request("bearer s3cret").isAuthorized(token: "s3cret"))
        XCTAssertFalse(request("Bearer s3cre").isAuthorized(token: "s3cret"))
        XCTAssertFalse(request("Bearer s3cret!").isAuthorized(token: "s3cret"))
        XCTAssertFalse(request("s3cret").isAuthorized(token: "s3cret"))
        XCTAssertFalse(request(nil).isAuthorized(token: "s3cret"))
        // An app without a token answers nobody.
        XCTAssertFalse(request("Bearer ").isAuthorized(token: ""))
        XCTAssertFalse(request("Bearer").isAuthorized(token: ""))
    }

    func testAnswersAreWholeAndClosed() {
        let response = RemoteResponse.failure(401, "non")
        let text = String(decoding: response.serialized(), as: UTF8.self)
        XCTAssertTrue(text.hasPrefix("HTTP/1.1 401 Unauthorized\r\n"))
        XCTAssertTrue(text.contains("Content-Length: \(response.body.count)\r\n"))
        XCTAssertTrue(text.contains("Connection: close\r\n\r\n{"))
        XCTAssertEqual(RemoteResponse.png(Data([1, 2, 3])).contentType, "image/png")
    }
}

final class MicSilenceTests: XCTestCase {
    func testEnergyThatDoesNotMoveIsDigitalSilence() {
        // As measured under the mirror: 5 s of duration, not one digit of energy.
        XCTAssertEqual(MicSilence.isDigital(from: ["energy": 0, "duration": 12.0], to: ["energy": 0, "duration": 17.04]), true)
        // Deaf after having heard: the total stays where it was.
        XCTAssertEqual(MicSilence.isDigital(from: ["energy": 0.0031, "duration": 40], to: ["energy": 0.0031, "duration": 42]), true)
    }

    func testAQuietRoomIsNotSilence() {
        XCTAssertEqual(MicSilence.isDigital(from: ["energy": 0.0031, "duration": 40], to: ["energy": 0.0031000001, "duration": 42]), false)
        XCTAssertEqual(MicSilence.isDigital(from: ["energy": 0, "duration": 0], to: ["energy": 2.5e-4, "duration": 5.1]), false)
    }

    func testCannotTellWithoutAMicrophoneOrWithoutTime() {
        XCTAssertNil(MicSilence.isDigital(from: nil, to: ["energy": 0, "duration": 5]))
        XCTAssertNil(MicSilence.isDigital(from: ["energy": 0, "duration": 5], to: nil))
        XCTAssertNil(MicSilence.isDigital(from: ["level": 0], to: ["level": 0]))
        // The counters did not advance: the track is not running.
        XCTAssertNil(MicSilence.isDigital(from: ["energy": 0, "duration": 5], to: ["energy": 0, "duration": 5.2]))
        XCTAssertNil(MicSilence.isDigital(from: ["energy": 0, "duration": 5], to: ["energy": 0, "duration": 5.8], atLeast: 1))
    }
}

final class OpenClawStreamingTests: XCTestCase {
    private func at(_ seconds: TimeInterval) -> Date { Date(timeIntervalSinceReferenceDate: seconds) }

    func testDecodesToolStatusAndEncodesOpenClawChatOptions() throws {
        let json = """
        {"label":"rtvi-ai","type":"server-message","data":{"event":"tool-status","id":"call_1","tool":"ask_openclaw","text":"Je fouille le groupe…"}}
        """
        XCTAssertEqual(
            RTVI.decode(json),
            .toolStatus(id: "call_1", tool: "ask_openclaw", text: "Je fouille le groupe…"))

        let encoded = RTVI.chat(
            text: "Salut",
            speak: false,
            speaker: "fred",
            id: "c1",
            openclawMode: "direct",
            openclawSession: "main")
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(encoded.utf8)) as? [String: Any])
        let data = try XCTUnwrap(obj["data"] as? [String: Any])
        let d = try XCTUnwrap(data["d"] as? [String: Any])
        XCTAssertEqual(d["openclaw_mode"] as? String, "direct")
        XCTAssertEqual(d["openclaw_session"] as? String, "main")
    }

    func testToolStatusUpdatesReplyAndKeepsThinkingBeyondOld60sLimit() {
        var dialogue = Dialogue()
        dialogue.linkUp()
        dialogue.typed("Anniversaire de Gabin ?", now: at(0))
        let question = dialogue.entries[0].id

        dialogue.apply(.botLLMStarted, now: at(0.1))
        dialogue.apply(.toolStarted(id: "t1", name: "ask_openclaw"), now: at(0.5))
        dialogue.apply(.toolStatus(id: "t1", tool: "ask_openclaw", text: "Je fouille le groupe…"), now: at(5))

        XCTAssertEqual(
            dialogue.reply(to: question),
            Reply(text: "", tool: "ask_openclaw", status: "Je fouille le groupe…"))

        // Past 60 s and even past thinkingMax while the tool is still active: stays thinking.
        dialogue.tick(now: at(90))
        XCTAssertEqual(dialogue.orb, .thinking)
        dialogue.tick(now: at(300))
        XCTAssertEqual(dialogue.orb, .thinking)

        dialogue.apply(.toolStopped(id: "t1", cancelled: false), now: at(305))
        dialogue.apply(.botLLMStarted, now: at(305.1))
        dialogue.apply(.botLLMText("Gabin est né le 27 décembre."), now: at(305.2))
        dialogue.apply(.botLLMStopped, now: at(305.3))
        XCTAssertEqual(
            dialogue.reply(to: question),
            Reply(text: "Gabin est né le 27 décembre.", tool: nil, status: nil))
    }

    func testDirectOpenClawSlowStartStatusClearsOnFirstToken() {
        var dialogue = Dialogue()
        dialogue.linkUp()
        dialogue.typed("Dernier message ?", now: at(0))
        let question = dialogue.entries[0].id

        dialogue.apply(.botLLMStarted, now: at(0.1))
        dialogue.apply(.toolStatus(id: "direct-openclaw", tool: "openclaw", text: "OpenClaw réfléchit…"), now: at(3.1))
        XCTAssertEqual(
            dialogue.reply(to: question),
            Reply(text: "", tool: nil, status: "OpenClaw réfléchit…"))

        dialogue.apply(.botLLMText("Voici "), now: at(4.0))
        dialogue.apply(.botLLMText("la réponse."), now: at(4.2))
        XCTAssertEqual(
            dialogue.reply(to: question),
            Reply(text: "Voici la réponse.", tool: nil, status: nil))
    }
}
