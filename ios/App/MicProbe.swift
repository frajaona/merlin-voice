#if DEBUG
import AVFoundation
import os

/// Test tool: two seconds of the raw microphone, with no voice processing
/// and no WebRTC, to tell a quiet room from a microphone that gives nothing.
/// `OLYMPIA_TEST_RAWMIC=1`; the result goes to the device log.
enum MicProbe {
    private final class Meter: @unchecked Sendable {
        let lock = NSLock()
        var sum = 0.0
        var count = 0
        var peak: Float = 0
    }

    static func run() async {
        let log = Logger(subsystem: "com.merlin.olympia", category: "test")
        guard await AVAudioApplication.requestRecordPermission() else {
            log.notice("OLYMPIA rawmic permission denied")
            return
        }
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.record, mode: .measurement)
            try session.setActive(true)
        } catch {
            log.notice("OLYMPIA rawmic session error \(error.localizedDescription, privacy: .public)")
            return
        }
        #endif
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        let meter = Meter()
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { buffer, _ in
            guard let samples = buffer.floatChannelData?[0] else { return }
            var sum = 0.0
            var peak: Float = 0
            for index in 0..<Int(buffer.frameLength) {
                let value = samples[index]
                sum += Double(value * value)
                peak = max(peak, abs(value))
            }
            meter.lock.withLock {
                meter.sum += sum
                meter.count += Int(buffer.frameLength)
                meter.peak = max(meter.peak, peak)
            }
        }
        do {
            try engine.start()
        } catch {
            log.notice("OLYMPIA rawmic engine error \(error.localizedDescription, privacy: .public)")
            return
        }
        try? await Task.sleep(for: .seconds(2))
        engine.stop()
        input.removeTap(onBus: 0)
        #if os(iOS)
        try? session.setActive(false, options: .notifyOthersOnDeactivation)
        #endif
        let (sum, count, peak) = meter.lock.withLock { (meter.sum, meter.count, meter.peak) }
        let rms = count > 0 ? (sum / Double(count)).squareRoot() : -1
        let line = String(format: "OLYMPIA rawmic samples=%d rms=%.3e peak=%.3e rate=%.0f", count, rms, Double(peak), format.sampleRate)
        log.notice("\(line, privacy: .public)")
    }
}
#endif
