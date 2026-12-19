import SwiftUI
import YapCore

struct DictateTabView: View {
    @EnvironmentObject private var model: YapAppModel
    @State private var toast: String? = nil

    var body: some View {
        NavigationStack {
            List {
                if model.bridgeWarmUntil != nil {
                    voiceBridgeSection
                }

                dictateSection

                if let banner = model.dictationStatusBanner {
                    Section {
                        Label(banner, systemImage: "exclamationmark.circle")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .swipeActions {
                                Button("Dismiss") {
                                    model.dictationStatusBanner = nil
                                }
                            }
                    }
                }

                if hasOutput {
                    transcriptSection
                }

                catchUpSection
                recentSection
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Dictate")
            .navigationBarTitleDisplayMode(.large)
            .overlay(alignment: .top) {
                if let toast {
                    Text(toast)
                        .font(.footnote.weight(.medium))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.regularMaterial, in: Capsule())
                        .padding(.top, 6)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .animation(.snappy(duration: 0.2), value: toast)
        }
    }

    /// True for any dictation in progress, including one Yap Keyboard started by waking the app,
    /// so the main control always offers a way to finish it.
    private var isAppDictation: Bool {
        model.isDictating
    }

    private var hasOutput: Bool {
        (isAppDictation && !model.livePartialText.isEmpty) || !model.currentFormattedText.isEmpty
    }

    // MARK: - Keyboard Voice Bridge

    private var voiceBridgeSection: some View {
        Section {
            Label {
                VStack(alignment: .leading, spacing: 3) {
                    Text(model.showsReturnToAppHint ? "Listening — go back to your app" : "Keyboard voice bridge is on")
                        .font(.body.weight(.medium))
                    Text(bridgeDetail)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } icon: {
                Image(systemName: "dot.radiowaves.left.and.right")
                    .foregroundStyle(model.isVoiceBridgeWarm ? YapTheme.success : YapTheme.textSecondary)
            }
            .padding(.vertical, 2)

            Button("Turn Off") {
                model.stopVoiceBridge()
            }
            .accessibilityIdentifier("home_bridge_stop")
        }
    }

    private var bridgeDetail: String {
        let until = model.bridgeWarmUntil.map { $0.formatted(date: .omitted, time: .shortened) } ?? ""
        if model.showsReturnToAppHint {
            return "Tap the back arrow at the top left of the screen. Yap Keyboard keeps dictating there without opening Yap again until \(until)."
        }
        return "Yap Keyboard can dictate without opening Yap until \(until). iOS shows the microphone indicator while this is on; audio is discarded unless you are dictating."
    }

    // MARK: - Dictate

    private var dictateSection: some View {
        Section {
            VStack(spacing: 14) {
                Button {
                    YapHaptics.medium()
                    model.toggleDictation(source: .app)
                } label: {
                    ZStack {
                        Circle()
                            .fill(isAppDictation ? YapTheme.recording : YapTheme.accent)
                            .frame(width: 88, height: 88)
                        Image(systemName: isAppDictation ? "stop.fill" : "mic.fill")
                            .font(.system(size: 32, weight: .semibold))
                            .foregroundStyle(.white)
                            .contentTransition(.symbolEffect(.replace))
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isAppDictation ? "Stop Dictation" : "Dictate")
                .accessibilityIdentifier("home_dictate_orb")

                YapWaveformView(
                    level: model.audioLevel,
                    isActive: isAppDictation,
                    barCount: 17,
                    tint: YapTheme.textSecondary,
                    maxBarHeight: 22
                )
                .opacity(isAppDictation ? 1 : 0)

                VStack(spacing: 3) {
                    Text(isAppDictation ? "Listening" : "Tap to Dictate")
                        .font(.headline)
                    Text(engineCaption)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
        }
    }

    private var engineCaption: String {
        if model.speechService.isRunningOnSimulator {
            return "\(model.settings.speechEngine.shortName) · Simulator plays a scripted phrase"
        }
        return "\(model.settings.speechEngine.shortName) · On this iPhone only"
    }

    // MARK: - Transcript

    private var transcriptSection: some View {
        let isLive = isAppDictation && !model.livePartialText.isEmpty
        let text = isLive ? model.livePartialText : model.currentFormattedText
        let wasCleaned = !isLive && !model.currentRawText.isEmpty && model.currentRawText != model.currentFormattedText

        return Section {
            Text(text)
                .font(.body)
                .foregroundStyle(isLive ? .secondary : .primary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
                .accessibilityIdentifier("home_transcript_text")

            if !isLive {
                HStack(spacing: 10) {
                    Button {
                        model.copyToClipboard(text)
                        show("Copied")
                    } label: {
                        actionLabel("Copy", systemImage: "doc.on.doc")
                    }
                    .buttonStyle(.bordered)

                    ShareLink(item: text) {
                        actionLabel("Share", systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(.bordered)

                    Spacer()

                    Button("Clear") {
                        model.clearCurrentOutput()
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                }
                .font(.subheadline)
            }
        } header: {
            Text(isLive ? "Listening" : "Last Dictation")
        } footer: {
            if wasCleaned {
                Text("Fillers and restarts were cleaned up on this iPhone.")
            }
        }
    }

    /// A compact icon-and-title label. A plain `Label` inside a list row reserves the row's
    /// icon column, which is too wide for a small bordered button.
    private func actionLabel(_ title: String, systemImage: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: systemImage)
            Text(title)
        }
        .fixedSize()
    }

    // MARK: - Quick Catch-Up

    private var catchUpSection: some View {
        let summary = model.catchUpSummary
        return Section {
            Picker("Window", selection: Binding(
                get: { model.selectedCatchUpWindow },
                set: { model.setCatchUpWindow($0) }
            )) {
                ForEach(YapCatchUpWindow.allCases) { window in
                    Text(window.displayTitle).tag(window)
                }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("home_catchup_picker")

            if summary.isPrivacyLocked {
                Label("Privacy Lock is on. Summaries are hidden.", systemImage: "lock.fill")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else if summary.isEmpty {
                Text("Nothing was said in the last \(model.selectedCatchUpWindow.displayTitle).")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Button("Load Sample Conversation") {
                    model.seedSampleConversation()
                }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    Text(summary.headline)
                        .font(.subheadline.weight(.semibold))
                    ForEach(Array(summary.bullets.enumerated()), id: \.offset) { _, bullet in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text("•")
                                .foregroundStyle(.secondary)
                            Text(bullet)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .font(.subheadline)
                    }
                    Text(summary.timeSpanDescription)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 2)

                Button {
                    model.copyToClipboard(summary.shareableText)
                    show("Copied")
                } label: {
                    Label("Copy Summary", systemImage: "doc.on.doc")
                }

                Button {
                    model.toggleReadAloudCatchUp()
                } label: {
                    Label(
                        model.speechService.isSpeakingCatchUp ? "Stop Reading" : "Read Aloud",
                        systemImage: model.speechService.isSpeakingCatchUp ? "stop.circle" : "speaker.wave.2"
                    )
                }
            }
        } header: {
            Text("Quick Catch-Up")
        }
    }

    // MARK: - Recent

    private var recentSection: some View {
        Section {
            if model.history.isEmpty {
                Text("Dictations from Yap, Yap Keyboard, the Action Button and your Mac appear here.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(model.history.prefix(30)) { item in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.formattedText)
                            .font(.body)
                            .lineLimit(4)
                        HStack(spacing: 5) {
                            Image(systemName: item.source.symbolName)
                                .imageScale(.small)
                            Text("\(item.source.displayLabel) · \(item.createdAt.formatted(date: .omitted, time: .shortened)) · \(item.wordCount) words")
                        }
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            model.deleteHistoryItem(item)
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
                    .swipeActions(edge: .leading) {
                        Button {
                            model.copyToClipboard(item.formattedText)
                            show("Copied")
                        } label: {
                            Label("Copy", systemImage: "doc.on.doc")
                        }
                        .tint(.blue)
                    }
                    .contextMenu {
                        Button {
                            model.copyToClipboard(item.formattedText)
                            show("Copied")
                        } label: {
                            Label("Copy", systemImage: "doc.on.doc")
                        }
                        ShareLink(item: item.formattedText)
                        Button(role: .destructive) {
                            model.deleteHistoryItem(item)
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
                }
            }
        } header: {
            Text("Recent")
        }
    }

    private func show(_ message: String) {
        toast = message
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.6))
            if toast == message {
                toast = nil
            }
        }
    }
}
