import SwiftUI
import UIKit
import YapCore

/// Settings → Keyboard → Keyboard Studio: everything about how Yap Keyboard looks, sounds and
/// is laid out, with the keyboard itself over every page of it.
///
///   Keycap Craft & Legends       color, shape and legends, each chosen without the others
///   Blank Canvas & Trails        what a keyboard with no letters shows, and the swipe trail
///   Ergonomics, Reed & Layouts   how much keyboard there is, and where its keys are
///   Command Bar & Gestures       the bar over the keys, and what a flick does
///   Sound, Context & Voice       switch voices, fields, and keys held while talking
///
/// The pages are `YapSettingsScreen`s with no route of their own: search opens them by name.
struct YapKeyboardStudioView: View {
    var body: some View {
        YapStudioHost { YapStudioFrontPage(session: $0) }
    }
}

private struct YapStudioFrontPage: View {
    @ObservedObject var session: YapStudioSession
    @EnvironmentObject private var model: YapAppModel
    @State private var isConfirmingReset = false

    var body: some View {
        YapStudioPage(title: "Keyboard Studio", session: session, followsBlend: true) {
            if let active = session.profileOverride {
                Section {
                    YapStudioOverrideRow(active: active) { session.clearOverride() }
                }
            }
            Section {
                link("Keycap Craft & Legends", keycaps, systemImage: "square.grid.3x1.below.line.grid.1x2") {
                    YapStudioCraftView()
                }
                .yapSettingRow("studio_keycaps")
                link("Blank Canvas & Trails", canvas, systemImage: "scribble.variable") {
                    YapStudioCanvasView()
                }
                .yapSettingRow("studio_canvas_and_trails")
                link("Ergonomics, Reed & Layouts", layout, systemImage: "hand.point.up.left") {
                    YapStudioErgonomicsView()
                }
                .yapSettingRow("studio_ergonomics")
                link("Command Bar & Gestures", bar, systemImage: "slider.horizontal.below.rectangle") {
                    YapStudioCommandBarView()
                }
                .yapSettingRow("studio_command_bar")
                link("Sound, Context & Voice", sound, systemImage: "waveform.and.mic") {
                    YapStudioVoiceView()
                }
                .yapSettingRow("studio_voice")
            } footer: {
                Text("Press the keyboard above to see a key go down, or slide across it for the trail.")
            }
            Section {
                Button("Reset Keyboard Studio", role: .destructive) { isConfirmingReset = true }
                    .disabled(session.isUntouched)
                    .yapSettingRow("studio_reset")
                    .confirmationDialog(
                        "Reset Keyboard Studio?", isPresented: $isConfirmingReset, titleVisibility: .visible
                    ) {
                        Button("Reset Studio", role: .destructive) {
                            session.reset()
                            YapHaptics.success()
                        }
                    } message: {
                        Text("Keycaps, layouts, gestures, sounds and trails go back to how they came. Your theme, and the wear on your keys, stay.")
                    }
            }
        }
        .yapSettingsPage()
    }

    private func link<Page: View>(
        _ title: String, _ summary: String, systemImage: String, @ViewBuilder page: @escaping () -> Page
    ) -> some View {
        NavigationLink(destination: page) {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .foregroundStyle(YapTheme.textPrimary)
                    Text(summary)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            } icon: {
                YapSettingsBadge(systemImage: systemImage)
            }
            .padding(.vertical, 2)
        }
    }

    // MARK: How each page is set, in a few words

    private var keycaps: String {
        let craft = session.customization.craft
        return [
            model.keyboardPreferences.themeID.displayName, craft.profile?.studioTitle,
            craft.legendFont?.studioTitle, craft.patinaEnabled ? "Patina" : nil
        ].compactMap { $0 }.joined(separator: " · ")
    }

    private var canvas: String { "\(session.canvas.title) · \(session.trail.shape.title)" }

    private var layout: String {
        let layout = session.customization.layout
        return [
            session.customization.fusion.blend.map { YapVoiceKeyBlend.posture($0).studioTitle }, layout.alphaLayout.title,
            layout.splitsDeck ? "Split" : nil, layout.thumbArc == nil ? nil : "Thumb Arc"
        ].compactMap { $0 }.joined(separator: " · ")
    }

    private var bar: String {
        let modules = session.customization.commandBar.slots.filter(\.isOn).count
        let gestures = YapKeyboardGesture.allCases.filter { session.customization.gestures[$0] != .none }.count
        return "\(modules) modules · " + (gestures == 0 ? "No gestures" : gestures == 1 ? "1 gesture" : "\(gestures) gestures")
    }

    private var sound: String {
        let voice = session.customization.switchVoice
        let name = voice.isEnabled ? (voice.pack ?? model.settings.soundPack).displayName : "System click"
        return [name, session.customization.fusion.tone?.title].compactMap { $0 }.joined(separator: " · ")
    }
}

// MARK: - The Way In

/// The card at the top of Settings → Keyboard: the keyboard as it is now, and the way into the
/// Studio.
struct YapKeyboardStudioHero: View {
    @EnvironmentObject private var model: YapAppModel
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let prefs = model.keyboardPreferences
        ZStack {
            // Behind the card, so the row has no arrow of its own squeezing it.
            NavigationLink {
                YapKeyboardStudioView()
            } label: {
                EmptyView()
            }
            .opacity(0)
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 12) {
                YapStudioDeckPreview(
                    look: YapStudioLook(
                        customization: prefs.customization, theme: prefs.themeID,
                        isDark: prefs.themeAppearance.isDark(field: .default, fallbackIsDark: colorScheme == .dark),
                        posture: prefs.customization.fusion.blend.map { YapVoiceKeyBlend.posture($0) } ?? .fullQwerty
                    ),
                    maxHeight: 180, isInteractive: false
                )
                .frame(maxWidth: .infinity)
                .allowsHitTesting(false)

                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Keyboard Studio")
                            .font(.headline)
                            .foregroundStyle(YapTheme.textPrimary)
                        Text("Keycaps, layouts, gestures and sound, made yours")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.forward")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Keyboard Studio. Keycaps, layouts, gestures and sound, made yours")
        .accessibilityAddTraits(.isButton)
    }
}

// MARK: - What Is Being Set

/// The Studio's settings while a page of it is open.
///
/// They live in four places: the customization with the keyboard's preferences, the trail and
/// the number row with the power pack's, the canvas in a file of its own, and the wear of the
/// keys in another. A page changes them here, sees the change at once, and has it saved.
@MainActor
final class YapStudioSession: ObservableObject {
    @Published private(set) var customization: YapKeyboardCustomization
    @Published private(set) var trail: YapGlideTrailStyle
    @Published private(set) var showsNumberRow: Bool
    @Published private(set) var savedEmail: String
    @Published private(set) var canvas: YapBlankCanvasMode
    @Published private(set) var wear: YapKeycapWear
    @Published private(set) var rememberedFields: Int
    @Published private(set) var profileOverride: YapKeyboardProfileOverride?
    @Published private(set) var wash: [YapThemeColor]
    @Published private(set) var demo: YapStudioDemo?
    /// A file could not be written. What is on the page is then not what is kept.
    @Published var couldNotSave = false

    let model: YapAppModel
    private var store: YapSharedStore { model.store }
    private var customizationSave: Task<Void, Never>?
    private var powerPackSave: Task<Void, Never>?
    private var demoEnd: Task<Void, Never>?

    init(model: YapAppModel) {
        self.model = model
        let store = model.store
        let powerPack = store.loadKeyboardPowerPackPreferences()
        customization = model.keyboardPreferences.customization
        trail = powerPack.glideTrail
        showsNumberRow = powerPack.ergonomics.showsNumberRow
        savedEmail = powerPack.savedEmail ?? ""
        canvas = store.loadBlankCanvasStyle().mode
        wear = store.loadKeycapWear()
        rememberedFields = store.loadFieldProfiles().count
        profileOverride = YapKeyboardProfileOverrideStore(store: store).activeOverride()
        wash = YapBlankCanvasWash.colors(from: store.loadVibesSnapshot()) ?? []
    }

    /// What another page, a shortcut or the keyboard changed since. Nothing that still waits to
    /// be saved here is replaced.
    func refresh() {
        if customizationSave == nil { customization = model.keyboardPreferences.customization }
        if powerPackSave == nil {
            let powerPack = store.loadKeyboardPowerPackPreferences()
            trail = powerPack.glideTrail
            showsNumberRow = powerPack.ergonomics.showsNumberRow
            savedEmail = powerPack.savedEmail ?? ""
        }
        canvas = store.loadBlankCanvasStyle().mode
        wear = store.loadKeycapWear()
        rememberedFields = store.loadFieldProfiles().count
        profileOverride = YapKeyboardProfileOverrideStore(store: store).activeOverride()
    }

    /// The preferences were changed somewhere else.
    func adoptCustomization() {
        guard customizationSave == nil, customization != model.keyboardPreferences.customization else { return }
        customization = model.keyboardPreferences.customization
    }

    // MARK: Customization

    /// - Parameter isContinuous: one of many, as while a slider moves: seen now, and saved once
    ///   it has been still for a moment.
    func change(isContinuous: Bool = false, _ edit: (inout YapKeyboardCustomization) -> Void) {
        var next = customization
        edit(&next)
        guard next != customization else { return }
        customization = next
        guard isContinuous else {
            saveCustomization()
            return
        }
        customizationSave?.cancel()
        customizationSave = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            self?.saveCustomization()
        }
    }

    private func saveCustomization() {
        customizationSave?.cancel()
        customizationSave = nil
        let saved = customization
        model.updateKeyboardPreferences { $0.customization = saved }
    }

    func binding<Value: Equatable>(
        _ path: WritableKeyPath<YapKeyboardCustomization, Value>, isContinuous: Bool = false, showing demo: YapStudioDemo? = nil
    ) -> Binding<Value> {
        Binding(
            get: { self.customization[keyPath: path] },
            set: { value in
                self.change(isContinuous: isContinuous) { $0[keyPath: path] = value }
                if let demo { self.show(demo) }
            }
        )
    }

    // MARK: Trail and number row

    func changeTrail(isContinuous: Bool = false, _ edit: (inout YapGlideTrailStyle) -> Void) {
        var next = trail
        edit(&next)
        guard next != trail else { return }
        trail = next
        savePowerPack(isContinuous: isContinuous)
    }

    func setNumberRow(_ isOn: Bool) {
        guard isOn != showsNumberRow else { return }
        showsNumberRow = isOn
        savePowerPack(isContinuous: false)
    }

    func setSavedEmail(_ email: String) {
        guard email != savedEmail else { return }
        savedEmail = email
        savePowerPack(isContinuous: true)
    }

    private func savePowerPack(isContinuous: Bool) {
        powerPackSave?.cancel()
        guard isContinuous else {
            writePowerPack()
            return
        }
        powerPackSave = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            self?.writePowerPack()
        }
    }

    private func writePowerPack() {
        powerPackSave?.cancel()
        powerPackSave = nil
        let trail = trail, showsNumberRow = showsNumberRow
        let email = savedEmail.trimmingCharacters(in: .whitespacesAndNewlines)
        attempt {
            try store.updateKeyboardPowerPackPreferences {
                $0.glideTrail = trail
                $0.ergonomics.showsNumberRow = showsNumberRow
                $0.savedEmail = email.isEmpty ? nil : email
            }
        }
    }

    /// The trail's color is the keyboard's own setting, and the same one as in Settings →
    /// Keyboard. The copy in the trail's style moves with it.
    func setTrailColor(_ color: YapGlideTrailColor) {
        model.updateKeyboardPreferences { $0.glideTrailColor = color }
        changeTrail { $0.color = color }
    }

    /// Everything that waits is saved: the page is going away.
    func flush() {
        if customizationSave != nil { saveCustomization() }
        if powerPackSave != nil { writePowerPack() }
    }

    // MARK: Canvas, wear, fields and overrides

    func setCanvas(_ mode: YapBlankCanvasMode) {
        guard mode != canvas else { return }
        if store.saveBlankCanvasStyle(YapBlankCanvasStyle(mode: mode)) {
            canvas = mode
        } else {
            couldNotSave = true
        }
        if mode == .voiceWave || mode == .rhythmPulse { show(.voice) }
    }

    func setTheme(_ theme: YapKeyboardThemeID) {
        flush()
        model.updateKeyboardPreferences {
            $0.themeID = theme
            // A colorway kept apart from the theme would go on hiding it.
            $0.customization.craft.colorway = nil
        }
        adoptCustomization()
    }

    /// The switch, and the count behind it: nothing is counted while it is off.
    func setPatina(_ isOn: Bool) {
        attempt {
            wear = try store.updateKeycapWear { $0.patina.isEnabled = isOn }
            change { $0.craft.patinaEnabled = isOn }
        }
    }

    func polishKeys() {
        attempt {
            wear = try store.updateKeycapWear { $0.patina.reset() }
        }
    }

    func forgetFields() {
        attempt { rememberedFields = try store.updateFieldProfiles { $0.removeAll() }.count }
    }

    func clearOverride() {
        attempt {
            try YapKeyboardProfileOverrideStore(store: store).clear()
            profileOverride = nil
        }
    }

    private func attempt(_ work: () throws -> Void) {
        do { try work() } catch { couldNotSave = true }
    }

    // MARK: Reset

    var isUntouched: Bool {
        customization == .default && trail == .default && canvas == .clean && !showsNumberRow
    }

    func reset() {
        customization = .default
        saveCustomization()
        trail = .default
        showsNumberRow = false
        writePowerPack()
        model.updateKeyboardPreferences { $0.glideTrailColor = .themeAccent }
        attempt { wear = try store.updateKeycapWear { $0.patina.isEnabled = false } }
        setCanvas(.clean)
    }

    // MARK: Acting things out

    /// Shows `demo` on the preview for a few seconds.
    func show(_ demo: YapStudioDemo) {
        self.demo = demo
        demoEnd?.cancel()
        demoEnd = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            self?.demo = nil
        }
    }
}

/// Makes a page's session once, from the model the page finds around it.
struct YapStudioHost<Content: View>: View {
    @EnvironmentObject private var model: YapAppModel
    @ViewBuilder let content: (YapStudioSession) -> Content

    var body: some View {
        Holder(session: YapStudioSession(model: model), content: content)
    }

    private struct Holder: View {
        @StateObject private var session: YapStudioSession
        private let content: (YapStudioSession) -> Content

        init(session: @autoclosure @escaping () -> YapStudioSession, content: @escaping (YapStudioSession) -> Content) {
            _session = StateObject(wrappedValue: session())
            self.content = content
        }

        var body: some View { content(session) }
    }
}

// MARK: - A Page

/// A page of the Studio: the keyboard at the top, which stays there, and the rows under it.
struct YapStudioPage<Rows: View>: View {
    let title: String
    @ObservedObject var session: YapStudioSession
    /// Shows Reed or Voice-Only when the blend is set to one. The other pages are about the
    /// keys, and always show them.
    var followsBlend = false
    var showsGlide = false
    var onPress: ((YapKeySpec, YapKeyLayoutSnapshot) -> Void)?
    @ViewBuilder var rows: Rows

    @EnvironmentObject private var model: YapAppModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @YapSettingsMotionReader private var motion

    var body: some View {
        List { rows }
            .listStyle(.insetGrouped)
            .safeAreaInset(edge: .top, spacing: 0) { preview }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.hidden, for: .tabBar)
            .onAppear { session.refresh() }
            .onDisappear { session.flush() }
            .onChange(of: model.keyboardPreferences) { _, _ in session.adoptCustomization() }
            .alert("That Couldn’t Be Saved", isPresented: $session.couldNotSave) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Yap couldn’t write the change to this iPhone. Check that there is storage free, then try again.")
            }
    }

    private var preview: some View {
        var look = session.look(model: model, isSystemDark: colorScheme == .dark, followsBlend: followsBlend)
        // The safelight is for a keyboard that is dark already, unless it was asked for on any.
        if session.demo == .safelight, session.customization.fields.darkroom.requiresDarkAppearance { look.isDark = true }
        return YapStudioDeckPreview(
            look: look, demo: session.demo, showsGlide: showsGlide, maxHeight: previewHeight, onPress: onPress
        )
        .id(look.posture)
        .transition(.opacity)
        .animation(motion.curve(for: .deck).map(Animation.init), value: look.posture)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 24)
        .padding(.top, 6)
        .padding(.bottom, 12)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
        .accessibilityIdentifier("studio_preview")
    }

    /// Smaller where the rows need the room: an iPhone on its side, and very large type.
    private var previewHeight: CGFloat {
        if verticalSizeClass == .compact { return 120 }
        return dynamicTypeSize.isAccessibilitySize ? 150 : 220
    }
}

extension YapStudioSession {
    func look(model: YapAppModel, isSystemDark: Bool, followsBlend: Bool = false) -> YapStudioLook {
        let prefs = model.keyboardPreferences
        var trail = trail
        trail.color = prefs.glideTrailColor
        return YapStudioLook(
            customization: customization, theme: prefs.themeID,
            isDark: prefs.themeAppearance.isDark(field: .default, fallbackIsDark: isSystemDark),
            trail: trail, canvas: canvas, showsNumberRow: showsNumberRow, wear: wear,
            posture: followsBlend ? customization.fusion.blend.map { YapVoiceKeyBlend.posture($0) } ?? .fullQwerty : .fullQwerty,
            wash: wash
        )
    }
}

// MARK: - Rows

/// A slider with its name and its value over it.
struct YapStudioSlider: View {
    let title: String
    let value: String
    @Binding var position: Double
    let range: ClosedRange<Double>
    var onEnd: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            LabeledContent(title) {
                Text(value).monospacedDigit()
            }
            .accessibilityHidden(true)
            Slider(value: $position, in: range) { isEditing in
                if !isEditing { onEnd() }
            }
            .accessibilityLabel(title)
            .accessibilityValue(value)
        }
        .padding(.vertical, 2)
    }
}

/// A choice from a menu.
struct YapStudioPicker<Option: Hashable>: View {
    let title: String
    let options: [Option]
    @Binding var selection: Option
    let name: (Option) -> String

    init(_ title: String, _ options: [Option], selection: Binding<Option>, name: @escaping (Option) -> String) {
        self.title = title
        self.options = options
        _selection = selection
        self.name = name
    }

    var body: some View {
        Picker(title, selection: $selection) {
            ForEach(options, id: \.self) { option in
                Text(name(option)).tag(option)
            }
        }
    }
}

/// A choice from pictures of it, side by side.
struct YapStudioStrip<Option: Hashable, Sample: View>: View {
    let title: String
    let options: [Option]
    @Binding var selection: Option
    var tile = CGSize(width: 62, height: 62)
    let name: (Option) -> String
    @ViewBuilder let sample: (Option) -> Sample

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            LabeledContent(title, value: name(selection))
                .accessibilityHidden(true)
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 10) {
                        ForEach(options, id: \.self) { option in
                            button(option).id(option)
                        }
                    }
                    .padding(2)
                }
                .onAppear { proxy.scrollTo(selection, anchor: .center) }
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }

    private func button(_ option: Option) -> some View {
        let isChosen = option == selection
        return Button {
            guard !isChosen else { return }
            YapHaptics.light()
            selection = option
        } label: {
            VStack(spacing: 5) {
                sample(option)
                    .frame(width: tile.width, height: tile.height)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(
                                isChosen ? YapTheme.textPrimary : Color(uiColor: .separator).opacity(0.6),
                                lineWidth: isChosen ? 2 : 1 / 3
                            )
                    }
                Text(name(option))
                    .font(.caption2.weight(isChosen ? .semibold : .regular))
                    .foregroundStyle(isChosen ? YapTheme.textPrimary : Color(uiColor: .secondaryLabel))
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    // Any larger and the names break in the middle of a word. The one chosen is
                    // written out over the strip at full size.
                    .dynamicTypeSize(...DynamicTypeSize.xLarge)
                    .frame(width: tile.width + 6)
            }
            .contentShape(Rectangle())
        }
        // Borderless: in a List a plain row of buttons is all pressed at once.
        .buttonStyle(.borderless)
        .accessibilityLabel("\(title), \(name(option))")
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }
}

/// One of the keyboard's own keys, for a tile.
struct YapStudioKeyTile: View {
    let look: YapStudioLook
    /// The keys to draw, the one in the middle of the tile first.
    var letters = ["a"]
    var isPressed = false

    var body: some View {
        let painter = YapStudioPainter(look: look)
        Canvas { context, size in
            painter.drawDetail(of: letters, in: size, isPressed: isPressed, context: &context)
        }
        .background(painter.trayColor)
        .accessibilityHidden(true)
    }
}

/// The trail of one style, on the theme's own keys.
struct YapStudioTrailTile: View {
    let look: YapStudioLook

    var body: some View {
        let painter = YapStudioPainter(look: look)
        Canvas { context, size in
            painter.drawTrailSample(in: size, context: &context)
        }
        .background(painter.trayColor)
        .accessibilityHidden(true)
    }
}

/// One of the things a keyboard with no letters can show.
struct YapStudioCanvasTile: View {
    let look: YapStudioLook
    let mode: YapBlankCanvasMode

    var body: some View {
        let painter = YapStudioPainter(look: look)
        Canvas { context, size in
            // Three times as strong as on the keyboard, where it is meant to be hardly there.
            painter.drawCanvasMode(
                mode, in: CGRect(origin: .zero, size: size).insetBy(dx: 6, dy: 8), context: &context,
                time: 0, isLive: false, emphasis: 3.5
            )
        }
        .background(painter.trayColor)
        .accessibilityHidden(true)
    }
}

/// The six things a keyboard with no letters can show. On the Studio's pages, and under the
/// themes that leave the space for it.
struct YapBlankCanvasStrip: View {
    let look: YapStudioLook
    @Binding var mode: YapBlankCanvasMode

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            YapStudioStrip(
                title: "Blank Canvas", options: YapBlankCanvasMode.allCases, selection: $mode,
                tile: CGSize(width: 104, height: 62), name: \.title
            ) { mode in
                YapStudioCanvasTile(look: look, mode: mode)
            }
            Text(mode.summary)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }
}

/// The profile a shortcut or a Focus has put over the user's own, and the way back.
struct YapStudioOverrideRow: View {
    let active: YapKeyboardProfileOverride
    let onReset: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            YapSettingsBadge(systemImage: "moon.stars")
            VStack(alignment: .leading, spacing: 2) {
                Text("\(active.presetID.displayName) Is On")
                    .foregroundStyle(YapTheme.textPrimary)
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Button("Reset") {
                YapHaptics.light()
                onReset()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .accessibilityHint("Goes back to your own keyboard settings")
            .accessibilityIdentifier("studio_override_reset")
        }
    }

    private var detail: String {
        let source = active.sourceLabel.map { "Set by \($0)" } ?? "Set outside Yap"
        guard let end = active.expiresAt else { return source }
        return "\(source), until \(end.formatted(date: .omitted, time: .shortened))"
    }
}

// MARK: - Tiles, Painted

extension YapStudioPainter {
    /// A few of the keys, the first of `letters` in the middle.
    func drawDetail(of letters: [String], in size: CGSize, isPressed: Bool, context: inout GraphicsContext) {
        guard let focus = letters.first.flatMap(snapshot.key(typing:)) else { return }
        var context = context
        let scale: CGFloat = letters.count > 1 ? 0.76 : 1.1
        context.translateBy(x: size.width / 2, y: size.height * (isPressed ? 0.74 : 0.5))
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -focus.visualFrame.midX, y: -focus.visualFrame.midY)
        let moment = YapStudioMoment(pressed: isPressed ? focus.id : nil)
        for letter in letters {
            guard let key = snapshot.key(typing: letter) else { continue }
            drawKey(key, in: &context, moment: moment)
        }
        drawCallout(in: &context, moment: moment)
    }

    /// The trail in an S across a tile, all of it as it is just as the finger arrives.
    func drawTrailSample(in size: CGSize, context: inout GraphicsContext) {
        let cap = CGRect(origin: .zero, size: size).insetBy(dx: 7, dy: 9)
        if variant.alpha.fill.alpha > 0 {
            drawCap(in: cap, finish: variant.alpha, isPressed: false, letterRow: 1, context: &context)
        }
        let geometry = YapGlideTrailGeometry(lifetime: look.trail.lifetime)
        geometry.reducesMotion = true
        let steps = 40
        for step in 0...steps {
            let share = Double(step) / Double(steps)
            geometry.append(
                CGPoint(
                    x: size.width * (0.16 + 0.68 * share), y: size.height * (0.5 + 0.2 * sin(share * 2 * .pi))
                ),
                at: share * geometry.lifetime * 0.96
            )
        }
        geometry.update(style: look.trail, now: geometry.lifetime * 0.96)
        draw(geometry, in: &context)
    }
}

// MARK: - Names

extension CaseIterable where Self: Hashable {
    /// Every choice, after "as the theme has it".
    static var orNone: [Self?] { [nil] + allCases.map(Optional.some) }
}

extension YapKeycapProfile {
    var studioTitle: String {
        switch self {
        case .flatGlass: return "Flat Glass"
        case .sculptedBevel: return "Sculpted Bevel"
        case .pbtDish: return "PBT Dish"
        case .hairline: return "Hairline"
        }
    }
}

extension YapLegendFontPack {
    var studioTitle: String {
        switch self {
        case .system: return "System"
        case .monospaced: return "Monospaced"
        case .rounded: return "Rounded"
        case .serif: return "Serif"
        case .condensedDIN: return "Condensed DIN"
        }
    }
}

extension YapLegendStyle {
    var studioTitle: String {
        switch self {
        case .centered: return "Center"
        case .sidePrint: return "Side Print"
        case .cherryTopLeft: return "Top Left"
        case .bottomCenter: return "Bottom"
        case .graduatedBlank: return "Graduated Blank"
        }
    }
}

extension YapSubLegendDensity {
    var studioTitle: String {
        switch self {
        case .never: return "Never"
        case .onHold: return "While Held"
        case .always: return "Always"
        }
    }
}

extension YapLegendCaseBehavior {
    var studioTitle: String {
        switch self {
        case .alwaysCapitals: return "Always Capitals"
        case .caseReactive: return "Follows Shift"
        case .smallCaps: return "Small Caps"
        }
    }
}

extension YapArtisanSlot {
    var studioTitle: String {
        switch self {
        case .return: return "Return"
        case .space: return "Space"
        case .mic: return "Microphone"
        }
    }
}

extension YapArtisanMaterial {
    var studioTitle: String {
        switch self {
        case .none: return "None"
        case .knurledBrass: return "Knurled Brass"
        case .resin: return "Resin"
        case .shutterButton: return "Shutter Button"
        }
    }
}

extension YapReactiveInk {
    var studioTitle: String {
        switch self {
        case .none: return "Off"
        case .inkBleed: return "Ink Bleed"
        case .lampAfterglow: return "Lamp Afterglow"
        case .phosphorDecay: return "Phosphor Decay"
        }
    }
}

extension YapEngravedSpacebar.Mode {
    var studioTitle: String {
        switch self {
        case .blank: return "Blank"
        case .customText: return "Your Words"
        case .language: return "Language"
        case .liveVUHairline: return "Live Voice Line"
        }
    }
}

extension YapKeyCalloutStyle {
    var studioTitle: String {
        switch self {
        case .balloon: return "Balloon"
        case .roundLoupe: return "Round Loupe"
        case .splitFlap: return "Split-Flap"
        case .nixie: return "Nixie"
        case .noneDeepTravel: return "None, Deep Travel"
        }
    }
}

extension YapSuggestionBarDress {
    var studioTitle: String {
        switch self {
        case .pills: return "Pills"
        case .underlines: return "Underlines"
        case .embossedLabelMaker: return "Label Maker"
        }
    }
}

extension YapVoiceKeyBlend.Posture {
    var studioTitle: String {
        switch self {
        case .voiceOnly: return "Voice-Only"
        case .reed: return "Reed"
        case .fullQwerty: return "Full Keyboard"
        }
    }
}

extension YapBottomRowSlot {
    var studioTitle: String {
        switch self {
        case .comma: return "Comma"
        case .period: return "Period"
        case .at: return "@"
        case .slash: return "Slash"
        case .emoji: return "Emoji"
        case .undo: return "Undo"
        case .snippet: return "Snippet"
        case .radialPunctuation: return "Radial Punctuation"
        case .timestamp: return "Timestamp"
        }
    }
}

extension YapWaveformInstrument {
    var studioTitle: String {
        switch self {
        case .vuNeedle: return "VU Needle"
        case .ledLadder: return "LED Ladder"
        case .dotMatrix: return "Dot Matrix"
        case .oscilloscope: return "Oscilloscope"
        case .spinningPlatter: return "Spinning Platter"
        }
    }
}

extension YapSelectionPill {
    var studioTitle: String {
        switch self {
        case .cut: return "Cut"
        case .copy: return "Copy"
        case .cycleCase: return "Change Case"
        case .bold: return "Bold"
        case .inlineCode: return "Inline Code"
        case .quote: return "Quote"
        case .bulletList: return "Bulleted List"
        case .checklist: return "Checklist"
        case .cleanLinks: return "Clean Links"
        case .speakEdit: return "Speak an Edit"
        }
    }
}

extension YapKeyboardGesture {
    var studioTitle: String {
        switch self {
        case .spaceUp: return "Flick Up on Space"
        case .spaceDown: return "Flick Down on Space"
        case .spaceDoubleTap: return "Double-Tap Space"
        case .deleteUp: return "Flick Up on Delete"
        case .deleteDown: return "Flick Down on Delete"
        case .returnHold: return "Hold Return"
        case .returnSlideUp: return "Slide Up on Return"
        case .twoFingerTap: return "Two-Finger Tap"
        case .twoFingerDoubleTap: return "Two-Finger Double-Tap"
        case .shiftFlickUp: return "Flick Up on Shift"
        }
    }
}

extension YapGestureAction {
    var studioTitle: String {
        switch self {
        case .undo: return "Undo"
        case .redo: return "Redo"
        case .paste: return "Paste"
        case .cycleCase: return "Change Case"
        case .mic: return "Start Dictation"
        case .drawer: return "Open Drawer"
        case .dismiss: return "Hide Keyboard"
        case .deleteSentence: return "Delete Sentence"
        case .restoreSentence: return "Restore Sentence"
        case .insertNewline: return "New Line"
        case .none: return "As Usual"
        }
    }
}

extension YapKeyZone {
    var studioTitle: String {
        switch self {
        case .alphas: return "Letters"
        case .space: return "Space"
        case .return: return "Return"
        case .delete: return "Delete"
        case .modifiers: return "Shift & 123"
        }
    }
}

extension YapVoiceModifierKey {
    var studioTitle: String {
        switch self {
        case .shift: return "Hold Shift"
        case .numbers: return "Hold 123"
        case .code: return "Hold Code"
        case .emoji: return "Hold Emoji"
        }
    }
}

extension YapVoiceModifierEffect {
    var studioTitle: String {
        switch self {
        case .titleCase: return "Title Case"
        case .literalDigits: return "Digits"
        case .spokenSymbols: return "Code Symbols"
        case .emojiNames: return "Emoji by Name"
        case .none: return "Nothing"
        }
    }
}

extension YapLandingStyle {
    var studioTitle: String {
        switch self {
        case .allAtOnce: return "All at Once"
        case .wordByWordTick: return "Word by Word"
        case .proofStrip: return "Proof Strip"
        }
    }
}

extension YapMicCapPersonality {
    var studioTitle: String {
        switch self {
        case .recButton: return "Record Button"
        case .shutterRelease: return "Shutter Release"
        case .warmthLampRing: return "Warm Lamp Ring"
        }
    }
}
