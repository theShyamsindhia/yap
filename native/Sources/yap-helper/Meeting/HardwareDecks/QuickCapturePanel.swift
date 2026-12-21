import AVFoundation
import AppKit
import SwiftUI

// MARK: - Quick Capture (floating panel: camera, screen region, a pocket for dropped files)

private final class QuickCaptureFloatingPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Owns the floating Quick Capture panel. The camera runs only while the panel is open.
final class QuickCaptureController {
    static let panelSize = NSSize(width: 484, height: 676)
    /// ⌥⌘C, while a Yap window is in front. It is not registered system-wide: Finder uses the
    /// same keys for Copy as Pathname.
    static let shortcutDisplay = "⌥⌘C"

    let camera: QuickCaptureCamera
    private var panel: QuickCaptureFloatingPanel?
    private var keyMonitor: Any?
    private var hasPositioned = false

    init(camera: QuickCaptureCamera = QuickCaptureCamera()) { self.camera = camera }

    var isVisible: Bool { panel?.isVisible ?? false }

    func toggle(store: AppStore) {
        if isVisible { hide() } else { show(store: store) }
    }

    func show(store: AppStore) {
        let panel = ensurePanel(store: store)
        if !hasPositioned {
            position(panel)
            hasPositioned = true
        }
        panel.makeKeyAndOrderFront(nil)
        installKeyMonitor()
        camera.start()
    }

    func hide() {
        removeKeyMonitor()
        panel?.orderOut(nil)
        camera.stop()
        AttachmentQuickLook.shared.close()
    }

    /// Steps out of the picture while a screen region is being chosen, then comes back.
    func stepAside() { panel?.orderOut(nil) }

    func comeBack() {
        guard let panel, keyMonitor != nil else { return }
        panel.orderFrontRegardless()
    }

    private func ensurePanel(store: AppStore) -> QuickCaptureFloatingPanel {
        if let panel { return panel }
        let root = QuickCapturePanelView(
            store: store, attachments: store.attachments, camera: camera,
            onClose: { [weak self] in self?.hide() },
            onGrabScreen: { [weak self] in
                store.grabScreenRegion(
                    willGrab: { self?.stepAside() }, didGrab: { self?.comeBack() })
            })
        let host = FirstClickHostingView(rootView: root)
        let panel = QuickCaptureFloatingPanel(
            contentRect: NSRect(origin: .zero, size: Self.panelSize),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.contentView = host
        self.panel = panel
        return panel
    }

    private func position(_ panel: NSPanel) {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return }
        let size = Self.panelSize
        let height = min(size.height, visible.height - 24)
        let x = visible.maxX - size.width - 28
        let y = max(visible.minY + 12, visible.maxY - height - 44)
        panel.setFrame(NSRect(x: round(x), y: round(y), width: size.width, height: height), display: true)
    }

    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let panel = self.panel, event.window === panel else { return event }
            if event.keyCode == 53 {  // Escape
                self.hide()
                return nil
            }
            return event
        }
    }

    private func removeKeyMonitor() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }
}

extension AppStore {
    /// Whether ⌥⌘C may open Quick Capture: not when one of Yap's own shortcuts already uses it.
    var quickCaptureShortcutIsFree: Bool {
        QuickCaptureShortcut.isFree(
            among: config.hotkeys + [
                config.meetingHotkey, config.readClipboardHotkey, config.meetingBookmarkHotkey,
                config.meetingNoteHotkey, config.speakImageHotkey, config.recapHotkey,
            ].compactMap { $0 })
    }
}

enum QuickCaptureShortcut {
    static let spec = "option+command+c"

    /// Whether none of `configured` (Yap's own hotkeys, as they are kept in the config) is the
    /// same keys as ⌥⌘C.
    static func isFree(among configured: [String]) -> Bool {
        !configured.contains { HotkeySpec.same($0, spec) }
    }
}

/// An invisible button that carries ⌥⌘C for whichever view it is placed in, when it is free.
struct QuickCaptureShortcutButton: View {
    let store: AppStore

    var body: some View {
        if store.quickCaptureShortcutIsFree {
            Button("Quick Capture") { store.onToggleQuickCapture?() }
                .keyboardShortcut("c", modifiers: [.option, .command])
                .opacity(0)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
        }
    }
}

// MARK: - The panel

/// The floating capture deck: where it attaches, the camera with its selector and its Photo and
/// Video modes, the shutter, the screen-region key, and a pocket that takes dropped files and
/// shows what was attached this session. Drawn as a sampler in dark and as white stone in light.
struct QuickCapturePanelView: View {
    @ObservedObject var store: AppStore
    @ObservedObject var attachments: LocalAttachmentsModel
    @ObservedObject var camera: QuickCaptureCamera
    let onClose: () -> Void
    let onGrabScreen: () -> Void
    /// A still to draw in the viewfinder for an off-screen render, in place of the camera.
    var previewFrame: NSImage? = nil
    /// A fixed clock for an off-screen render.
    var previewNow: Date? = nil

    @Environment(\.colorScheme) private var scheme
    @State private var dropTargeted = false
    /// When this panel was opened: the pocket shows what was attached since.
    @State private var openedAt = Date()

    private var deck: DeckTheme { scheme == .dark ? .teDark : .alabasterLight }
    private var target: AmbientLocalAttachment.Target { store.liveAttachmentTarget }
    private var isMeeting: Bool { target.meetingId != nil }

    /// What was attached to the thing in front, newest first.
    private var pocketItems: [AmbientLocalAttachment] {
        let mine: [AmbientLocalAttachment]
        if let meeting = target.meetingId {
            mine = attachments.meeting(meeting)
        } else {
            let cutoff = (previewNow ?? openedAt).addingTimeInterval(-12 * 3600)
            mine = attachments.ambient.filter { $0.capturedAt >= cutoff }
        }
        return Array(mine.reversed().prefix(4))
    }

    var body: some View {
        VStack(spacing: 0) {
            titleBar
            DeckSeam(deck: deck)
            VStack(spacing: 0) {
                destination.frame(height: 24).padding(.bottom, 10)
                viewfinder.frame(height: 250)
                controls.padding(.top, 12)
                divider
                pocket
                Spacer(minLength: 0)
            }
            .padding(14)
            .background(deck.chassis)
        }
        .frame(width: QuickCaptureController.panelSize.width)
        .frame(maxHeight: .infinity)
        .background(scheme == .dark ? Color(deckHex: 0x24272A) : Color(deckHex: 0xEDEDEB))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(deck.dark ? Color.white.opacity(0.14) : Color.black.opacity(0.16), lineWidth: 0.5)
        )
        .onDrop(of: AttachmentDrop.types, isTargeted: $dropTargeted) { providers in
            AttachmentDrop.handle(providers) { urls in store.attachToLive(urls: urls) }
        }
        .onAppear { openedAt = Date() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Quick Capture")
    }

    private var titleBar: some View {
        ZStack {
            HStack {
                Button(action: onClose) {
                    Circle()
                        .fill(deck.ink.opacity(0.16))
                        .frame(width: 13, height: 13)
                        .overlay(Image(systemName: "xmark").font(.system(size: 6.5, weight: .heavy)).foregroundStyle(deck.ink2))
                        .contentShape(Rectangle().inset(by: -5))
                }
                .buttonStyle(DeckGlyphButtonStyle())
                .help("Close Quick Capture (Esc)")
                .accessibilityLabel("Close")
                Spacer()
                DeckLegend(
                    store.quickCaptureShortcutIsFree ? QuickCaptureController.shortcutDisplay : "Esc closes",
                    size: 9, color: deck.ink3)
            }
            .padding(.horizontal, 13)
            HStack(spacing: 6) {
                Circle().fill(DeckLamp.orange).frame(width: 6, height: 6)
                Text("Quick Capture").font(.deckUI(12.5, .semibold)).foregroundStyle(deck.ink)
            }
        }
        .frame(height: 36)
    }

    private var destination: some View {
        HStack(spacing: 8) {
            DeckLegend("Attaches to", size: 8.5, color: deck.engrave)
            DeckTicking(previewNow: previewNow, live: !isMeeting, every: 30) { now in
                HStack(spacing: 5) {
                    Image(systemName: isMeeting ? "record.circle" : "waveform.badge.mic")
                        .font(.system(size: 10, weight: .medium))
                    Text(store.attachmentTargetLabel(now: now))
                        .font(.deckUI(11.5, .medium))
                        .lineLimit(1)
                }
                .foregroundStyle(deck.ink)
                .padding(.horizontal, 9)
                .frame(height: 24)
                .background(Capsule().fill(deck.dark ? Color.black.opacity(0.3) : Color.white))
                .overlay(Capsule().strokeBorder(deck.ink.opacity(0.1), lineWidth: 0.5))
            }
            Spacer(minLength: 0)
            DeckStatusPill(
                deck: deck, text: statusText, color: DeckLamp.orange,
                lit: isMeeting ? !store.isMeetingPaused : store.ambientSnapshot.isActivelyListening)
        }
    }

    private var statusText: String {
        if isMeeting { return store.isMeetingPaused ? "Paused" : "Recording" }
        return AmbientDeckContent(status: AmbientDeckContent.status(for: store.ambientSnapshot)).statusLabel
    }

    private var isLive: Bool { previewFrame != nil || camera.availability == .live }

    private var viewfinder: some View {
        DeckOLED(radius: 12) {
            ZStack {
                if let previewFrame {
                    // An overlay, so a picture of any shape fills the glass and never resizes it.
                    Color.clear
                        .overlay(Image(nsImage: previewFrame).resizable().aspectRatio(contentMode: .fill))
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .padding(3)
                } else if camera.availability == .live {
                    QuickCapturePreviewView(session: camera.session)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .padding(3)
                } else {
                    VStack(spacing: 9) {
                        Image(systemName: camera.availability == .starting || camera.availability == .idle ? "camera" : "video.slash")
                            .font(.system(size: 22, weight: .light))
                            .foregroundStyle(Color.white.opacity(0.5))
                        Text(camera.availability.message)
                            .font(.deckUI(11.5))
                            .foregroundStyle(Color.white.opacity(0.7))
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                        if camera.availability == .denied {
                            Button("Open Camera Settings") {
                                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera") {
                                    NSWorkspace.shared.open(url)
                                }
                            }
                            .controlSize(.small)
                        }
                    }
                    .padding(.horizontal, 44)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                DeckCornerMarks(color: Color.white.opacity(isLive ? 0.85 : 0.3), length: 13, width: 1.5, radius: 5)
                    .padding(16)
                VStack {
                    HStack(alignment: .top) {
                        cameraMenu
                        Spacer()
                        liveChip
                    }
                    Spacer()
                    modeToggle
                }
                .padding(28)
            }
        }
    }

    private var selectedName: String {
        if previewFrame != nil { return "FaceTime HD Camera" }
        return camera.devices.first(where: { $0.id == camera.selectedDeviceID })?.name
            ?? (camera.devices.isEmpty ? "No camera" : "Choose camera")
    }

    private var cameraMenu: some View {
        Menu {
            ForEach(camera.devices) { device in
                Button {
                    camera.select(device.id)
                } label: {
                    Label(device.name, systemImage: device.id == camera.selectedDeviceID ? "checkmark" : device.symbol)
                }
            }
            if camera.devices.isEmpty { Text("No camera connected") }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "video.fill").font(.system(size: 9, weight: .medium))
                Text(selectedName).font(.deckUI(11, .medium)).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 9)
            .frame(height: 22)
            .background(Capsule().fill(Color.black.opacity(0.58)))
            .contentShape(Capsule())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(camera.isRecording)
        .help("Choose a camera, including an iPhone through Continuity Camera")
        .accessibilityLabel("Camera: \(selectedName)")
    }

    private var liveChip: some View {
        HStack(spacing: 5) {
            if camera.isRecording {
                DeckLED(deck: deck, color: DeckLamp.red, on: true, size: 5)
                DeckTicking(previewNow: previewNow, live: true) { now in
                    DeckLegend(
                        DeckClock.elapsed(now.timeIntervalSince(camera.recordingStartedAt ?? now)), size: 8.5,
                        color: .white, weight: .semibold)
                }
            } else {
                DeckLED(deck: deck, color: DeckLamp.green, on: isLive, size: 5)
                DeckLegend(isLive ? "Live" : "Off", size: 8.5, color: .white, weight: .semibold)
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 22)
        .background(Capsule().fill(Color.black.opacity(0.58)))
    }

    private var modeToggle: some View {
        HStack(spacing: 2) {
            ForEach(QuickCaptureCamera.Mode.allCases) { mode in
                let selected = camera.mode == mode
                Button {
                    camera.mode = mode
                } label: {
                    Text(mode.rawValue)
                        .font(.deckUI(11.5, selected ? .semibold : .medium))
                        .foregroundStyle(selected ? Color.black : Color.white.opacity(0.85))
                        .padding(.horizontal, 13)
                        .frame(height: 22)
                        .background { if selected { Capsule().fill(Color.white) } }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(camera.isRecording)
                .accessibilityLabel("\(mode.rawValue) mode")
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(2.5)
        .background(Capsule().fill(Color.black.opacity(0.58)))
    }

    private var controls: some View {
        let continuity = camera.devices.first(where: \.isContinuity)
        let mac = camera.devices.first(where: { !$0.isContinuity })
        let selected = camera.devices.first(where: { $0.id == camera.selectedDeviceID })
        return HStack(alignment: .bottom, spacing: 12) {
            HStack(alignment: .bottom, spacing: 8) {
                DeckPad(
                    deck: deck, label: "Mac", symbol: "desktopcomputer", led: DeckLamp.green,
                    ledOn: previewFrame != nil || (selected.map { !$0.isContinuity } ?? false), sub: "Camera", height: 56,
                    help: mac == nil ? "No camera on this Mac" : "Use this Mac’s camera",
                    enabled: (mac != nil || previewFrame != nil) && !camera.isRecording
                ) { if let mac { camera.select(mac.id) } }
                DeckPad(
                    deck: deck, label: "iPhone", symbol: "iphone", led: DeckLamp.green,
                    ledOn: selected?.isContinuity ?? false, sub: "Continuity", height: 56,
                    help: continuity == nil
                        ? "No iPhone is offering Continuity Camera right now"
                        : "Use your iPhone as the camera",
                    enabled: continuity != nil && !camera.isRecording
                ) { if let continuity { camera.select(continuity.id) } }
            }
            .frame(width: 158)
            Spacer(minLength: 0)
            shutter
            Spacer(minLength: 0)
            DeckPad(
                deck: deck, label: "Grab screen\nregion", symbol: "rectangle.dashed",
                tone: deck.dark ? .ivory : .ink, led: DeckLamp.green, ledOn: false, sub: "Drag to select", height: 56,
                help: "Drag over part of the screen to attach it. Esc cancels", action: onGrabScreen)
            .frame(width: 158)
        }
    }

    private var shutter: some View {
        let recording = camera.isRecording
        let video = camera.mode == .video
        return VStack(spacing: 5) {
            Button(action: fire) {
                ZStack {
                    Circle().fill(deck.well).frame(width: 68, height: 68)
                    Circle()
                        .fill(
                            LinearGradient(
                                colors: recording
                                    ? [Color(red: 0.98, green: 0.3, blue: 0.27), Color(red: 0.82, green: 0.14, blue: 0.12)]
                                    : [Color(red: 1, green: 0.44, blue: 0.2), Color(red: 0.92, green: 0.29, blue: 0.07)],
                                startPoint: .top, endPoint: .bottom)
                        )
                        .frame(width: 58, height: 58)
                        .overlay(
                            Circle().strokeBorder(
                                LinearGradient(colors: [Color.white.opacity(0.45), .clear], startPoint: .top, endPoint: .center),
                                lineWidth: 1)
                        )
                        .shadow(color: .black.opacity(deck.dark ? 0.6 : 0.25), radius: 2, y: 2)
                    Image(systemName: recording ? "stop.fill" : (video ? "video.fill" : "camera.fill"))
                        .font(.system(size: recording ? 15 : 17, weight: .medium))
                        .foregroundStyle(.white)
                }
                .contentShape(Circle())
            }
            .buttonStyle(DeckGlyphButtonStyle())
            .disabled(!isLive || camera.isCapturing)
            .keyboardShortcut(.space, modifiers: [])
            .help(recording ? "Stop and attach the clip" : (video ? "Record a clip of up to a minute, without sound" : "Take a photo and attach it (Space)"))
            .accessibilityLabel(recording ? "Stop recording" : (video ? "Record clip" : "Take photo"))
            DeckLegend(recording ? "Stop" : (video ? "Record" : "Snap"), size: 8.5, color: deck.keyInk, weight: .semibold)
        }
    }

    /// The shutter: a still, or the start or end of a clip, attached to whatever is live.
    private func fire() {
        let target = store.liveAttachmentTarget
        let taken = Date()
        switch camera.mode {
        case .photo:
            camera.snapPhoto { data in
                guard let data else {
                    attachments.say("The camera didn’t return a picture.", isError: true)
                    return
                }
                attachments.attach(
                    data: data, fileExtension: "jpg", as: .cameraPhoto, target: target, capturedAt: taken,
                    displayName: "Camera snap")
            }
        case .video:
            camera.toggleClip { url in
                guard let url else {
                    attachments.say("The clip couldn’t be recorded.", isError: true)
                    return
                }
                attachments.attach(
                    urls: [url], as: .cameraVideo, target: target, capturedAt: taken, displayName: "Camera clip")
            }
        }
    }

    @ViewBuilder private var divider: some View {
        if deck.dark {
            DeckGrille(deck: deck).frame(height: 20).padding(.vertical, 12)
        } else {
            DeckSeam(deck: deck).padding(.vertical, 21.25)
        }
    }

    private var pocket: some View {
        let items = pocketItems
        return VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                Image(systemName: "tray.and.arrow.down")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(DeckLamp.orange)
                DeckLegend(
                    isMeeting ? "Drop files into this meeting" : "Drop files into Ambient timeline", size: 8.5,
                    color: deck.keyInk, weight: .semibold)
                Spacer(minLength: 0)
                DeckLegend(pocketCount(items.count), size: 8, color: deck.engrave)
            }
            VStack(spacing: 6) {
                if let notice = attachments.notice {
                    HStack(spacing: 7) {
                        Image(systemName: notice.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                            .font(.system(size: 10.5))
                            .foregroundStyle(notice.isError ? DeckLamp.amber : DeckLamp.green)
                        Text(notice.text)
                            .font(.deckUI(11))
                            .foregroundStyle(deck.ink)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .transition(.opacity)
                }
                if items.isEmpty {
                    Button { store.chooseFilesToAttach() } label: {
                        VStack(spacing: 5) {
                            Text(dropTargeted ? "Release to attach" : "Drop a file here, or click to choose one")
                                .font(.deckUI(12, .medium))
                                .foregroundStyle(deck.ink2)
                            Text(attachments.withheld > 0 && !isMeeting
                                ? "\(attachments.withheld) locked in the Ambient Vault"
                                : "Images, PDFs, audio and video up to \(AmbientLocalAttachmentStore.byteLabel(AmbientLocalAttachmentStore.maxBytes))")
                                .font(.deckUI(10.5))
                                .foregroundStyle(deck.ink3)
                        }
                        .frame(maxWidth: .infinity, minHeight: 88)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(DeckGlyphButtonStyle())
                    .accessibilityLabel("Choose files to attach")
                } else {
                    ForEach(items) { item in row(item) }
                }
            }
            .padding(7)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(dropTargeted ? DeckLamp.orange.opacity(0.09) : (deck.dark ? Color.black.opacity(0.28) : Color.black.opacity(0.04)))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        dropTargeted ? DeckLamp.orange.opacity(0.8) : deck.ink.opacity(0.3),
                        style: StrokeStyle(lineWidth: 1, dash: [4, 3.5]))
            )
            .animation(.easeOut(duration: 0.15), value: dropTargeted)
            .animation(.easeOut(duration: 0.15), value: attachments.notice)
        }
    }

    private func pocketCount(_ shown: Int) -> String {
        if attachments.isAttaching { return "Attaching…" }
        if shown == 0, attachments.withheld > 0, !isMeeting { return "\(attachments.withheld) locked" }
        return shown == 0 ? "Empty" : "\(shown) in pocket"
    }

    private func row(_ item: AmbientLocalAttachment) -> some View {
        let page = item.media == .pdf || item.media == .other
        return HStack(spacing: 9) {
            Button { AmbientAttachmentActions.quickLook(item, privacy: attachments.privacy) } label: {
                AmbientAttachmentThumbnail(
                    attachment: item, width: page ? 25 : 44, height: 32, cornerRadius: 3,
                    privacy: attachments.privacy, previewImage: attachments.previewImages[item.id])
                .frame(width: 44)
            }
            .buttonStyle(.plain)
            .help("Quick Look")
            .accessibilityLabel("Quick Look \(item.kindLabel)")
            VStack(alignment: .leading, spacing: 2) {
                Text(item.displayName)
                    .font(.deckUI(12, .semibold)).foregroundStyle(deck.ink).lineLimit(1).truncationMode(.middle)
                Text(item.detail).font(.deckUI(10.5)).foregroundStyle(deck.ink2).lineLimit(1)
            }
            Spacer(minLength: 4)
            DeckStatusPill(deck: deck, text: AmbientAttachmentActions.status(item), color: DeckLamp.green)
            Button { attachments.remove(item) } label: {
                Image(systemName: "trash")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(deck.ink3)
                    .frame(width: 18, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(DeckGlyphButtonStyle())
            .help("Delete this attachment")
            .accessibilityLabel("Delete attachment")
        }
        .padding(.horizontal, 8)
        .frame(height: 44)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(deck.card))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(deck.cardStroke, lineWidth: 0.75))
        .contextMenu {
            AmbientAttachmentMenu(attachment: item, privacy: attachments.privacy) { attachments.remove(item) }
        }
    }
}
