import SwiftUI
import YapCore

struct DictateTabView: View {
    @EnvironmentObject private var model: YapAppModel
    @EnvironmentObject private var sync: YapSyncManager
    @State private var toast: String? = nil
    @State private var isShowingSnippets = false
    /// A touch is on the microphone, and this is waiting to see whether it is a hold.
    @State private var pressTask: Task<Void, Never>?
    /// This touch started a dictation by being held, so letting go finishes it.
    @State private var isHoldDictating = false
    /// When the last hold was let go, so the touch-up that ended it is not read as a tap.
    @State private var holdEndedAt: Date?

    /// How long a touch has to stay down to count as a hold instead of a tap.
    private static let holdThreshold: Duration = .milliseconds(220)
    /// The dictation the Recent Dictations widget was tapped on.
    @State private var openedDictationID: UUID?

    var body: some View {
        NavigationStack {
            List {
                if model.showsReturnToAppHint {
                    returnToAppSection
                }

                dictateSection

                if let banner = model.dictationStatusBanner {
                    bannerSection(banner)
                }

                if isLive {
                    liveSection
                }

                recentSection
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Dictate")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        isShowingSnippets = true
                    } label: {
                        Image(systemName: "text.badge.plus")
                    }
                    .accessibilityLabel("Snippets")
                    .accessibilityIdentifier("dictate_snippets_button")
                }
            }
            .sheet(isPresented: $isShowingSnippets) {
                DictateSnippetsSheet { message in
                    show(message)
                }
                .environmentObject(model)
                .presentationDetents([.medium, .large])
            }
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
            .task {
                // So the caption under the microphone says where a dictation would go now.
                sync.checkComputeIfStale()
            }
            .navigationDestination(item: $openedDictationID) { id in
                if let item = model.history.first(where: { $0.id == id }) {
                    DictationDetailView(item: item)
                }
            }
        }
        // `yap://history`, and `?id=` for one dictation in full. Asked for again when this
        // tab is first drawn: a link that launched Yap got here before the tab did.
        .onChange(of: model.widgetDestination, initial: true) { _, destination in
            guard case .history(let id) = destination else { return }
            model.widgetDestination = nil
            // One that has been deleted since the widget was drawn, or none: the list.
            openedDictationID = id.flatMap { id in
                model.history.contains(where: { $0.id == id }) ? id : nil
            }
        }
    }

    /// True for any dictation in progress, including one Yap Keyboard started by waking the app,
    /// so the main control always offers a way to finish it. Once the audio is with a paired
    /// Mac there is nothing left to finish: the microphone is closed.
    private var isAppDictation: Bool {
        model.isDictating && !sync.isOffloadingDictation
    }

    /// Words are coming in, or the ones that came in are being cleaned up. A finished
    /// dictation is not repeated up here: it is the first row under Recent.
    private var isLive: Bool {
        (isAppDictation || model.isPolishingDictation) && !model.livePartialText.isEmpty
    }

    // MARK: - Opened By Yap Keyboard

    /// Shown only while Yap is on screen because the keyboard woke it. The voice bridge's
    /// own switch and settings are in Settings → Keyboard.
    private var returnToAppSection: some View {
        Section {
            HStack(spacing: 8) {
                Circle()
                    .fill(YapTheme.recording)
                    .frame(width: 8, height: 8)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Listening")
                        .font(.body.weight(.medium))
                    // Finishing from the keyboard tells Yap which field the text is for.
                    Text("Head back to your app and tap Done there")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Listening — head back to your app and tap Done there")
            .accessibilityIdentifier("home_return_to_app")
        }
    }

    // MARK: - Dictate

    private var dictateSection: some View {
        Section {
            VStack(spacing: 10) {
                // A tap starts a hands-free dictation and another tap finishes it. Holding
                // dictates for as long as the finger is down. The button is the tap; the
                // gesture beside it only watches for a hold.
                Button {
                    orbTapped()
                } label: {
                    YapDictateOrb(isListening: isAppDictation)
                }
                .buttonStyle(.plain)
                .simultaneousGesture(holdGesture)
                .accessibilityLabel(isAppDictation ? "Stop Dictation" : "Dictate")
                .accessibilityHint(isAppDictation ? "" : "Tap for hands-free, or touch and hold to dictate while you hold")
                .accessibilityIdentifier("home_dictate_orb")

                VStack(spacing: 4) {
                    // One slot: the prompt while idle, the waveform while listening. They
                    // trade places, so there is no empty band waiting for the waveform.
                    ZStack {
                        if isAppDictation {
                            YapWaveformView(
                                level: model.audioLevel,
                                isActive: true,
                                barCount: 17,
                                tint: YapTheme.textPrimary,
                                maxBarHeight: 22
                            )
                            .transition(.opacity)
                        } else {
                            Text("Tap or Hold to Dictate")
                                .font(.headline)
                                .transition(.opacity)
                        }
                    }
                    .frame(height: 24)

                    HStack(spacing: 6) {
                        if isAppDictation {
                            Circle()
                                .fill(YapTheme.recording)
                                .frame(width: 7, height: 7)
                                .transition(.scale.combined(with: .opacity))
                        } else if model.isPolishingDictation || sync.isOffloadingDictation {
                            ProgressView()
                                .controlSize(.mini)
                                .transition(.opacity)
                        }
                        Text(caption)
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("home_dictate_caption")

                    if sync.isPaired {
                        autoPastePill
                            .padding(.top, 6)
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 10)
            .padding(.bottom, 6)
            .animation(.snappy(duration: 0.2), value: isAppDictation)
            .animation(.snappy(duration: 0.2), value: model.isPolishingDictation)
            .animation(.snappy(duration: 0.2), value: sync.isOffloadingDictation)
            .animation(.snappy(duration: 0.2), value: model.settings.autoPasteToMacEnabled)
            // The control sits straight on the page, like the record area in Voice Memos.
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
        }
    }

    /// The microphone was tapped: start a hands-free dictation, or finish the one running.
    /// The touch-up that ends a hold lands here too, and is the end of that hold, not a tap.
    private func orbTapped() {
        if isHoldDictating {
            endHold()
            return
        }
        if let holdEndedAt, Date().timeIntervalSince(holdEndedAt) < 0.4 {
            return
        }
        YapHaptics.medium()
        model.toggleDictation(source: .app)
    }

    /// Watches the touch on the microphone without taking it from the button. Still down
    /// after `holdThreshold`: a dictation that lasts until the finger lifts. A touch that
    /// wanders off is a scroll that happened to start here, and starts nothing.
    private var holdGesture: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                if hypot(value.translation.width, value.translation.height) > 12, !isHoldDictating {
                    pressTask?.cancel()
                    return
                }
                guard pressTask == nil else { return }
                pressTask = Task { @MainActor in
                    try? await Task.sleep(for: Self.holdThreshold)
                    guard !Task.isCancelled, !model.isDictating else { return }
                    isHoldDictating = true
                    YapHaptics.medium()
                    model.startDictation(source: .app, trigger: .hold)
                }
            }
            .onEnded { _ in
                pressTask?.cancel()
                pressTask = nil
                if isHoldDictating {
                    endHold()
                }
            }
    }

    private func endHold() {
        isHoldDictating = false
        holdEndedAt = Date()
        model.stopDictation()
    }

    /// Whether an Action Button dictation is also pasted on the paired Mac, and a tap to
    /// change it. Only there once a Mac is paired.
    private var autoPastePill: some View {
        let isOn = model.settings.autoPasteToMacEnabled
        let mac = sync.state.macName ?? "Mac"
        return Button {
            YapHaptics.light()
            model.settings.autoPasteToMacEnabled.toggle()
            model.saveSettings()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "desktopcomputer")
                    .imageScale(.small)
                Text(isOn ? "Action Button Auto-Paste → \(mac)" : "Action Button · Copy Only")
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isOn ? "Action Button dictations are pasted on \(mac)" : "Action Button dictations are copied only")
        .accessibilityHint("Double tap to change")
        .accessibilityIdentifier("dictate_auto_paste_pill")
    }

    private var caption: String {
        if isAppDictation { return "Listening" }
        // The audio is with a paired Mac, which transcribes and cleans it up.
        if sync.isOffloadingDictation { return "Processing on your Mac" }
        // The words are in; the formatting models and the polish are at work.
        if model.isPolishingDictation { return "Polishing" }
        return engineCaption
    }

    /// Where a dictation would really be processed right now. With a paired Mac in line
    /// for it, "Auto · Mac Studio"; otherwise the engine on this iPhone, which is Parakeet
    /// only once its model is here.
    private var engineCaption: String {
        if sync.computeRoute.usesMac {
            let badge = sync.computeBadge
            if badge != YapProcessedBy.thisDevice { return badge }
        }
        switch model.effectiveSpeechEngine {
        case .parakeetLocal: return "On device · Parakeet"
        case .appleOnDevice: return "On device · Apple Speech"
        }
    }

    // MARK: - Error Banner

    private func bannerSection(_ banner: String) -> some View {
        Section {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Label(banner, systemImage: "exclamationmark.circle")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button {
                    model.dictationStatusBanner = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Dismiss")
                .accessibilityIdentifier("home_banner_dismiss")
            }
        }
    }

    // MARK: - Live Transcript

    private var liveSection: some View {
        Section {
            Text(model.livePartialText)
                .font(.body)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("home_transcript_text")
            if model.isPolishingDictation {
                // The words are in; the formatting models and the polish are at work.
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Polishing…")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("home_polishing_row")
            }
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
                    NavigationLink {
                        DictationDetailView(item: item)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.formattedText)
                                .font(.body)
                                .lineLimit(4)
                            HStack(spacing: 5) {
                                Image(systemName: item.source.symbolName)
                                    .imageScale(.small)
                                Text(rowCaption(for: item))
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                            }
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 2)
                    }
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
                        .tint(Color(uiColor: .systemGray))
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

    /// "Keyboard · 3:11 PM · 14 words", and the Mac's name after it for a dictation a
    /// paired Mac processed.
    private func rowCaption(for item: YapDictationItem) -> String {
        let time = item.createdAt.formatted(date: .omitted, time: .shortened)
        var caption = "\(item.source.displayLabel) · \(time) · \(item.wordCount) words"
        if let mac = YapProcessedBy.macName(item.processedBy) {
            caption += " · \(mac)"
        }
        return caption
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

/// The snippets, a tap away from the microphone: tap one to copy it, or go on to edit them.
struct DictateSnippetsSheet: View {
    /// Says "Copied" on the tab underneath.
    var onCopied: (String) -> Void

    @EnvironmentObject private var model: YapAppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if model.settings.activeSnippets.isEmpty {
                        Text("No snippets yet.")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(model.settings.activeSnippets) { snippet in
                            Button {
                                model.copyToClipboard(snippet.expansion)
                                YapHaptics.light()
                                onCopied("Copied")
                                dismiss()
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(snippet.label)
                                        .foregroundStyle(YapTheme.textPrimary)
                                    Text("“\(snippet.trigger)”")
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                    Text(snippet.expansion)
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                }
                                .padding(.vertical, 2)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .accessibilityHint("Copies the snippet")
                        }
                    }
                } footer: {
                    Text("Tap a snippet to copy it, or say its phrase while dictating.")
                }

                Section {
                    NavigationLink {
                        SnippetsSettingsView()
                    } label: {
                        YapRowLabel("Edit Snippets", systemImage: "square.and.pencil")
                    }
                    .accessibilityIdentifier("dictate_snippets_edit")
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Snippets")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .tint(YapTheme.control)
        .toggleStyle(YapSwitchStyle())
    }
}

/// One dictation in full: all of its text, selectable, with Copy and Share.
struct DictationDetailView: View {
    let item: YapDictationItem

    @EnvironmentObject private var model: YapAppModel
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false

    private var wasCleaned: Bool {
        !item.rawText.isEmpty && item.rawText != item.formattedText
    }

    var body: some View {
        List {
            Section {
                Text(item.formattedText)
                    .font(.body)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("dictation_detail_text")
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(details)
                    if let processed = YapProcessedBy.detail(item.processedBy) {
                        Label(processed, systemImage: YapProcessedBy.wasOnDevice(item.processedBy) ? "iphone" : "desktopcomputer")
                            .labelStyle(.titleAndIcon)
                            .accessibilityIdentifier("dictation_detail_processed_by")
                    }
                }
            }

            Section {
                Button {
                    model.copyToClipboard(item.formattedText)
                    copied = true
                } label: {
                    Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                }
                .accessibilityIdentifier("dictation_detail_copy")

                ShareLink(item: item.formattedText) {
                    Label("Share", systemImage: "square.and.arrow.up")
                }
            }

            if wasCleaned {
                Section {
                    Text(item.rawText)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } header: {
                    Text("As Spoken")
                } footer: {
                    Text("Fillers and restarts were cleaned up on \(YapProcessedBy.macName(item.processedBy) ?? "this iPhone").")
                }
            }

            Section {
                Button("Delete Dictation", role: .destructive) {
                    model.deleteHistoryItem(item)
                    dismiss()
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Dictation")
        .navigationBarTitleDisplayMode(.inline)
    }

    /// "Keyboard · Today at 3:11 PM · 14 words".
    private var details: String {
        let when = item.createdAt.formatted(date: .abbreviated, time: .shortened)
        return "\(item.source.displayLabel) · \(when) · \(item.wordCount) words"
    }
}

/// The main dictate control: a clear Liquid Glass disc with a plain microphone. While
/// listening the glyph becomes the red stop square iOS uses for recording; the disc itself
/// never takes on a color.
struct YapDictateOrb: View {
    let isListening: Bool
    var diameter: CGFloat = 92

    var body: some View {
        ZStack {
            surface
            if isListening {
                RoundedRectangle(cornerRadius: diameter * 0.075, style: .continuous)
                    .fill(YapTheme.recording)
                    .frame(width: diameter * 0.3, height: diameter * 0.3)
                    .transition(.scale(scale: 0.6).combined(with: .opacity))
            } else {
                Image(systemName: "mic.fill")
                    .font(.system(size: diameter * 0.36, weight: .medium))
                    .foregroundStyle(YapTheme.textPrimary)
                    .transition(.scale(scale: 0.6).combined(with: .opacity))
            }
        }
        .frame(width: diameter, height: diameter)
        .contentShape(Circle())
        .animation(.snappy(duration: 0.2), value: isListening)
    }

    @ViewBuilder
    private var surface: some View {
        if #available(iOS 26.0, *) {
            Circle()
                .fill(Color(uiColor: .tertiarySystemFill))
                .glassEffect(.regular.interactive(), in: .circle)
        } else {
            Circle()
                .fill(.ultraThinMaterial)
                .overlay(Circle().strokeBorder(YapTheme.border.opacity(0.5), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.08), radius: 10, y: 4)
        }
    }
}
