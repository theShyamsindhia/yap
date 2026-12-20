import SwiftUI
import YapCore

/// The one row Settings shows for speech models: which tier is in use and how much room it
/// takes, "Smart · 498 MB". Everything else is a push away, in `SpeechModelsView`.
struct SpeechModelsRow: View {
    @EnvironmentObject private var model: YapAppModel
    @ObservedObject var storage: YapModelStorageManager

    var body: some View {
        NavigationLink {
            SpeechModelsView(storage: storage)
        } label: {
            LabeledContent {
                Text(summary)
                    .monospacedDigit()
            } label: {
                YapRowLabel("Speech Models", systemImage: "cpu")
            }
        }
        .accessibilityIdentifier("settings_speech_models")
        .task {
            await storage.refresh()
        }
    }

    private var summary: String {
        if let installing = storage.installingTier {
            return "Downloading \(installing.displayName)…"
        }
        guard storage.reading.hasMeasured else {
            return model.settings.modelTier.displayName
        }
        let tier = model.activeModelTier
        guard tier != .core else { return "\(tier.displayName) · Built In" }
        return "\(tier.displayName) · \(YapByteSize.format(storage.installedBytes(for: tier)))"
    }
}

/// Settings → Speech Models: how much room the models take, the three tiers, and what can
/// be removed again.
///
/// The checkmark is on the tier dictation is really running on. Choosing a tier that is not
/// on this iPhone yet starts its download right there on its row, and the checkmark only
/// moves once that has finished.
struct SpeechModelsView: View {
    @EnvironmentObject private var model: YapAppModel
    @EnvironmentObject private var sync: YapSyncManager
    @ObservedObject var storage: YapModelStorageManager
    /// Off when this screen was reached from Compute, which is where the link would lead.
    var showsComputeLink = true

    @State private var confirmingRemoval: YapModelRemoval?

    private var activeTier: YapModelTier {
        model.activeModelTier
    }

    var body: some View {
        Form {
            Section {
                storageRow
            }

            Section {
                ForEach(YapModelTier.allCases) { tier in
                    tierRow(tier)
                }
            } header: {
                Text("Tier")
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    if let notice = storage.notice {
                        Text(notice)
                            .foregroundStyle(YapTheme.danger)
                            .accessibilityIdentifier("model_storage_notice")
                    }
                    Text("Models run on this iPhone only. Dictation keeps using the tier with the checkmark until another one has finished downloading.")
                }
            }

            if showsComputeLink {
                Section {
                    NavigationLink {
                        ComputeSettingsView()
                    } label: {
                        LabeledContent {
                            Text(sync.computeBadge)
                        } label: {
                            YapRowLabel("Compute", systemImage: "bolt")
                        }
                    }
                    .accessibilityIdentifier("speech_models_compute")
                } footer: {
                    Text("A paired Mac can transcribe and clean up dictations with its own models. These are the ones this iPhone uses when it does the work itself.")
                }
            }

            neuralPipelineSection

            if storage.activity == .trimming {
                Section {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("Removing model files…")
                            .foregroundStyle(.secondary)
                    }
                }
            } else if storage.reading.hasMeasured, storage.installingTier == nil, !storage.removals.isEmpty {
                Section {
                    ForEach(storage.removals) { removal in
                        removalButton(removal)
                    }
                } header: {
                    Text("Downloaded")
                } footer: {
                    Text("Only downloaded model files are removed. Your dictations, vocabulary, snippets and Ambient turns stay.")
                }
            }
        }
        .navigationTitle("Speech Models")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await storage.refresh()
        }
    }

    // MARK: - On-Device Neural Pipeline

    /// Every engine that works on a dictation or a turn after speech recognition, and
    /// whether it is in this build and switched on. These ship inside Yap: nothing to
    /// download, nothing to remove.
    private var neuralPipelineSection: some View {
        Section {
            ForEach(YapNeuralPipeline.engineStatuses(settings: model.settings)) { engine in
                neuralRow(engine)
            }
        } header: {
            Text("On-Device Neural Pipeline")
        } footer: {
            Text("These run after speech recognition, on this iPhone. Switch Neural Formatting and AI Dictation Polish on or off in Settings → Dictation.")
        }
    }

    private func neuralRow(_ engine: YapNeuralEngineStatus) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(engine.title)
                    .font(.body.weight(.medium))
                    .foregroundStyle(YapTheme.textPrimary)
                if let modelName = engine.modelName {
                    Text(modelName)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
                }
            }
            Text(engine.summary)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 5) {
                Circle()
                    .fill(neuralDotColor(engine.state))
                    .frame(width: 6, height: 6)
                    .accessibilityHidden(true)
                Text(engine.detail)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("neural_engine_\(engine.id)")
    }

    /// Gray dots: filled when the engine is running, faint when it is off or missing.
    private func neuralDotColor(_ state: YapNeuralEngineStatus.State) -> Color {
        switch state {
        case .active: return Color(uiColor: .label)
        case .off: return Color(uiColor: .systemGray3)
        case .unavailable: return Color(uiColor: .systemGray4)
        }
    }

    // MARK: - Storage Bar

    private var storageRow: some View {
        let bar = storage.bar
        return VStack(alignment: .leading, spacing: 10) {
            YapStorageBarView(bar: bar)
                .frame(height: 10)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Storage")
                .accessibilityValue(barSummary(bar))

            // One row when it fits; stacked at larger text sizes.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 14) {
                    legendItems(bar)
                }
                VStack(alignment: .leading, spacing: 4) {
                    legendItems(bar)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)

            Text(storage.reading.hasMeasured ? storage.recommendation.caption : "Measuring this iPhone…")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("model_storage_recommendation")
        }
        .padding(.vertical, 4)
        .accessibilityIdentifier("model_storage_bar")
    }

    private func barSummary(_ bar: YapStorageBar) -> String {
        "\(YapByteSize.format(bar.bytes(for: .models))) of Yap models, \(YapByteSize.format(bar.bytes(for: .other))) other, \(YapByteSize.format(storage.reading.freeBytes)) free"
    }

    /// Every color in the bar is named here, the large gray part included.
    @ViewBuilder
    private func legendItems(_ bar: YapStorageBar) -> some View {
        legend(.models, "Yap Models", bar.bytes(for: .models))
        if bar.bytes(for: .pending) > 0 {
            legend(.pending, "Downloading", bar.bytes(for: .pending))
        }
        legend(.other, "Other", bar.bytes(for: .other))
        legend(.free, "Free", bar.bytes(for: .free) + bar.bytes(for: .pending))
    }

    private func legend(_ kind: YapStorageBar.Kind, _ title: String, _ bytes: Int64) -> some View {
        HStack(spacing: 5) {
            Circle()
                .fill(YapStorageBarView.color(for: kind))
                .overlay(Circle().strokeBorder(YapTheme.border, lineWidth: 0.5))
                .frame(width: 7, height: 7)
            Text("\(title) \(YapByteSize.format(bytes))")
                .lineLimit(1)
                .fixedSize()
        }
    }

    // MARK: - Tier Rows

    @ViewBuilder
    private func tierRow(_ tier: YapModelTier) -> some View {
        let isActive = storage.reading.hasMeasured ? tier == activeTier : tier == .core
        let isInstalled = tier == .core || (storage.reading.hasMeasured && storage.plan(for: tier).isInstalled)

        if isInstalled, !isActive {
            // On this iPhone already: tapping the row switches to it.
            Button {
                YapHaptics.light()
                model.selectModelTier(tier)
            } label: {
                tierLabel(tier, isActive: false)
            }
            .disabled(storage.isBusy)
            .accessibilityIdentifier("model_tier_\(tier.rawValue)")
        } else {
            tierLabel(tier, isActive: isActive)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("model_tier_\(tier.rawValue)")
        }
    }

    private func tierLabel(_ tier: YapModelTier, isActive: Bool) -> some View {
        let isRecommended = storage.reading.hasMeasured && storage.recommendation.tier == tier
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(tier.displayName)
                            .font(.body.weight(.medium))
                            .foregroundStyle(YapTheme.textPrimary)
                            .accessibilityLabel(isActive ? "\(tier.displayName), in use" : tier.displayName)
                        if isRecommended {
                            Text("Recommended")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
                        }
                    }
                    Text(tier.summary)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let status = status(for: tier) {
                        Text(status)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
                Spacer(minLength: 8)
                // The one orange mark on the page: the tier that is in use.
                Image(systemName: "checkmark")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(YapTheme.accent)
                    .opacity(isActive ? 1 : 0)
                    .padding(.top, 2)
                    .accessibilityHidden(true)
            }

            tierAction(tier)
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
    }

    /// "Installed · 493 MB" for what is on disk; nothing for a tier whose row carries a
    /// Download button or a progress bar that says it already.
    private func status(for tier: YapModelTier) -> String? {
        guard tier != .core else { return "Built in · No download" }
        guard storage.reading.hasMeasured else { return tier.sizeLabel }
        guard storage.plan(for: tier).isInstalled else { return nil }
        return "Installed · \(YapByteSize.format(storage.installedBytes(for: tier)))"
    }

    /// Download, or its progress with Cancel, right on the row it belongs to.
    @ViewBuilder
    private func tierAction(_ tier: YapModelTier) -> some View {
        if case .installing(let installing, let progress, let message) = storage.activity, installing == tier {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    ProgressView(value: progress)
                    Text("\(Int((progress * 100).rounded()))% · \(message)")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .lineLimit(1)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("model_install_progress")

                Button("Cancel") {
                    storage.cancelInstall()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityIdentifier("model_install_cancel")
            }
        } else if tier != .core, storage.reading.hasMeasured, !storage.plan(for: tier).isInstalled {
            Button {
                download(tier)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.down.circle")
                    Text("Download · \(downloadSize(tier))")
                        .monospacedDigit()
                }
                .fixedSize()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(storage.isBusy)
            .accessibilityIdentifier("model_download_\(tier.rawValue)")
        }
    }

    private func downloadSize(_ tier: YapModelTier) -> String {
        "~\(YapByteSize.format(storage.plan(for: tier).downloadBytes))"
    }

    /// Downloads `tier`, and switches to it once everything it needs is on this iPhone.
    private func download(_ tier: YapModelTier) {
        YapHaptics.light()
        Task {
            await storage.install(tier)
            if storage.plan(for: tier).isInstalled {
                model.selectModelTier(tier)
                YapHaptics.success()
            }
        }
    }

    // MARK: - Removing Downloads

    private func removalButton(_ removal: YapModelRemoval) -> some View {
        Button(role: .destructive) {
            confirmingRemoval = removal
        } label: {
            Text(removal.title(installedBytes: storage.reading.componentBytes))
                .monospacedDigit()
        }
        .disabled(storage.isBusy)
        .accessibilityIdentifier("model_remove_\(removal.rawValue)")
        // Attached to the button itself, so the dialog comes out of what was tapped.
        .confirmationDialog(
            "Remove \(removal.name)?",
            isPresented: Binding(
                get: { confirmingRemoval == removal },
                set: { if !$0, confirmingRemoval == removal { confirmingRemoval = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Remove", role: .destructive) {
                remove(removal)
            }
        } message: {
            Text(removalMessage(removal))
        }
    }

    private func removalMessage(_ removal: YapModelRemoval) -> String {
        switch removal {
        case .studioExtras:
            return "Speaker separation and voice detection are removed. Dictation keeps using Parakeet. You can download them again at any time."
        case .parakeet:
            return "Dictation goes back to Apple's on-device speech. You can download Parakeet again at any time."
        }
    }

    private func remove(_ removal: YapModelRemoval) {
        Task {
            await storage.remove(removal)
            // The tier that was chosen may need what was just removed.
            let highest = removal.tierAfterRemoval
            if model.settings.modelTier > highest {
                model.selectModelTier(highest)
            }
        }
    }
}

/// A thin segmented bar in the style of iPhone Storage, in grays.
struct YapStorageBarView: View {
    let bar: YapStorageBar

    static func color(for kind: YapStorageBar.Kind) -> Color {
        switch kind {
        case .models: return Color(uiColor: .label)
        case .pending: return Color(uiColor: .label).opacity(0.38)
        case .other: return Color(uiColor: .systemGray3)
        case .free: return Color(uiColor: .systemGray5)
        }
    }

    var body: some View {
        GeometryReader { proxy in
            let segments = bar.visibleSegments
            let gap: CGFloat = 2
            let usable = max(0, proxy.size.width - gap * CGFloat(max(0, segments.count - 1)))
            let shown = segments.reduce(0) { $0 + $1.fraction }
            HStack(spacing: gap) {
                ForEach(segments) { segment in
                    Rectangle()
                        .fill(Self.color(for: segment.kind))
                        .frame(width: shown > 0 ? usable * CGFloat(segment.fraction / shown) : 0)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .leading)
            .clipShape(Capsule())
        }
    }
}
