import Foundation

/// Tells a microphone that hears nothing from one that is handed silence.
///
/// While the screen of an iPad is mirrored, iOS gives the app zeros in
/// place of the microphone, and a session that ran under the mirror stays
/// that way after the mirror stops (measured on an iPad mini, 2026-12-26).
/// A room, however quiet, never gives exactly zero: the connection's total
/// audio energy that has not moved by one digit, while its duration went
/// on, is that digital silence.
public enum MicSilence {
    /// Two readings of the microphone's counters (`energy`, `duration`, as
    /// WebRTC's `media-source` gives them), the second taken later.
    /// True: digital silence. False: the microphone hears. Nil: cannot
    /// tell (no microphone in this session, or too little time between
    /// the readings).
    public static func isDigital(from before: [String: Double]?, to after: [String: Double]?,
                                 atLeast seconds: Double = 0.5) -> Bool? {
        guard let energy0 = before?["energy"], let energy1 = after?["energy"],
              let duration0 = before?["duration"], let duration1 = after?["duration"],
              duration1 - duration0 >= seconds
        else { return nil }
        return energy1 == energy0
    }
}
