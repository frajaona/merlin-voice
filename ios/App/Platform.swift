import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

// The same screens run on iPhone, iPad and the Mac. What differs between
// them is kept here.

extension View {
    /// A field for an address, a token or a first name: kept as typed.
    @ViewBuilder
    func verbatimEntry(address: Bool = false) -> some View {
        #if os(iOS)
        self.textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .keyboardType(address ? .URL : .default)
        #else
        self.autocorrectionDisabled()
        #endif
    }

    /// A sheet's title: small and centred on iPhone and iPad. On the Mac a
    /// sheet has no size of its own, so it gets one here.
    @ViewBuilder
    func sheetChrome() -> some View {
        #if os(iOS)
        self.navigationBarTitleDisplayMode(.inline)
        #else
        self.formStyle(.grouped)
            .frame(minWidth: 520, idealWidth: 560, minHeight: 540, idealHeight: 680)
        #endif
    }
}

/// Keeps the screen on while a session is live.
@MainActor
enum KeepAwake {
    #if os(macOS)
    private static var activity: NSObjectProtocol?
    #endif

    static func set(_ on: Bool) {
        #if os(iOS)
        UIApplication.shared.isIdleTimerDisabled = on
        #else
        if on, activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(
                options: [.idleDisplaySleepDisabled, .userInitiated], reason: "Session Olympia")
        } else if !on, let running = activity {
            ProcessInfo.processInfo.endActivity(running)
            activity = nil
        }
        #endif
    }
}
