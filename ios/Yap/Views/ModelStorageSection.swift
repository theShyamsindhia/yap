import SwiftUI
import YapCore

/// Settings → Model Storage & Tiers. The iPhone counterpart of the Mac's section of the
/// same name: a storage bar, a recommendation for this device, three tiers to choose from,
/// and Install / Upgrade / Trim for the chosen one.
struct ModelStorageSection: View {
    @EnvironmentObject private var model: YapAppModel
    @ObservedObject var storage: YapModelStorageManager

    @State private var trimTarget: YapModelTier?

    private var selected: YapModelTier {
        model.settings.modelTier
    }

    var body: some View {
        Section {
            storageRow

            ForEach(YapModelTier.allCases) { tier in
                tierRow(tier)
            }

            actionRows
        } header: {
            Text("Model Storage & Tiers")
        } footer: {
            Text("Models run on this iPhone only. Until a tier has finished downloading, dictation uses Apple's on-device speech. Trimming removes downloaded model files and nothing else: your dictations, vocabulary, snippets and Ambient turns stay.")
        }
        .task {
            await storage.refresh()
        }
        .confirmationDialog(
            trimTitle,
            isPresented: Binding(
                get: { trimTarget != nil },
                set: { if !$0 { trimTarget = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Remove Model Files", role: .destructive) {
                guard let target = trimTarget else { return }
                Task {
                    await storage.trim(to: target)
                }
            }
        } message: {
            Text("Only downloaded model files are removed. You can download them again at any time.")
        }
    }

    private var trimTitle: String {
        guard let target = trimTarget else { return "" }
        let bytes = YapByteSize.format(storage.plan(for: target).reclaimableBytes)
        return "Reclaim \(bytes)?"
    }

    // MARK: - Storage Bar

    private var storageRow: some View {
        let bar = storage.bar(selected: selected)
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
        "\(YapByteSize.format(bar.bytes(for: .models))) of Yap models, \(YapByteSize.format(storage.reading.freeBytes)) free"
    }

    @ViewBuilder
    private func legendItems(_ bar: YapStorageBar) -> some View {
        legend(.models, "Models", bar.bytes(for: .models))
        if bar.bytes(for: .pending) > 0 {
            legend(.pending, "To Download", bar.bytes(for: .pending))
        }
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

    private func tierRow(_ tier: YapModelTier) -> some View {
        let isSelected = tier == selected
        let isRecommended = storage.reading.hasMeasured && storage.recommendation.tier == tier
        return Button {
            guard !isSelected else { return }
            YapHaptics.light()
            model.selectModelTier(tier)
        } label: {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(tier.displayName)
                            .font(.body.weight(.medium))
                            .foregroundStyle(YapTheme.textPrimary)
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
                    Text(status(for: tier))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Spacer(minLength: 8)
                // The one orange mark on the page: which tier is in use.
                Image(systemName: "checkmark")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(YapTheme.accent)
                    .opacity(isSelected ? 1 : 0)
                    .padding(.top, 2)
            }
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(storage.isBusy)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isSelected, .isButton] : .isButton)
        .accessibilityIdentifier("model_tier_\(tier.rawValue)")
    }

    private func status(for tier: YapModelTier) -> String {
        guard tier != .core else { return "Built in · no download" }
        guard storage.reading.hasMeasured else { return tier.sizeLabel }
        let plan = storage.plan(for: tier)
        if plan.isInstalled {
            let bytes = tier.components.reduce(Int64(0)) { $0 + (storage.reading.componentBytes[$1] ?? 0) }
            return "Installed · \(YapByteSize.format(bytes))"
        }
        if plan.downloadBytes < tier.approxBytes {
            return "\(tier.sizeLabel) · \(YapByteSize.format(plan.downloadBytes)) to go"
        }
        return tier.sizeLabel
    }

    // MARK: - Install / Upgrade / Trim

    @ViewBuilder
    private var actionRows: some View {
        let plan = storage.plan(for: selected)

        switch storage.activity {
        case .installing(let tier, let progress, let message):
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Installing \(tier.displayName)")
                        .font(.body.weight(.medium))
                    Spacer()
                    Text("\(Int((progress * 100).rounded()))%")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                ProgressView(value: progress)
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("model_install_progress")

            Button(role: .cancel) {
                storage.cancelInstall()
            } label: {
                Label("Cancel Download", systemImage: "xmark.circle")
            }
            .accessibilityIdentifier("model_install_cancel")

        case .trimming:
            HStack(spacing: 10) {
                ProgressView()
                Text("Removing model files…")
                    .foregroundStyle(.secondary)
            }

        case .idle:
            if storage.reading.hasMeasured, !plan.isInstalled {
                Button {
                    Task {
                        await storage.install(selected)
                    }
                } label: {
                    LabeledContent {
                        Text(YapByteSize.format(plan.downloadBytes))
                    } label: {
                        Label(installTitle, systemImage: "arrow.down.circle")
                    }
                }
                .accessibilityIdentifier("model_install_button")
            }

            if storage.reading.hasMeasured, plan.reclaimableBytes > 0 {
                Button {
                    trimTarget = selected
                } label: {
                    LabeledContent {
                        Text("Reclaim \(YapByteSize.format(plan.reclaimableBytes))")
                    } label: {
                        Label(trimTitleLabel, systemImage: "arrow.down.right.and.arrow.up.left")
                    }
                }
                .accessibilityIdentifier("model_trim_button")
            }

            if let notice = storage.notice {
                Label {
                    Text(notice)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "exclamationmark.circle")
                        .foregroundStyle(.secondary)
                }
                .accessibilityIdentifier("model_storage_notice")
            }
        }
    }

    /// "Install Smart" from nothing; "Upgrade to Studio" when a lower tier is already there.
    private var installTitle: String {
        storage.installedTier > .core && selected > storage.installedTier
            ? "Upgrade to \(selected.displayName)"
            : "Install \(selected.displayName)"
    }

    private var trimTitleLabel: String {
        selected == .core ? "Remove Downloaded Models" : "Trim to \(selected.displayName)"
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
