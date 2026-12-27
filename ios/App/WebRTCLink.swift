import AVFoundation
import Foundation
import OlympiaCore
import os
@preconcurrency import WebRTC

struct LinkConfig: Equatable {
    var base: URL
    var token: String
    var lang: String
    /// False for a text-only session: no microphone track is offered, so the
    /// microphone is never opened and its permission never asked.
    var mic = true
    /// The one family member the session is opened for (`DeviceIdentity`);
    /// nil for a shared device, where the server tells voices apart.
    var identity: String? = nil
}

/// One WebRTC session with the bot, speaking exactly what
/// `static/index.html` speaks: microphone up, voice down, and RTVI JSON on
/// the `pipecat` data channel. The server is untouched by this client.
@MainActor
final class WebRTCLink: NSObject {
    enum Event {
        /// The data channel is open: the session is live.
        case up
        /// The session ended without being asked to.
        case down
        case message(RTVIEvent)
    }

    var onEvent: ((Event) -> Void)?

    var micEnabled = true {
        didSet { localTrack?.isEnabled = micEnabled }
    }

    var soundEnabled = true {
        didSet { applySound() }
    }

    private static let factory: RTCPeerConnectionFactory = {
        RTCInitializeSSL()
        return RTCPeerConnectionFactory()
    }()

    /// Test hook (simulator): run a session without any audio.
    static var audioDisabled = false
    /// Test hook: log the loudest microphone and voice levels every second.
    static var logsLevels = false
    nonisolated private static let log = Logger(subsystem: "com.merlin.olympia", category: "test")
    private var levelTicks = 0

    private let api: ServerAPI
    private var pc: RTCPeerConnection?
    private var channel: RTCDataChannel?
    private var localTrack: RTCAudioTrack?
    private var pingTimer: Timer?
    private var statsTimer: Timer?
    private var graceTask: Task<Void, Never>?
    private var isUp = false
    private var hasMic = true

    init(api: ServerAPI) {
        self.api = api
    }

    // MARK: Session

    /// Opens a session. Returns once the offer/answer exchange is done;
    /// `.up` follows when the data channel opens. Throws `LinkError`.
    func connect(_ config: LinkConfig) async throws {
        close()
        hasMic = config.mic
        if config.mic, !Self.audioDisabled {
            guard await AVAudioApplication.requestRecordPermission() else { throw LinkError.microphoneDenied }
        }
        Self.configureAudioSession()

        let configuration = RTCConfiguration()
        configuration.iceServers = []  // LAN / tailnet only: host candidates.
        configuration.sdpSemantics = .unifiedPlan
        let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        guard let pc = Self.factory.peerConnection(with: configuration, constraints: constraints, delegate: self) else {
            throw LinkError.negotiation("WebRTC indisponible")
        }
        self.pc = pc

        // Same shape as the dashboard: the microphone track, plus one
        // receive-only audio transceiver for the voice. A text-only session
        // offers the second alone: WebRTC opens the microphone only for a
        // track that is sent.
        if config.mic {
            let source = Self.factory.audioSource(with: constraints)
            let track = Self.factory.audioTrack(with: source, trackId: "olympia-mic")
            track.isEnabled = micEnabled
            _ = pc.add(track, streamIds: ["olympia"])
            localTrack = track
        }
        let receive = RTCRtpTransceiverInit()
        receive.direction = .recvOnly
        _ = pc.addTransceiver(of: .audio, init: receive)

        guard let channel = pc.dataChannel(forLabel: RTVI.dataChannelLabel, configuration: RTCDataChannelConfiguration()) else {
            throw LinkError.negotiation("canal de données refusé")
        }
        channel.delegate = self
        self.channel = channel

        do {
            let offer = try await pc.offer(for: constraints)
            try await pc.setLocalDescription(offer)
        } catch {
            throw LinkError.negotiation(error.localizedDescription)
        }
        // Host candidates gather in well under 100 ms on a LAN.
        for _ in 0..<20 where pc.iceGatheringState != .complete {
            try? await Task.sleep(for: .milliseconds(25))
        }
        guard self.pc === pc, let local = pc.localDescription else { throw CancellationError() }

        let answer = try await api.offer(base: config.base, token: config.token,
                                         sdp: local.sdp, type: "offer", lang: config.lang, identity: config.identity)
        guard self.pc === pc else { throw CancellationError() }
        do {
            try await pc.setRemoteDescription(RTCSessionDescription(type: .answer, sdp: answer.sdp))
        } catch {
            throw LinkError.negotiation(error.localizedDescription)
        }
        guard self.pc === pc else { throw CancellationError() }
        applySound()

        // The data channel should open within a moment; if it never does
        // (UDP blocked, server gone mid-handshake), report a drop.
        graceTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled, let self, self.pc === pc, !self.isUp else { return }
            self.drop()
        }
    }

    func close() {
        graceTask?.cancel()
        graceTask = nil
        pingTimer?.invalidate()
        pingTimer = nil
        statsTimer?.invalidate()
        statsTimer = nil
        channel?.delegate = nil
        channel?.close()
        channel = nil
        localTrack = nil
        pc?.delegate = nil
        pc?.close()
        pc = nil
        isUp = false
        SoundLevel.shared.set(mic: 0, voice: 0)
    }

    func send(_ text: String) {
        guard let channel, channel.readyState == .open else { return }
        channel.sendData(RTCDataBuffer(data: Data(text.utf8), isBinary: false))
    }

    // MARK: Internals

    private func drop() {
        guard pc != nil else { return }
        close()
        onEvent?(.down)
    }

    private func applySound() {
        for transceiver in pc?.transceivers ?? [] where transceiver.mediaType == .audio {
            transceiver.receiver.track?.isEnabled = soundEnabled
        }
    }

    private func channelOpened() {
        guard !isUp else { return }
        isUp = true
        graceTask?.cancel()
        send(RTVI.ping)
        send(RTVI.clientReady(id: "cr-\(Int(Date().timeIntervalSince1970 * 1000))"))
        // No microphone: tell the server its audio input is off, or it logs
        // a missing-audio warning every two seconds.
        if !hasMic { send(RTVI.audioInput(enabled: false)) }
        // Keep-alive: after its first data-channel message the server
        // declares the connection dead after 3 s of silence.
        pingTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.send(RTVI.ping) }
        }
        statsTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.sampleLevels() }
        }
        onEvent?(.up)
    }

    /// Audio levels for the orb, from the connection statistics.
    private func sampleLevels() {
        if Self.logsLevels {
            levelTicks += 1
            if levelTicks % 10 == 0 {
                let peaks = SoundLevel.shared.drainPeaks()
                let line = String(format: "OLYMPIA levels mic=%.2f voice=%.2f", peaks.mic, peaks.voice)
                Self.log.notice("\(line, privacy: .public)")
            }
        }
        let detailed = Self.logsLevels && levelTicks % 10 == 0
        pc?.statistics { report in
            var mic = 0.0
            var voice = 0.0
            if detailed {
                // Raw numbers, to tell a silent room from a dead microphone.
                for stat in report.statistics.values where stat.type == "media-source" || stat.type == "inbound-rtp" {
                    let level = (stat.values["audioLevel"] as? NSNumber)?.doubleValue ?? -1
                    let energy = (stat.values["totalAudioEnergy"] as? NSNumber)?.doubleValue ?? -1
                    let duration = (stat.values["totalSamplesDuration"] as? NSNumber)?.doubleValue ?? -1
                    let line = String(format: "OLYMPIA raw %@ level=%.3e energy=%.3e duration=%.1f", stat.type, level, energy, duration)
                    Self.log.notice("\(line, privacy: .public)")
                }
                #if os(iOS)
                let session = AVAudioSession.sharedInstance()
                let inputs = session.currentRoute.inputs.map { "\($0.portType.rawValue)/\($0.portName)" }.joined(separator: ",")
                let outputs = session.currentRoute.outputs.map { $0.portType.rawValue }.joined(separator: ",")
                let state = "OLYMPIA session category=\(session.category.rawValue) mode=\(session.mode.rawValue) in=[\(inputs)] out=[\(outputs)] inputAvailable=\(session.isInputAvailable) inputMuted=\(AVAudioApplication.shared.isInputMuted) permission=\(AVAudioApplication.shared.recordPermission.rawValue) rate=\(session.sampleRate)"
                Self.log.notice("\(state, privacy: .public)")
                #endif
            }
            for stat in report.statistics.values {
                guard stat.values["kind"] as? String == "audio",
                      let level = (stat.values["audioLevel"] as? NSNumber)?.doubleValue
                else { continue }
                if stat.type == "media-source" { mic = max(mic, level) }
                if stat.type == "inbound-rtp" { voice = max(voice, level) }
            }
            SoundLevel.shared.set(mic: SoundLevel.shaped(mic, gain: 1.7), voice: SoundLevel.shaped(voice, gain: 1.0))
        }
    }

    /// The connection's counters for the microphone (`mic`) and Olympia's
    /// voice (`voice`): level now, energy and duration since the session
    /// opened. Empty without a session; no `mic` in a text-only one.
    func rawAudio() async -> [String: [String: Double]] {
        guard let pc else { return [:] }
        return await withCheckedContinuation { continuation in
            pc.statistics { report in
                var result: [String: [String: Double]] = [:]
                for stat in report.statistics.values where stat.values["kind"] as? String == "audio" {
                    guard stat.type == "media-source" || stat.type == "inbound-rtp" else { continue }
                    var numbers: [String: Double] = [:]
                    for (name, key) in [("level", "audioLevel"), ("energy", "totalAudioEnergy"), ("duration", "totalSamplesDuration")] {
                        if let value = (stat.values[key] as? NSNumber)?.doubleValue { numbers[name] = value }
                    }
                    result[stat.type == "media-source" ? "mic" : "voice"] = numbers
                }
                continuation.resume(returning: result)
            }
        }
    }

    /// Play-and-record with the system's echo cancellation, on the
    /// loudspeaker (not the earpiece), Bluetooth allowed. Together with the
    /// `audio` background mode this keeps the session alive with the screen
    /// locked or the app in the background.
    /// The Mac has no audio session to set up: WebRTC opens the default
    /// microphone and loudspeaker, with its own echo cancellation.
    private static func configureAudioSession() {
        #if os(iOS)
        if audioDisabled {
            // WebRTC never starts its audio unit: signalling, data channel
            // and RTVI can be exercised where there is no usable microphone.
            RTCAudioSession.sharedInstance().useManualAudio = true
            RTCAudioSession.sharedInstance().isAudioEnabled = false
            return
        }
        let configuration = RTCAudioSessionConfiguration.webRTC()
        configuration.category = AVAudioSession.Category.playAndRecord.rawValue
        configuration.mode = AVAudioSession.Mode.videoChat.rawValue
        configuration.categoryOptions = [.defaultToSpeaker, .allowBluetoothHFP]
        RTCAudioSessionConfiguration.setWebRTC(configuration)
        #endif
    }
}

// WebRTC calls its delegates on its own threads; everything hops to the main
// actor and is ignored if it comes from a session that is no longer current.

extension WebRTCLink: RTCPeerConnectionDelegate {
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceConnectionState) {
        Task { @MainActor in
            guard self.pc === peerConnection else { return }
            switch newState {
            case .failed, .closed:
                self.drop()
            case .disconnected:
                // Often transient (Wi-Fi roam). Give it a moment.
                try? await Task.sleep(for: .seconds(2.5))
                if self.pc === peerConnection, peerConnection.iceConnectionState == .disconnected {
                    self.drop()
                }
            default:
                break
            }
        }
    }

    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didAdd rtpReceiver: RTCRtpReceiver, streams mediaStreams: [RTCMediaStream]) {
        Task { @MainActor in
            guard self.pc === peerConnection else { return }
            self.applySound()
        }
    }

    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didChange stateChanged: RTCSignalingState) {}
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didAdd stream: RTCMediaStream) {}
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didRemove stream: RTCMediaStream) {}
    nonisolated func peerConnectionShouldNegotiate(_ peerConnection: RTCPeerConnection) {}
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceGatheringState) {}
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {}
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {}
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didOpen dataChannel: RTCDataChannel) {}
}

extension WebRTCLink: RTCDataChannelDelegate {
    nonisolated func dataChannelDidChangeState(_ dataChannel: RTCDataChannel) {
        let state = dataChannel.readyState
        Task { @MainActor in
            guard self.channel === dataChannel else { return }
            switch state {
            case .open: self.channelOpened()
            case .closed: self.drop()
            default: break
            }
        }
    }

    nonisolated func dataChannel(_ dataChannel: RTCDataChannel, didReceiveMessageWith buffer: RTCDataBuffer) {
        guard !buffer.isBinary,
              let text = String(data: buffer.data, encoding: .utf8),
              let event = RTVI.decode(text)
        else { return }
        // The main queue is strictly first-in first-out: LLM tokens must
        // reach the thread in the order they were sent.
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                guard self.channel === dataChannel else { return }
                self.onEvent?(.message(event))
            }
        }
    }
}
