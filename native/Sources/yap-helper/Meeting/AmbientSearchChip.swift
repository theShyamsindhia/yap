import AppKit
import SwiftUI

struct AmbientSearchSettings: View {
    @ObservedObject var store: AppStore
    @State private var downloading = false
    @State private var failed = false
    @State private var installed = AmbientSearchModel.installed

    private var owner: String? {
        guard #available(macOS 15, *) else { return nil }
        return LylaSpeaker.available(in: store.speakerProfiles).first(where: \.isSelfProfile)?.id
    }

    var body: some View {
        Toggle(isOn: Binding(get: { store.config.ambientLiveSearch }, set: { enabled in
            store.updateConfig { $0.ambientLiveSearch = enabled }
        })) {
            Text("Live search · Beta")
            Text("Shows a quiet, expandable chip for English speech. Searches your Mac’s dictionaries and a small offline reference.")
        }
        .disabled(!installed && !store.config.ambientLiveSearch)
        if !installed || store.ambientSearchStatus.hasPrefix("Model unavailable") {
            LabeledContent {
                Button(downloading ? "Downloading…" : "Download model") {
                    downloading = true
                    failed = false
                    Task {
                        do {
                            try await AmbientSearchModel.install()
                            installed = AmbientSearchModel.installed
                            if store.config.ambientLiveSearch { store.onReloadAmbientSearch?() }
                        } catch { failed = true }
                        downloading = false
                    }
                }
                .disabled(downloading)
            } label: {
                Text("Local speech model · 214 MB")
                Text(failed ? "Download failed. Check your connection and try again." : "One-time Parakeet download from Hugging Face. Audio stays on this Mac.")
            }
        }
        if store.config.ambientLiveSearch && installed {
            Toggle(isOn: Binding(get: { !store.config.ambientSearchOwnerID.isEmpty }, set: { enabled in
                store.updateConfig { $0.ambientSearchOwnerID = enabled ? (owner ?? "") : "" }
            })) {
                Text("Only my voice · Include saved conversations")
                Text("Requires your Voice ID and macOS 15. Also searches recent pinned Ambient recordings and bookmarked turns outside the vault. Open a match to read it in Yap.")
            }
            .disabled(owner == nil && store.config.ambientSearchOwnerID.isEmpty)
            Toggle(isOn: Binding(get: { store.config.ambientLocalAnswers }, set: { enabled in
                store.updateConfig { $0.ambientLocalAnswers = enabled }
            })) {
                Text("On-device answers")
                Text("Uses your downloaded language model for short English questions and topics. Answers can be wrong. Uses more memory and battery.")
            }
            Toggle(isOn: Binding(get: { store.config.ambientWebSearch }, set: { enabled in
                store.updateConfig { $0.ambientWebSearch = enabled }
            })) {
                Text("Web search")
                Text("Review the query in the chip. Only clicking Search sends the displayed words to your search engine through your browser.")
            }
            if store.config.ambientWebSearch {
                Picker("Search engine", selection: Binding(get: { store.config.ambientWebEngine }, set: { engine in
                    store.updateConfig { $0.ambientWebEngine = engine }
                })) {
                    ForEach(AmbientWebEngine.allCases, id: \.self) { Text($0.name).tag($0) }
                }
            }
            let mismatch = !store.config.ambientSearchOwnerID.isEmpty && owner != store.config.ambientSearchOwnerID
            let paused = !store.ambientSnapshot.isActivelyListening || store.ambientSnapshot.isDeferredByThermalOrBattery
            Text(mismatch ? "Paused. Reconnect your Voice ID or turn off Only my voice."
                 : paused ? "Paused until Ambient can process speech." : store.ambientSearchStatus)
                .font(.callout).foregroundStyle(.secondary)
        }
    }
}

struct AmbientSearchCard: View {
    let hit: AmbientSearchHit
    let expanded: Bool
    var toggle: () -> Void
    var close: () -> Void
    var open: () -> Void
    var answer: AmbientLocalAnswer.State = .idle
    var search: () -> Void = {}

    private var source: String {
        if case .answer = answer { return "On-device AI · May be inaccurate" }
        return hit.source
    }

    private var summary: String {
        switch answer {
        case .answer(let text): return text
        case .thinking: return hit.detail.isEmpty ? "Thinking on this Mac…" : hit.detail
        case .unavailable, .idle:
            if !hit.detail.isEmpty { return hit.detail }
            return hit.prompt?.engine == nil ? "No local answer available." : "Expand to review the web search."
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .top, spacing: 6) {
                Button(action: toggle) {
                    HStack(spacing: 10) {
                        Image(systemName: hit.bookmark == nil ? "text.magnifyingglass" : "bookmark.fill")
                            .foregroundStyle(Palette.accent).font(.system(size: 16))
                        VStack(alignment: .leading, spacing: 3) {
                            Text(verbatim: source).font(.caption).foregroundStyle(.secondary)
                            Text(verbatim: hit.title).font(.system(size: 13, weight: .semibold))
                                .lineLimit(expanded ? nil : 2).fixedSize(horizontal: false, vertical: true)
                            if !expanded && hit.bookmark == nil {
                                Text(verbatim: summary).font(.callout).lineLimit(2).foregroundStyle(.secondary)
                            }
                        }
                        Spacer(minLength: 0)
                        Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.caption)
                    }
                    .multilineTextAlignment(.leading).contentShape(Rectangle())
                }
                .accessibilityHint(expanded ? "Collapse result" : "Expand result")
                Button(action: close) {
                    Image(systemName: "xmark").frame(width: 20, height: 20).contentShape(Rectangle())
                }.accessibilityLabel("Dismiss live search result")
            }
            if expanded {
                Divider()
                if !hit.detail.isEmpty {
                    Text(verbatim: hit.detail).font(.callout).fixedSize(horizontal: false, vertical: true)
                }
                if let prompt = hit.prompt, prompt.text != hit.title {
                    Divider()
                    Text(verbatim: prompt.text).font(.callout.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                }
                switch answer {
                case .thinking: Text("Thinking on this Mac…").foregroundStyle(.secondary)
                case .answer(let text):
                    Text(verbatim: text).font(.callout).fixedSize(horizontal: false, vertical: true)
                case .unavailable where hit.detail.isEmpty:
                    Text("No local answer available.").foregroundStyle(.secondary)
                default: EmptyView()
                }
                if hit.bookmark == nil, let engine = hit.prompt?.engine {
                    Button(action: search) {
                        Label("Search with \(engine.name)", systemImage: "arrow.up.right")
                    }
                    .accessibilityHint("Opens this search in your browser")
                    .foregroundStyle(Palette.accent)
                }
                if hit.bookmark != nil {
                    Button(action: open) { Label("Open saved moment", systemImage: "arrow.up.right") }
                        .foregroundStyle(Palette.accent)
                }
            }
        }
        .buttonStyle(.plain)
        .padding(14).frame(width: 348, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(.primary.opacity(0.1)))
    }
}

/// A separate non-activating panel never replaces the dictation HUD or posts
/// a notification. Expansion holds a reference in place until closed or revoked.
final class AmbientSearchChip {
    var onOpen: ((AmbientSearchHit.Bookmark) -> Void)?
    var onSearch: ((AmbientSearchPrompt) -> Void)?
    private let answer = AmbientLocalAnswer()
    var onDismiss: (() -> Void)?
    var canExpand: ((AmbientSearchHit) -> Bool)?
    private var panel: NSPanel?
    private(set) var expanded = false
    private var latest: AmbientSearchHit?
    private(set) var current: AmbientSearchHit?

    func update(_ hit: AmbientSearchHit?) {
        latest = hit
        guard hit != current else { return }
        if expanded && current?.bookmark == nil { return }
        expanded = false
        present(hit)
    }

    private func present(_ hit: AmbientSearchHit?) {
        current = hit
        answer.request(hit?.prompt, allowed: { [weak self] in
            guard let self, let hit, self.current == hit else { return false }
            return self.canExpand?(hit) == true
        }, refresh: { [weak self] in
            guard let self else { return }
            if self.answer.state == .unavailable, self.current?.detail.isEmpty == true,
               self.current?.prompt?.engine == nil, !self.expanded {
                // Keep the failed question as current to avoid retrying every audio block.
                self.panel?.orderOut(nil)
            } else {
                self.draw()
            }
        })
        draw()
    }

    func hide() {
        answer.cancel()
        latest = nil
        current = nil
        expanded = false
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
    }

    private func draw() {
        guard let hit = current, let screen = NSScreen.main else { hide(); return }
        let card = AmbientSearchCard(hit: hit, expanded: expanded, toggle: { [weak self] in
            guard let self, self.current == hit, self.canExpand?(hit) == true else { self?.hide(); return }
            self.expanded.toggle()
            if !self.expanded && self.current != self.latest { self.present(self.latest); return }
            self.draw()
        }, close: { [weak self] in self?.onDismiss?() }, open: { [weak self] in
            guard let self, self.current == hit, self.expanded, let target = hit.bookmark else { return }
            self.onOpen?(target)
        }, answer: answer.state, search: { [weak self] in
            guard let self, self.current == hit, self.expanded, hit.bookmark == nil,
                  let prompt = hit.prompt, prompt.engine != nil else { return }
            self.onSearch?(prompt)
        })
        let host = FirstClickHostingView(rootView: card)
        let size = host.fittingSize
        let frame = screen.visibleFrame
        let window = panel ?? NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                      backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = false
        window.backgroundColor = .clear
        window.isOpaque = false
        window.sharingType = .none
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        window.contentView = host
        window.setFrame(NSRect(x: frame.maxX - size.width - 18, y: frame.minY + 18,
                               width: size.width, height: size.height), display: true)
        window.orderFrontRegardless()
        panel = window
    }
}
