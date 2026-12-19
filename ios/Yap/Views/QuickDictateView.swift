import SwiftUI
import YapCore

/// The Action Button sheet: listen, clean up, copy. Nothing else on screen.
struct QuickDictateView: View {
    @EnvironmentObject private var model: YapAppModel

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 24)
            content
            Spacer(minLength: 24)
            actions
                .padding(.horizontal, 24)
                .padding(.bottom, 20)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(uiColor: .systemBackground).ignoresSafeArea())
        .animation(.snappy(duration: 0.25), value: model.quickDictate)
    }

    @ViewBuilder
    private var content: some View {
        switch model.quickDictate {
        case .listening, .none:
            VStack(spacing: 28) {
                YapWaveformView(
                    level: model.audioLevel,
                    isActive: model.isDictating,
                    barCount: 21,
                    tint: YapTheme.textPrimary,
                    maxBarHeight: 64,
                    barWidth: 4,
                    spacing: 5
                )
                HStack(spacing: 8) {
                    Circle()
                        .fill(YapTheme.recording)
                        .frame(width: 8, height: 8)
                    Text("Listening")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                Text(model.livePartialText.isEmpty ? "Say what you want to copy." : model.livePartialText)
                    .font(.title3)
                    .foregroundStyle(model.livePartialText.isEmpty ? .secondary : .primary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 28)
                    .frame(minHeight: 84, alignment: .top)
                    .accessibilityIdentifier("quick_dictate_live_text")
            }

        case .formatting:
            VStack(spacing: 16) {
                ProgressView()
                    .controlSize(.large)
                Text("Cleaning up…")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

        case .copied(let text):
            VStack(spacing: 22) {
                Label {
                    Text("Copied to Clipboard")
                } icon: {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(YapTheme.success)
                }
                .font(.headline)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 11)
                    .background(Color(uiColor: .secondarySystemBackground), in: Capsule())
                    .accessibilityIdentifier("quick_dictate_copied_pill")

                ScrollView {
                    Text(text)
                        .font(.title3)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 28)
                        .textSelection(.enabled)
                }
                .frame(maxHeight: 260)

                Text("Saved to Yap history")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

        case .nothingHeard:
            ContentUnavailableView(
                "Didn't Catch That",
                systemImage: "mic.slash",
                description: Text("Yap didn't hear anything to copy.")
            )

        case .failed(let message):
            ContentUnavailableView(
                "Can't Listen Right Now",
                systemImage: "exclamationmark.triangle",
                description: Text(message)
            )
        }
    }

    @ViewBuilder
    private var actions: some View {
        switch model.quickDictate {
        case .listening, .none:
            VStack(spacing: 12) {
                Button {
                    model.finishQuickDictate()
                } label: {
                    Text("Done")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .frame(height: 30)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .accessibilityIdentifier("quick_dictate_done")

                Button("Cancel") {
                    model.dismissQuickDictate()
                }
                .font(.body)
                .foregroundStyle(.secondary)

                Text("Stops by itself after a short pause.")
                    .font(.footnote)
                    .foregroundStyle(.tertiary)
            }

        case .formatting:
            EmptyView()

        case .copied(let text):
            VStack(spacing: 12) {
                HStack(spacing: 12) {
                    Button {
                        model.copyToClipboard(text)
                        YapHaptics.success()
                    } label: {
                        Label("Copy Again", systemImage: "doc.on.doc")
                            .frame(maxWidth: .infinity)
                            .frame(height: 30)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)

                    Button {
                        model.beginQuickDictate()
                    } label: {
                        Label("Dictate Again", systemImage: "mic")
                            .frame(maxWidth: .infinity)
                            .frame(height: 30)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .accessibilityIdentifier("quick_dictate_again")
                }
                doneButton
            }

        case .nothingHeard, .failed:
            VStack(spacing: 12) {
                Button {
                    model.beginQuickDictate()
                } label: {
                    Label("Try Again", systemImage: "mic")
                        .frame(maxWidth: .infinity)
                        .frame(height: 30)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                doneButton
            }
        }
    }

    private var doneButton: some View {
        Button {
            model.dismissQuickDictate()
        } label: {
            Text("Done")
                .font(.headline)
                .frame(maxWidth: .infinity)
                .frame(height: 30)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .accessibilityIdentifier("quick_dictate_close")
    }
}
