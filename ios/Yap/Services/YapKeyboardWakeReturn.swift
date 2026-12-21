import Combine
import Foundation
import YapCore

// The trip from Yap Keyboard to Yap and back.
//
// A keyboard extension cannot open the microphone. When the voice bridge is cold, a tap on
// the keyboard's voice key opens Yap with `yap://dictate?source=keyboard&wake=1`. Yap takes
// the microphone, keeps it warm, and says one thing across the top of the screen: the mic
// is ready, and here is the way back. Nothing is recorded in Yap. The user returns to the
// app they were typing in and holds the key to talk there.
//
// It is kept out of `YapDictationBridge.swift` on purpose: the model there gains one call,
// in `handleIncomingURL`, and everything the wake is lives here and in
// `YapKeyboardWakeBannerView.swift`.

/// Whether the "Mic Ready" banner is up. The app model has no stored state for it: this is
/// the one place that knows the user arrived from the keyboard and has not left again.
@MainActor
final class YapKeyboardWakeReturn: ObservableObject {
    static let shared = YapKeyboardWakeReturn()

    /// The keyboard sent the user here and they have not gone back, or dismissed it.
    @Published private(set) var isPresented = false
    /// When the keyboard's link arrived.
    private(set) var arrivedAt: Date?

    private init() {}

    func present(now: Date = Date()) {
        arrivedAt = now
        if !isPresented { isPresented = true }
    }

    /// - Parameter reason: for the diagnostic log: `left`, `closed`, `expired`, `dictating`,
    ///   `navigated`.
    func dismiss(reason: String) {
        guard isPresented else { return }
        isPresented = false
        yapLog(.app, "keyboard_wake.dismissed", [
            "reason": reason,
            "seconds": arrivedAt.map { Int(Date().timeIntervalSince($0)) }
        ])
        arrivedAt = nil
    }
}

extension YapAppModel {
    /// Yap Keyboard asked for the microphone and nothing else (`wake=1`).
    ///
    /// The voice bridge starts at once, while Yap is in front, which is the only time iOS
    /// lets it; from then on it survives in the background for the keep-warm window. No
    /// dictation is started and no tab is switched: the user is on their way back.
    func handleKeyboardWake() {
        yapLog(.app, "keyboard_wake.arrived", ["warm": isVoiceBridgeWarm])
        startVoiceBridge()
        YapKeyboardWakeReturn.shared.present()
    }

    /// What the banner says right now, or `nil` when there is nothing to say.
    var keyboardWakeStage: YapKeyboardWakeStage? {
        guard YapKeyboardWakeReturn.shared.isPresented else { return nil }
        return YapKeyboardWakeStage.resolve(
            isWarm: isVoiceBridgeWarm,
            isStarting: isVoiceBridgeStarting,
            isBridgeOn: bridgeWarmUntil != nil,
            failureMessage: voiceBridgeMessage
        )
    }

    /// The user arrived from the keyboard and the microphone is live: they can go back.
    var keyboardWakeReturnReady: Bool {
        keyboardWakeStage == .ready
    }

    func dismissKeyboardWakeReturn(reason: String) {
        YapKeyboardWakeReturn.shared.dismiss(reason: reason)
    }
}
