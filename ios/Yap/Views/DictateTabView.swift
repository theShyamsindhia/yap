import SwiftUI
import YapCore

struct DictateTabView: View {
    @EnvironmentObject private var model: YapAppModel
    @State private var isCatchUpExpanded: Bool = true
    @State private var copiedToast: String? = nil

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    brandHeader
                    headerStrip
                    quickCatchUpCard
                    dictateOrbCard

                    if !model.livePartialText.isEmpty || !model.currentFormattedText.isEmpty {
                        outputPreviewCard
                    }

                    recentHistorySection
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 28)
            }
            .background(YapTheme.background.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
            .overlay(alignment: .top) {
                if let toast = copiedToast {
                    Text(toast)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(YapTheme.textPrimary, in: Capsule())
                        .padding(.top, 8)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .animation(.snappy(duration: 0.2), value: copiedToast)
        }
    }

    // MARK: - Editorial Brand Header

    private var brandHeader: some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 10)
                    .fill(YapTheme.accentGradient)
                    .frame(width: 34, height: 34)
                Image(systemName: "waveform")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.white)
            }
            VStack(alignment: .leading, spacing: 0) {
                Text("Yap")
                    .font(.system(.title2, design: .serif, weight: .bold))
                    .foregroundStyle(YapTheme.textPrimary)
                Text("Private voice, locally formatted")
                    .font(.caption2)
                    .foregroundStyle(YapTheme.textSecondary)
            }

            Spacer()

            HStack(spacing: 6) {
                Circle()
                    .fill(YapTheme.success)
                    .frame(width: 7, height: 7)
                Text("On-Device")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(YapTheme.textPrimary)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(YapTheme.surface, in: Capsule())
            .overlay(Capsule().stroke(YapTheme.border, lineWidth: 1))
        }
    }

    // MARK: - Header Status Strip

    @ViewBuilder
    private var headerStrip: some View {
        if let banner = model.dictationStatusBanner {
            HStack(spacing: 8) {
                Image(systemName: "keyboard.badge.ellipsis")
                    .foregroundStyle(YapTheme.accent)
                Text(banner)
                    .font(.caption)
                    .foregroundStyle(YapTheme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button {
                    model.dictationStatusBanner = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(YapTheme.textSecondary)
                }
            }
            .padding(12)
            .background(YapTheme.accentSoft, in: RoundedRectangle(cornerRadius: 12))
        }
    }

    // MARK: - Quick Catch-Up Card (5m / 10m / 15m)

    private var quickCatchUpCard: some View {
        let summary = model.catchUpSummary
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Button {
                    withAnimation(.snappy(duration: 0.22)) {
                        isCatchUpExpanded.toggle()
                    }
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "sparkles")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(YapTheme.accent)
                        Text("Quick Catch-Up")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(YapTheme.textPrimary)
                        Image(systemName: isCatchUpExpanded ? "chevron.up" : "chevron.down")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(YapTheme.textSecondary)
                    }
                }
                .buttonStyle(.plain)

                Spacer(minLength: 4)

                // 5m · 10m · 15m segmented pills
                HStack(spacing: 4) {
                    ForEach(YapCatchUpWindow.allCases) { window in
                        Button {
                            YapHaptics.light()
                            model.setCatchUpWindow(window)
                        } label: {
                            Text(window.shortLabel)
                                .font(.caption.weight(.bold).monospacedDigit())
                                .foregroundStyle(model.selectedCatchUpWindow == window ? .white : YapTheme.textSecondary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(
                                    model.selectedCatchUpWindow == window ? YapTheme.accent : YapTheme.surfaceElevated,
                                    in: Capsule()
                                )
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("home_catchup_\(window.shortLabel)")
                    }
                }
            }

            if isCatchUpExpanded {
                if summary.isPrivacyLocked {
                    HStack(spacing: 10) {
                        Image(systemName: "lock.shield.fill")
                            .font(.title3)
                            .foregroundStyle(YapTheme.warning)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Privacy Lock Active")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(YapTheme.textPrimary)
                            Text("Catch-Up summaries are hidden until unlocked in Ambient or Settings.")
                                .font(.caption)
                                .foregroundStyle(YapTheme.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(YapTheme.surfaceElevated, in: RoundedRectangle(cornerRadius: 12))
                } else if summary.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("No Ambient or Meeting turns captured in the last \(model.selectedCatchUpWindow.displayTitle).")
                            .font(.footnote)
                            .foregroundStyle(YapTheme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)

                        HStack(spacing: 8) {
                            Button {
                                model.seedSampleConversation()
                            } label: {
                                Label("Load Sample", systemImage: "sparkles.rectangle.stack")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 7)
                                    .background(YapTheme.accent, in: Capsule())
                            }
                            .buttonStyle(.plain)

                            Button {
                                model.selectedTab = .ambient
                            } label: {
                                Label("Open Ambient", systemImage: "waveform.and.mic")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(YapTheme.textPrimary)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 7)
                                    .background(YapTheme.surfaceElevated, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(summary.headline)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(YapTheme.accent)
                            Spacer()
                            Text(summary.timeSpanDescription)
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(YapTheme.textSecondary)
                        }

                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(Array(summary.bullets.enumerated()), id: \.offset) { _, bullet in
                                HStack(alignment: .top, spacing: 7) {
                                    Circle()
                                        .fill(YapTheme.accent)
                                        .frame(width: 5, height: 5)
                                        .padding(.top, 6)
                                    Text(bullet)
                                        .font(.subheadline)
                                        .foregroundStyle(YapTheme.textPrimary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }

                        Divider()

                        HStack(spacing: 10) {
                            Button {
                                model.copyToClipboard(summary.shareableText)
                                showToast("Copied \(summary.window.shortLabel) Catch-Up")
                            } label: {
                                Label("Copy", systemImage: "doc.on.doc")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(YapTheme.textPrimary)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(YapTheme.surfaceElevated, in: Capsule())
                            }
                            .buttonStyle(.plain)

                            Button {
                                model.toggleReadAloudCatchUp()
                            } label: {
                                Label(
                                    model.speechService.isSpeakingCatchUp ? "Stop" : "Read Aloud",
                                    systemImage: model.speechService.isSpeakingCatchUp ? "speaker.slash.fill" : "speaker.wave.2.fill"
                                )
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(model.speechService.isSpeakingCatchUp ? .white : YapTheme.textPrimary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(
                                    model.speechService.isSpeakingCatchUp ? YapTheme.accent : YapTheme.surfaceElevated,
                                    in: Capsule()
                                )
                            }
                            .buttonStyle(.plain)

                            Spacer()

                            Button {
                                model.selectedTab = .ambient
                            } label: {
                                HStack(spacing: 3) {
                                    Text("Ambient")
                                    Image(systemName: "arrow.right")
                                }
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(YapTheme.accent)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
        .padding(14)
        .background(YapTheme.surface, in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(YapTheme.border, lineWidth: 1))
    }

    // MARK: - Tactile Dictate Orb Card

    private var dictateOrbCard: some View {
        VStack(spacing: 16) {
            HStack {
                Label(model.settings.speechEngine.shortName, systemImage: "cpu")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(YapTheme.textSecondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(YapTheme.surfaceElevated, in: Capsule())

                Spacer()

                if model.speechService.isRunningOnSimulator {
                    Text("Simulator Live Harness")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(YapTheme.accent)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(YapTheme.accentSoft, in: Capsule())
                }
            }

            Button {
                YapHaptics.medium()
                model.toggleDictation(source: .app)
            } label: {
                ZStack {
                    if model.isDictating {
                        Circle()
                            .fill(YapTheme.accent.opacity(0.18))
                            .frame(width: 148, height: 148)
                    }
                    Circle()
                        .fill(YapTheme.accentGradient)
                        .frame(width: 112, height: 112)
                        .shadow(color: YapTheme.accent.opacity(model.isDictating ? 0.42 : 0.24), radius: 18, y: 8)

                    VStack(spacing: 5) {
                        Image(systemName: model.isDictating ? "stop.fill" : "mic.fill")
                            .font(.system(size: 32, weight: .bold))
                            .foregroundStyle(.white)
                        Text(model.isDictating ? "STOP" : "DICTATE")
                            .font(.caption2.weight(.heavy))
                            .tracking(1.0)
                            .foregroundStyle(.white.opacity(0.92))
                    }
                }
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(model.isDictating ? "Stop Dictation" : "Dictate")
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier("home_dictate_orb")

            VStack(spacing: 8) {
                YapWaveformView(
                    level: model.audioLevel,
                    isActive: model.isDictating,
                    barCount: 15,
                    tint: YapTheme.accent,
                    maxBarHeight: 26
                )

                Text(model.isDictating ? "Listening locally… tap orb to finish" : "Tap to dictate with instant filler & self-repair cleanup")
                    .font(.footnote)
                    .foregroundStyle(YapTheme.textSecondary)
                    .multilineTextAlignment(.center)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity)
        .background(YapTheme.surface, in: RoundedRectangle(cornerRadius: 22))
        .overlay(RoundedRectangle(cornerRadius: 22).stroke(YapTheme.border, lineWidth: 1))
    }

    // MARK: - Live / Formatted Output Preview

    private var outputPreviewCard: some View {
        let isLive = model.isDictating && !model.livePartialText.isEmpty
        let displayedText = isLive ? model.livePartialText : model.currentFormattedText
        let wasCleaned = !isLive && !model.currentRawText.isEmpty && model.currentRawText != model.currentFormattedText

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(isLive ? "Live Transcript" : "Formatted Output")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(YapTheme.accent)

                if wasCleaned {
                    Text("Cleaned locally")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(YapTheme.success)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(YapTheme.success.opacity(0.14), in: Capsule())
                }

                Spacer()

                if !isLive {
                    Button("Clear") {
                        model.clearCurrentOutput()
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(YapTheme.textSecondary)
                }
            }

            Text(displayedText)
                .font(.body)
                .foregroundStyle(YapTheme.textPrimary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)

            if !isLive && !displayedText.isEmpty {
                HStack(spacing: 10) {
                    Button {
                        model.copyToClipboard(displayedText)
                        showToast("Copied to clipboard")
                    } label: {
                        Label("Copy", systemImage: "doc.on.doc")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(YapTheme.accent, in: Capsule())
                    }
                    .buttonStyle(.plain)

                    ShareLink(item: displayedText) {
                        Label("Share", systemImage: "square.and.arrow.up")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(YapTheme.textPrimary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(YapTheme.surfaceElevated, in: Capsule())
                    }

                    Spacer()

                    Text("\(displayedText.split(whereSeparator: { $0.isWhitespace }).count) words")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(YapTheme.textSecondary)
                }
            }
        }
        .padding(14)
        .background(YapTheme.surface, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(YapTheme.accent.opacity(0.35), lineWidth: 1))
    }

    // MARK: - Recent History

    private var recentHistorySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Recent Dictations")
                    .font(.headline)
                    .foregroundStyle(YapTheme.textPrimary)
                Spacer()
                Text("\(model.history.count)")
                    .font(.caption.weight(.bold).monospacedDigit())
                    .foregroundStyle(YapTheme.textSecondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(YapTheme.surfaceElevated, in: Capsule())
            }

            if model.history.isEmpty {
                HStack(spacing: 10) {
                    Image(systemName: "text.bubble")
                        .foregroundStyle(YapTheme.textSecondary)
                    Text("Your recent dictations from the app and Yap Keyboard will appear here.")
                        .font(.footnote)
                        .foregroundStyle(YapTheme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(YapTheme.surface, in: RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(YapTheme.border, lineWidth: 1))
            } else {
                ForEach(model.history.prefix(8)) { item in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(item.formattedText)
                            .font(.subheadline)
                            .foregroundStyle(YapTheme.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)

                        HStack(spacing: 8) {
                            Text(item.createdAt, style: .time)
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(YapTheme.textSecondary)
                            Text("·")
                                .foregroundStyle(YapTheme.textSecondary)
                            Text("\(item.wordCount) words")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(YapTheme.textSecondary)
                            Text("·")
                                .foregroundStyle(YapTheme.textSecondary)
                            Text(item.source == .keyboard ? "Keyboard" : item.engineUsed.shortName)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(YapTheme.accent)

                            Spacer()

                            Button {
                                model.copyToClipboard(item.formattedText)
                                showToast("Copied")
                            } label: {
                                Image(systemName: "doc.on.doc")
                                    .font(.caption)
                                    .foregroundStyle(YapTheme.textSecondary)
                            }
                            .buttonStyle(.plain)

                            Button {
                                model.deleteHistoryItem(item)
                            } label: {
                                Image(systemName: "trash")
                                    .font(.caption)
                                    .foregroundStyle(YapTheme.textSecondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(12)
                    .background(YapTheme.surface, in: RoundedRectangle(cornerRadius: 14))
                    .overlay(RoundedRectangle(cornerRadius: 14).stroke(YapTheme.border, lineWidth: 1))
                }
            }
        }
    }

    private func showToast(_ message: String) {
        copiedToast = message
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.8))
            if copiedToast == message {
                copiedToast = nil
            }
        }
    }
}
