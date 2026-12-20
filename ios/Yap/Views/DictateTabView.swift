import SwiftUI
import YapCore

struct DictateTabView: View {
    @EnvironmentObject private var model: YapAppModel
    @EnvironmentObject private var sync: YapSyncManager
    @State private var toast: String? = nil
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

    /// Words are coming in. A finished dictation is not repeated up here: it is the first
    /// row under Recent.
    private var isLive: Bool {
        isAppDictation && !model.livePartialText.isEmpty
    }

    // MARK: - Opened By Yap Keyboard

    /// Shown only while Yap is on screen because the keyboard woke it. The voice bridge's
    /// own switch and settings are on the Keyboard tab.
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
                Button {
                    YapHaptics.medium()
                    model.toggleDictation(source: .app)
                } label: {
                    YapDictateOrb(isListening: isAppDictation)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isAppDictation ? "Stop Dictation" : "Dictate")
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
                            Text("Tap to Dictate")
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
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 10)
            .padding(.bottom, 6)
            .animation(.snappy(duration: 0.2), value: isAppDictation)
            .animation(.snappy(duration: 0.2), value: model.isPolishingDictation)
            .animation(.snappy(duration: 0.2), value: sync.isOffloadingDictation)
            // The control sits straight on the page, like the record area in Voice Memos.
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
        }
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
        case .parakeetLocal: return "Parakeet · On device"
        case .appleOnDevice: return "Apple Speech · On device"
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
