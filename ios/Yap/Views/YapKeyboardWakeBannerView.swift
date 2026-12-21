import SwiftUI
import YapCore

/// "Mic Ready — Tap ↖ Back in the top-left to return to your app."
///
/// Shown across the top of Yap when Yap Keyboard has sent the user over to wake the
/// microphone. It sits right under the status bar, where iOS puts the name of the app the
/// user came from, and its arrow points at it: that link, or a swipe along the Home bar, is
/// the way back.
///
/// It is drawn like the app's primary button, the label color with the background color on
/// it, so it reads over any page in Light and in Dark. The only color in it is the live
/// dot, Yap's orange, once the microphone is open.
struct YapKeyboardWakeBannerView: View {
    let stage: YapKeyboardWakeStage
    let onDismiss: () -> Void

    private var foreground: Color { Color(uiColor: .systemBackground) }
    private var fill: Color { Color(uiColor: .label) }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            leadingGlyph
                .frame(width: 40, height: 40)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 7) {
                    if stage == .ready {
                        Circle()
                            .fill(YapTheme.accent)
                            .frame(width: 8, height: 8)
                            .accessibilityHidden(true)
                    }
                    Text(stage.title)
                        .font(.headline)
                        .foregroundStyle(foreground)
                }
                Text(stage.detail)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(foreground.opacity(0.92))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("keyboard_wake_banner_detail")
                if let footnote = stage.footnote {
                    Text(footnote)
                        .font(.footnote)
                        .foregroundStyle(foreground.opacity(0.66))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.footnote.weight(.bold))
                    .foregroundStyle(foreground.opacity(0.7))
                    .frame(width: 30, height: 30)
                    .background(foreground.opacity(0.14), in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss")
            .accessibilityIdentifier("keyboard_wake_banner_dismiss")
        }
        .padding(.leading, 12)
        .padding(.trailing, 10)
        .padding(.vertical, 12)
        .background(fill, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .shadow(color: .black.opacity(0.22), radius: 18, x: 0, y: 8)
        .padding(.horizontal, 10)
        .padding(.top, 4)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(stage.spokenText)
        .accessibilityIdentifier("keyboard_wake_banner")
    }

    /// Ready: an arrow up and to the left, at the previous app's name in the status bar.
    @ViewBuilder
    private var leadingGlyph: some View {
        switch stage {
        case .ready:
            Image(systemName: "arrow.up.left")
                .font(.title3.weight(.bold))
                .foregroundStyle(fill)
                .frame(width: 40, height: 40)
                .background(foreground, in: Circle())
                .accessibilityHidden(true)
        case .waking:
            ProgressView()
                .tint(foreground)
                .frame(width: 40, height: 40)
                .background(foreground.opacity(0.14), in: Circle())
        case .failed:
            Image(systemName: "mic.slash.fill")
                .font(.body.weight(.semibold))
                .foregroundStyle(foreground)
                .frame(width: 40, height: 40)
                .background(foreground.opacity(0.14), in: Circle())
                .accessibilityHidden(true)
        }
    }
}

/// Lays the wake banner over the app, whatever page it is on. Attached once, where the
/// app's root is put on screen (`YapApp`), so no page has to know about it.
private struct YapKeyboardWakeBannerModifier: ViewModifier {
    @EnvironmentObject private var model: YapAppModel
    @ObservedObject private var wake = YapKeyboardWakeReturn.shared
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let stage = wake.isPresented ? model.keyboardWakeStage : nil
        content
            .overlay(alignment: .top) {
                if let stage {
                    YapKeyboardWakeBannerView(stage: stage) {
                        model.dismissKeyboardWakeReturn(reason: "closed")
                    }
                    .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                    .zIndex(1)
                }
            }
            .animation(.snappy(duration: 0.3), value: stage)
            .onChange(of: scenePhase) { _, phase in
                // Gone back to the app they were typing in: the banner has done its job.
                if phase == .background {
                    model.dismissKeyboardWakeReturn(reason: "left")
                }
            }
            // Staying in Yap after all: the banner is over the navigation bar, and the
            // first move to another page takes it out of the way.
            .onChange(of: model.selectedTab) { _, _ in
                model.dismissKeyboardWakeReturn(reason: "navigated")
            }
            .onChange(of: model.settingsPath) { _, _ in
                model.dismissKeyboardWakeReturn(reason: "navigated")
            }
            .onChange(of: model.meetingsNavigation.path) { _, _ in
                model.dismissKeyboardWakeReturn(reason: "navigated")
            }
            .onChange(of: model.ambientNavigation.path) { _, _ in
                model.dismissKeyboardWakeReturn(reason: "navigated")
            }
            .onChange(of: model.isDictating) { _, isDictating in
                // Dictating in Yap itself: the microphone has other things to say.
                if isDictating {
                    model.dismissKeyboardWakeReturn(reason: "dictating")
                }
            }
            .task(id: stage) {
                // Still here long after the microphone was ready: it steps aside.
                guard stage == .ready else { return }
                try? await Task.sleep(for: .seconds(YapKeyboardWakeStage.readyLifetime))
                guard !Task.isCancelled else { return }
                model.dismissKeyboardWakeReturn(reason: "expired")
            }
    }
}

extension View {
    /// Shows "Mic Ready" across the top when Yap Keyboard has sent the user here to wake
    /// the microphone. Needs the app model in the environment.
    func yapKeyboardWakeBanner() -> some View {
        modifier(YapKeyboardWakeBannerModifier())
    }
}
