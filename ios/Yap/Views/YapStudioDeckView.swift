import SwiftUI
import YapCore

/// Keyboard Studio → Ergonomics, Reed & Layouts: how much of the screen is keyboard, which
/// letters are where, and how the keys sit under a thumb.
struct YapStudioErgonomicsView: View {
    var body: some View {
        YapStudioHost { YapStudioErgonomicsPage(session: $0) }
    }
}

private struct YapStudioErgonomicsPage: View {
    @ObservedObject var session: YapStudioSession
    @EnvironmentObject private var model: YapAppModel
    @State private var isCalibrating = false
    @State private var pinnedText = ""

    private var layout: YapKeyLayoutOptions { session.customization.layout }

    var body: some View {
        YapStudioPage(title: "Ergonomics, Reed & Layouts", session: session, followsBlend: true) {
            reedSection
            lettersSection
            reachSection
            rowSection
            spaceSection
        }
        .yapSettingsPage()
        .fullScreenCover(isPresented: $isCalibrating) {
            YapThumbArcCalibratorView(session: session)
        }
    }

    // MARK: - Reed and the blend

    /// Where Reed is on the slider: the middle of its part.
    private static let reedBlend = 0.5

    private var blend: Double { session.customization.fusion.blend(for: model.keyboardPreferences.defaultDeckMode) }
    private var posture: YapVoiceKeyBlend.Posture { YapVoiceKeyBlend.posture(blend) }
    private var isReed: Bool { session.customization.fusion.blend != nil && posture == .reed }

    private var reedSection: some View {
        Section {
            Toggle(isOn: Binding(
                get: { isReed },
                set: { isOn in session.change { $0.fusion.blend = isOn ? Self.reedBlend : nil } }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Reed One-Row Mode")
                    Text("One row of keys. Most of your screen back.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .yapSettingRow("studio_reed")

            VStack(alignment: .leading, spacing: 4) {
                LabeledContent(
                    "Voice and Keys", value: session.customization.fusion.blend == nil ? "Follows Keyboard Mode" : posture.studioTitle
                )
                .accessibilityHidden(true)
                Slider(value: Binding(
                    get: { blend },
                    set: { position in
                        let before = posture
                        session.change(isContinuous: true) { $0.fusion.blend = position }
                        if YapVoiceKeyBlend.posture(position) != before { YapHaptics.light() }
                    }
                ), in: 0...1) { isEditing in
                    if !isEditing { session.flush() }
                }
                .accessibilityLabel("Voice and Keys")
                .accessibilityValue(posture.studioTitle)
                HStack {
                    Text("Voice-Only")
                    Spacer()
                    Text("Reed")
                    Spacer()
                    Text("Full QWERTY")
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            }
            .padding(.vertical, 2)
            .yapSettingRow("studio_blend")

            if session.customization.fusion.blend != nil {
                Button("Follow Keyboard Mode") { session.change { $0.fusion.blend = nil } }
            }
        } footer: {
            Text("Reed opens the full keyboard by itself wherever every character counts, as in passwords, addresses and codes, and comes back after.")
        }
    }

    // MARK: - Letters

    private var lettersSection: some View {
        Section {
            YapStudioPicker("Letter Layout", YapKeyboardAlphaLayout.allCases, selection: session.binding(\.layout.alphaLayout), name: \.title)
                .yapSettingRow("studio_letter_layout")
            YapStudioPicker("Top Row", TopRow.allCases, selection: topRow, name: \.title)
                .yapSettingRow("studio_top_row")
            if topRow.wrappedValue == .pinned {
                TextField("Pinned Keys", text: $pinnedText, prompt: Text("— … → @me"))
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .submitLabel(.done)
                    .onChange(of: pinnedText) { _, text in
                        session.change(isContinuous: true) { $0.layout.extraRows = [.pinned(Self.keys(in: text))] }
                    }
                    .onSubmit { session.flush() }
            }
        } header: {
            Text("Letters")
        } footer: {
            if topRow.wrappedValue == .pinned {
                Text("Up to \(YapExtraKeyRow.maximumPinnedKeys) keys with a space between them. Each types all of its text.")
            } else if layout.alphaLayout == .ortholinear {
                Text("Ortholinear is QWERTY in straight columns, with no stagger from row to row.")
            }
        }
        .onAppear { pinnedText = Self.pinned(in: layout).joined(separator: " ") }
    }

    private enum TopRow: String, CaseIterable {
        case none, number, programmer, terminal, pinned

        var title: String {
            switch self {
            case .none: return "None"
            case .number: return "Number Row"
            case .programmer: return "Programmer Row"
            case .terminal: return "Terminal Row"
            case .pinned: return "Pinned Keys"
            }
        }
    }

    /// The number row is kept with the keyboard's ergonomics and the others with the layout.
    /// Only one of them is up at a time.
    private var topRow: Binding<TopRow> {
        Binding(
            get: {
                switch layout.extraRows.first {
                case .programmer: return .programmer
                case .terminal: return .terminal
                case .pinned: return .pinned
                case nil: return session.showsNumberRow ? .number : .none
                }
            },
            set: { row in
                session.setNumberRow(row == .number)
                session.change {
                    switch row {
                    case .none, .number: $0.layout.extraRows = []
                    case .programmer: $0.layout.extraRows = [.programmer]
                    case .terminal: $0.layout.extraRows = [.terminal]
                    case .pinned: $0.layout.extraRows = [.pinned(Self.keys(in: pinnedText))]
                    }
                }
            }
        )
    }

    private static func pinned(in layout: YapKeyLayoutOptions) -> [String] {
        if case .pinned(let keys)? = layout.extraRows.first { return keys }
        return ["—", "…", "•", "→"]
    }

    private static func keys(in text: String) -> [String] {
        text.split(whereSeparator: \.isWhitespace).prefix(YapExtraKeyRow.maximumPinnedKeys)
            .map { String($0.prefix(YapExtraKeyRow.maximumPinnedLength)) }
    }

    // MARK: - Reach

    private var reachSection: some View {
        Section {
            Button {
                isCalibrating = true
            } label: {
                HStack(spacing: 6) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Thumb Arc")
                            .foregroundStyle(YapTheme.textPrimary)
                        Text("Sweep your thumb once, and the letters bend to it")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    Text(layout.thumbArc.map { $0.hand == .right ? "Right Thumb" : "Left Thumb" } ?? "Off")
                        .foregroundStyle(.secondary)
                        .fixedSize()
                    Image(systemName: "chevron.forward")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
            }
            .yapSettingRow("studio_thumb_arc")

            Toggle(isOn: session.binding(\.layout.splitsDeck)) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Split Deck")
                    Text("Two halves, with the microphone between them")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .yapSettingRow("studio_split_deck")

            YapStudioSlider(
                title: "Keyboard Height", value: "\(Int((layout.heightScale * 100).rounded()))%",
                position: session.binding(\.layout.heightScale, isContinuous: true), range: YapKeyLayoutOptions.heightScaleRange,
                onEnd: session.flush
            )
            .yapSettingRow("studio_height")
            YapStudioSlider(
                title: "Chin-Lift", value: "\(Int(layout.chinLiftPt.rounded())) pt",
                position: session.binding(\.layout.chinLiftPt, isContinuous: true), range: YapKeyLayoutOptions.chinLiftRange,
                onEnd: session.flush
            )
            .yapSettingRow("studio_chin_lift")
            Button("Standard Height") {
                session.change {
                    $0.layout.heightScale = 1
                    $0.layout.chinLiftPt = 0
                }
            }
            .disabled(layout.heightScale == 1 && layout.chinLiftPt == 0)

            NavigationLink {
                YapStudioKeySizePage(session: session)
            } label: {
                let count = layout.keySizeBias.count
                LabeledContent("Key-Size Bias", value: count == 0 ? "Off" : count == 1 ? "1 key" : "\(count) keys")
            }
            .yapSettingRow("studio_key_size_bias")
        } header: {
            Text("Reach")
        } footer: {
            Text(reachNote)
        }
    }

    private var reachNote: String {
        if layout.splitsDeck {
            return "The deck splits on a Pro Max held upright, and on any iPhone on its side. Elsewhere the keys stay together. A split deck does not follow the Thumb Arc."
        }
        return "Chin-Lift raises the keys off the bottom of the screen. Key-Size Bias makes the letters you miss easier to hit, without moving them."
    }

    // MARK: - Space

    private var rowSection: some View {
        Section("Beside Space") {
            YapStudioPicker("Left of Space", YapBottomRowSlot.orNone, selection: session.binding(\.layout.leftOfSpace)) {
                $0?.studioTitle ?? "None"
            }
            .yapSettingRow("studio_space_slots")
            YapStudioPicker("Right of Space", YapBottomRowSlot.orNone, selection: session.binding(\.layout.rightOfSpace)) {
                $0?.studioTitle ?? "None"
            }
        }
    }

    private var hasRadialKey: Bool { layout.leftOfSpace == .radialPunctuation || layout.rightOfSpace == .radialPunctuation }

    private var spaceSection: some View {
        Section {
            YapStudioRadialEditor(key: session.binding(\.layout.radialKey, isContinuous: true))
                .yapSettingRow("studio_radial_key")
            if !hasRadialKey {
                Button("Put It Right of Space") {
                    YapHaptics.light()
                    session.change { $0.layout.rightOfSpace = .radialPunctuation }
                }
            }
            Button("Usual Marks") { session.change { $0.layout.radialKey = .default } }
                .disabled(layout.radialKey == .default)
        } header: {
            Text("Radial Punctuation Key")
        } footer: {
            Text("Tap it for the mark in the middle, or slide toward one of the eight around it and let go. Tap a mark here to change it.")
        }
    }
}

/// The nine marks where they are on the key, each one a field.
private struct YapStudioRadialEditor: View {
    @Binding var key: YapRadialPunctuationKey

    private static let reach: CGFloat = 78
    private static let places = [
        "up", "up and right", "right", "down and right", "down", "down and left", "left", "up and left"
    ]

    var body: some View {
        ZStack {
            Circle()
                .fill(Color(uiColor: .tertiarySystemFill))
                .frame(width: 2 * Self.reach + 48, height: 2 * Self.reach + 48)
            ForEach(0..<YapRadialPunctuationKey.sectorCount, id: \.self) { sector in
                let angle = Double(sector) * .pi / 4
                field(Binding(
                    get: { key.marks[sector] },
                    set: { mark in key.setMark(mark, at: sector) }
                ), label: "Mark \(Self.places[sector])")
                .offset(x: Self.reach * sin(angle), y: -Self.reach * cos(angle))
            }
            field(Binding(get: { key.center }, set: { mark in if !mark.isEmpty { key.center = mark } }), label: "Middle mark")
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
        .accessibilityElement(children: .contain)
    }

    /// Holds one character: the last one typed.
    private func field(_ mark: Binding<String>, label: String) -> some View {
        TextField(label, text: Binding(
            get: { mark.wrappedValue },
            set: { typed in
                guard let last = typed.last(where: { !$0.isWhitespace }) else { return }
                mark.wrappedValue = String(last)
            }
        ))
        .multilineTextAlignment(.center)
        .autocorrectionDisabled()
        .textInputAutocapitalization(.never)
        .font(.system(size: 21, weight: .medium))
        .frame(width: 44, height: 44)
        .background(YapTheme.surface, in: Circle())
        .overlay { Circle().strokeBorder(Color(uiColor: .separator).opacity(0.6), lineWidth: 1 / 3) }
        .accessibilityLabel(label)
    }
}

/// Which letters are easier to hit, and by how much.
private struct YapStudioKeySizePage: View {
    @ObservedObject var session: YapStudioSession

    private var bias: [String: Double] { session.customization.layout.keySizeBias }
    /// What the letters this iPhone has seen missed would have.
    private var learned: [String: Double] { YapKeySizeBias.weights(from: session.wear.accuracy) }

    var body: some View {
        YapStudioPage(title: "Key-Size Bias", session: session) {
            Section {
                VStack(spacing: 8) {
                    ForEach(Array(session.customization.layout.alphaLayout.rows.enumerated()), id: \.offset) { _, row in
                        HStack(spacing: 4) {
                            ForEach(row.filter { $0.first?.isLetter == true }, id: \.self) { letter in key(letter) }
                        }
                    }
                }
                .padding(.vertical, 6)
            } footer: {
                Text("Tap a letter to make it a little easier to hit, again for more, and once more to put it back. The keycaps stay where they are; only the line between two of them moves.")
            }
            Section {
                Button("Use What You Miss Most") {
                    YapHaptics.light()
                    session.change { $0.layout.keySizeBias = learned }
                }
                .disabled(learned.isEmpty || learned == bias)
                Button("All Keys Equal") { session.change { $0.layout.keySizeBias = [:] } }
                    .disabled(bias.isEmpty)
            } footer: {
                if learned.isEmpty {
                    Text("Yap has not seen enough of your typing yet to say which letters you miss.")
                }
            }
        }
    }

    private func key(_ letter: String) -> some View {
        let weight = bias[letter] ?? 0
        return Button {
            YapHaptics.light()
            session.change { $0.layout.keySizeBias[letter] = weight < 0.4 ? 0.5 : weight < 0.9 ? 1 : nil }
        } label: {
            Text(letter.uppercased())
                .font(.system(size: 16, weight: weight > 0 ? .semibold : .regular))
                .foregroundStyle(YapTheme.textPrimary)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(alignment: .bottom) {
                    GeometryReader { place in
                        YapTheme.accent.opacity(0.3)
                            .frame(height: place.size.height * weight)
                            .frame(maxHeight: .infinity, alignment: .bottom)
                    }
                }
                .background(Color(uiColor: .tertiarySystemFill))
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(letter.uppercased())
        .accessibilityValue(weight == 0 ? "Usual size" : "\(Int((weight * 100).rounded())) percent easier")
    }
}

// MARK: - Command Bar & Gestures

/// Keyboard Studio → Command Bar & Gestures: what is on the bar over the keys and in what
/// order, and what flicks, taps and a held Space do.
struct YapStudioCommandBarView: View {
    var body: some View {
        YapStudioHost { YapStudioCommandBarPage(session: $0) }
    }
}

private struct YapStudioCommandBarPage: View {
    @ObservedObject var session: YapStudioSession
    @EnvironmentObject private var model: YapAppModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var bar: YapCommandBarLayout { session.customization.commandBar }
    private var look: YapStudioLook { session.look(model: model, isSystemDark: colorScheme == .dark) }

    var body: some View {
        YapStudioPage(title: "Command Bar & Gestures", session: session) {
            barSection
            gestureSection
        }
        .yapSettingsPage()
    }

    private var barSection: some View {
        Section {
            NavigationLink {
                YapStudioModulesPage(session: session)
            } label: {
                LabeledContent("Modules", value: "\(bar.slots.filter(\.isOn).count) on")
            }
            .yapSettingRow("studio_modules")

            YapStudioStrip(
                title: "Waveform Instrument", options: YapWaveformInstrument.orNone,
                selection: session.binding(\.commandBar.waveform, showing: .voice), tile: CGSize(width: 104, height: 52),
                name: { $0?.studioTitle ?? "Waveform" }
            ) { instrument in
                instrumentTile(instrument)
            }
            .yapSettingRow("studio_waveform")

            Toggle(isOn: Binding(
                get: { session.customization.fusion.landing == .proofStrip },
                set: { isOn in session.change { $0.fusion.landing = isOn ? .proofStrip : .allAtOnce } }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Proof Strip")
                    Text("A dictation waits on the bar: flick down to insert it, left to throw it away")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .yapSettingRow("studio_proof_strip")

            Toggle(isOn: session.binding(\.commandBar.breathes)) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Breathing Bar")
                    Text("Slims down while you type fast, and comes back when you pause")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .yapSettingRow("studio_breathing_bar")

            NavigationLink {
                YapStudioPillsPage(session: session)
            } label: {
                LabeledContent("Selection Pills", value: "\(bar.selectionPills.count)")
            }
            .yapSettingRow("studio_selection_pills")

            NavigationLink {
                YapStudioDrawersPage(session: session)
            } label: {
                LabeledContent("Drawer Tabs", value: bar.drawerTabs.tabs(isPrivacyLocked: false).map(\.title).first.map { "\($0) first" } ?? "")
            }
            .yapSettingRow("studio_drawer_tabs")
        } header: {
            Text("Command Bar")
        }
    }

    private func instrumentTile(_ instrument: YapWaveformInstrument?) -> some View {
        let painter = YapStudioPainter(look: look)
        return TimelineView(.animation(minimumInterval: 1 / 20, paused: reduceMotion)) { timeline in
            Canvas { context, size in
                painter.drawInstrument(
                    instrument, in: CGRect(origin: .zero, size: size).insetBy(dx: 12, dy: 10), context: &context,
                    time: reduceMotion ? 0.4 : timeline.date.timeIntervalSinceReferenceDate
                )
            }
        }
        .background(painter.trayColor)
        .accessibilityHidden(true)
    }

    private var gestureSection: some View {
        Section {
            NavigationLink {
                YapStudioGesturesPage(session: session)
            } label: {
                let count = YapKeyboardGesture.allCases.filter { session.customization.gestures[$0] != .none }.count
                LabeledContent("Gesture Map", value: count == 0 ? "Off" : "\(count) set")
            }
            .yapSettingRow("studio_gesture_map")
            NavigationLink {
                YapStudioLeaderPage(session: session)
            } label: {
                LabeledContent("Space-Leader Chords", value: session.customization.spaceLeader.isEnabled ? "On" : "Off")
            }
            .yapSettingRow("studio_space_leader")
        } header: {
            Text("Power Gestures")
        } footer: {
            Text("Every key does what it always did until you give it something else to do.")
        }
    }
}

/// The bar's modules: switched on and off, and dragged into order.
private struct YapStudioModulesPage: View {
    @ObservedObject var session: YapStudioSession

    var body: some View {
        YapStudioPage(title: "Modules", session: session) {
            Section {
                ForEach(session.customization.commandBar.slots, id: \.module) { slot in
                    Toggle(slot.module.title, isOn: Binding(
                        get: { session.customization.commandBar.isOn(slot.module) },
                        set: { isOn in session.change { $0.commandBar.set(slot.module, isOn: isOn) } }
                    ))
                }
                .onMove { from, to in
                    let modules = session.customization.commandBar.slots.map(\.module)
                    guard let source = from.first else { return }
                    session.change { $0.commandBar.move(modules[source], to: to > source ? to - 1 : to) }
                }
            } footer: {
                Text("Drag to reorder. On a narrow bar the modules that matter least step aside first, and the microphone never does. Undo, Math Result and Clipboard Peek only show when they have something to offer.")
            }
        }
        .environment(\.editMode, .constant(.active))
    }
}

private struct YapStudioPillsPage: View {
    @ObservedObject var session: YapStudioSession

    private var pills: [YapSelectionPill] { session.customization.commandBar.selectionPills }

    var body: some View {
        YapStudioPage(title: "Selection Pills", session: session) {
            Section {
                ForEach(pills) { Text($0.studioTitle) }
                    .onMove { from, to in session.change { $0.commandBar.selectionPills.move(fromOffsets: from, toOffset: to) } }
                    .onDelete { offsets in session.change { $0.commandBar.selectionPills.remove(atOffsets: offsets) } }
            } header: {
                Text("On the Bar")
            } footer: {
                Text("What the bar offers while text is selected. Clean Links only shows when there is a link in it.")
            }
            let others = YapSelectionPill.allCases.filter { !pills.contains($0) }
            if !others.isEmpty {
                Section("More") {
                    ForEach(others) { pill in
                        Button {
                            session.change { $0.commandBar.selectionPills.append(pill) }
                        } label: {
                            Label(pill.studioTitle, systemImage: "plus.circle.fill")
                        }
                        .accessibilityHint("Adds it to the bar")
                    }
                }
            }
        }
        .environment(\.editMode, .constant(.active))
    }
}

private struct YapStudioDrawersPage: View {
    @ObservedObject var session: YapStudioSession

    private var tabs: YapDrawerTabLayout { session.customization.commandBar.drawerTabs }

    var body: some View {
        YapStudioPage(title: "Drawer Tabs", session: session) {
            Section {
                ForEach(tabs.all) { drawer in
                    Toggle(isOn: Binding(
                        get: { !tabs.isHidden(drawer) },
                        set: { isOn in session.change { $0.commandBar.drawerTabs.setHidden(!isOn, drawer) } }
                    )) {
                        Label(drawer.title, systemImage: drawer.symbolName)
                    }
                }
                .onMove { from, to in
                    let all = tabs.all
                    guard let source = from.first else { return }
                    session.change { $0.commandBar.drawerTabs.move(all[source], to: to > source ? to - 1 : to) }
                }
            } footer: {
                Text("Drag to reorder. Privacy Lock puts the Clipboard and Stickers away, and there is always one tab.")
            }
        }
        .environment(\.editMode, .constant(.active))
    }
}

/// What each gesture does.
private struct YapStudioGesturesPage: View {
    @ObservedObject var session: YapStudioSession

    private static let groups: [(title: String, gestures: [YapKeyboardGesture])] = [
        ("Space", [.spaceUp, .spaceDown, .spaceDoubleTap]),
        ("Delete", [.deleteUp, .deleteDown]),
        ("Return & Shift", [.returnHold, .returnSlideUp, .shiftFlickUp]),
        ("Two Fingers", [.twoFingerTap, .twoFingerDoubleTap])
    ]

    private var map: YapGestureMapConfig { session.customization.gestures }

    var body: some View {
        YapStudioPage(title: "Gesture Map", session: session) {
            Section {
                Button("Use the Suggested Map") {
                    YapHaptics.light()
                    session.change { $0.gestures = .suggested }
                }
                .disabled(map == .suggested)
                Button("Clear All") { session.change { $0.gestures = YapGestureMapConfig() } }
                    .disabled(map.isEmpty)
            } footer: {
                Text("Suggested: flick up on Delete to take out a sentence and down to bring it back, tap with two fingers to undo, and slide up on Return for a new line where Return sends.")
            }
            ForEach(Self.groups, id: \.title) { group in
                Section(group.title) {
                    ForEach(group.gestures) { gesture in
                        YapStudioPicker(gesture.studioTitle, YapGestureAction.allCases, selection: Binding(
                            get: { map[gesture] },
                            set: { action in session.change { $0.gestures[gesture] = action } }
                        ), name: \.studioTitle)
                    }
                }
            }
        }
    }
}

/// Hold Space, slide to a letter, let go.
private struct YapStudioLeaderPage: View {
    @ObservedObject var session: YapStudioSession
    @EnvironmentObject private var model: YapAppModel

    private enum Kind: Hashable {
        case email, address, timestamp, text
        case snippet(UUID)
    }

    private var leader: YapSpaceLeaderConfig { session.customization.spaceLeader }
    private var letters: [String] { leader.bindings.keys.sorted() }
    private var snippets: [YapSnippet] { model.settings.activeSnippets }

    var body: some View {
        YapStudioPage(title: "Space-Leader Chords", session: session) {
            Section {
                Toggle("Space-Leader Chords", isOn: session.binding(\.spaceLeader.isEnabled))
            } footer: {
                Text("Hold Space, slide up to a letter and let go: Yap types what the letter stands for. Sliding along Space still moves the cursor.")
            }
            Section("Letters") {
                ForEach(letters, id: \.self) { letter in row(letter) }
                    .onDelete { offsets in
                        let gone = offsets.map { letters[$0] }
                        session.change { config in gone.forEach { config.spaceLeader.bind($0, to: nil) } }
                    }
                Menu {
                    ForEach("abcdefghijklmnopqrstuvwxyz".map(String.init).filter { leader.bindings[$0] == nil }, id: \.self) { letter in
                        Button(letter.uppercased()) { session.change { $0.spaceLeader.bind(letter, to: .text("")) } }
                    }
                } label: {
                    Label("Add a Letter", systemImage: "plus")
                }
            }
            Section {
                TextField("Email", text: Binding(get: { session.savedEmail }, set: { session.setSavedEmail($0) }), prompt: Text("Email address"))
                    .keyboardType(.emailAddress)
                    .textContentType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                TextField("Address", text: session.binding(\.spaceLeader.address, isContinuous: true), prompt: Text("Postal address"), axis: .vertical)
                    .textContentType(.fullStreetAddress)
                    .lineLimit(1...4)
            } header: {
                Text("Yours")
            } footer: {
                Text("What Email and Address type. Kept on this iPhone.")
            }
        }
    }

    private func row(_ letter: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker(selection: kind(of: letter)) {
                Text("Email").tag(Kind.email)
                Text("Address").tag(Kind.address)
                Text("Date & Time").tag(Kind.timestamp)
                Text("Text").tag(Kind.text)
                ForEach(snippets) { snippet in
                    Text(snippet.label.isEmpty ? snippet.trigger : snippet.label).tag(Kind.snippet(snippet.id))
                }
                // One that was deleted since still has to be something the picker can show.
                if case .snippet(let id)? = leader.bindings[letter], !snippets.contains(where: { $0.id == id }) {
                    Text("Deleted Snippet").tag(Kind.snippet(id))
                }
            } label: {
                Text(letter.uppercased())
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .frame(width: 30, height: 32)
                    .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .accessibilityLabel("Space, then \(letter.uppercased())")
            }
            if case .text(let text)? = leader.bindings[letter] {
                TextField("Text for \(letter.uppercased())", text: Binding(
                    get: { text },
                    set: { typed in session.change(isContinuous: true) { $0.spaceLeader.bind(letter, to: .text(typed)) } }
                ), prompt: Text("What to type"), axis: .vertical)
                .lineLimit(1...3)
            }
        }
    }

    private func kind(of letter: String) -> Binding<Kind> {
        Binding(
            get: {
                switch leader.bindings[letter] {
                case .email: return .email
                case .address: return .address
                case .timestamp: return .timestamp
                case .snippet(let id): return .snippet(id)
                case .text, nil: return .text
                }
            },
            set: { kind in
                let binding: YapLeaderBinding
                switch kind {
                case .email: binding = .email
                case .address: binding = .address
                case .timestamp: binding = .timestamp
                case .text: binding = .text("")
                case .snippet(let id): binding = .snippet(id)
                }
                session.change { $0.spaceLeader.bind(letter, to: binding) }
            }
        )
    }
}
