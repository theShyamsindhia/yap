import SwiftUI
import UIKit
import YapCore

// The camera's bottom deck, in each of the three housings. All three are wired to the same
// camera: the same modes, the same lens stops from `YapCameraLensPlanner`, the same
// shutter, Flip and last capture. Only how they are drawn differs.
//
//   Monolith Disc   mode pills with a lamp, a machined lens dial round the white shutter,
//                   the status and the last capture on its left, the lens and Flip on its right
//   TE Composer     a strip of black glass, four mode pads, a block of lens keys, the
//                   orange shutter, the last capture in a pocket, Flip
//   Alabaster       the lenses on a frosted strip over the picture, mode pills, a
//                   dot-matrix counter, the halo shutter, the last capture, Flip

// MARK: - State

/// What the camera is doing, as a deck's status lamp says it.
enum YapCameraDeckStatus: Equatable {
    case ready
    case saving
    case saved
    /// Set to Video and not recording.
    case standby
    case recording
    /// No camera to take anything with.
    case offline

    var legend: String {
        switch self {
        case .ready: return "Ready"
        case .saving: return "Saving"
        case .saved: return "Saved"
        case .standby: return "Stby"
        case .recording: return "Rec"
        case .offline: return "No Cam"
        }
    }

    var lamp: Color {
        switch self {
        case .ready: return YapDeckInk.green
        case .saving: return YapDeckInk.amber
        case .saved: return YapDeckInk.green
        case .standby: return YapDeckInk.amber
        case .recording: return YapDeckInk.red
        case .offline: return YapDeckInk.amber
        }
    }

    var isLit: Bool {
        self != .offline
    }
}

/// Everything a camera deck shows. Made by the camera screen from the camera itself.
struct YapCameraDeckState {
    var deck: YapDeck
    var mode: YapCameraMode
    var media: YapCaptureMedia
    var status: YapCameraDeckStatus
    var recordingStartedAt: Date?
    /// A photo is being taken or saved: the shutter is down.
    var isBusy: Bool
    /// There is a camera to work: the shutter, the lenses and Flip do something.
    var isOperable: Bool
    var isBackCamera: Bool
    var lenses: [YapCameraLensOption]
    var zoomSetup: YapCameraZoomSetup
    var rawZoom: Double
    /// `24MM · 4K`.
    var readout: String
    /// How many photos and clips this visit to the camera has taken.
    var count: Int
    var last: YapVisualMoment?
    /// The microphone's level, when Yap is listening: the strip of the sampler shows it.
    var levels: [Double]
    /// The deck's width, and the room under it the home indicator needs.
    var width: CGFloat
    var bottomInset: CGFloat

    var isRecording: Bool {
        status == .recording
    }

    var activeLensID: String? {
        zoomSetup.activeLensID(forRawZoom: rawZoom)
    }

    var dial: YapLensDial {
        YapLensDial(options: lenses)
    }

    /// `1×`, `1.4×`: the zoom as it is right now.
    var zoomLabel: String {
        guard isBackCamera else { return "Front" }
        guard !lenses.isEmpty else { return "1×" }
        let factor = YapCameraLensPlanner.displayFactor(forRawZoom: rawZoom, wideRawFactor: zoomSetup.wideRawFactor)
        return YapCameraLensPlanner.formattedZoom(factor, isSelected: true)
    }
}

struct YapCameraDeckActions {
    var shutter: () -> Void
    var setMode: (YapCameraMode) -> Void
    var selectLens: (YapCameraLensOption) -> Void
    /// The lens dial was turned to this zoom, as the device counts it.
    var zoom: (Double) -> Void
    var flip: () -> Void
    var openLast: () -> Void
}

/// The camera's bottom deck in the chosen housing.
struct YapCameraDeck: View {
    let state: YapCameraDeckState
    let actions: YapCameraDeckActions

    var body: some View {
        Group {
            switch state.deck.style {
            case .monolith: YapCameraMonolithDeck(state: state, actions: actions)
            case .teComposer: YapCameraTEDeck(state: state, actions: actions)
            case .alabaster: YapCameraAlabasterDeck(state: state, actions: actions)
            }
        }
        .yapDeckSurface(state.deck)
        .animation(.easeOut(duration: 0.16), value: state.mode)
        .animation(.easeOut(duration: 0.16), value: state.status)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("camera_deck")
    }
}

// MARK: - Shared Pieces

/// `REC 0:14` while a clip is recording, counted from when it began; otherwise the status.
private struct YapCameraStatusLegend: View {
    let state: YapCameraDeckState
    var size: CGFloat = 9.5
    var color: Color

    var body: some View {
        Group {
            if state.isRecording, let since = state.recordingStartedAt {
                TimelineView(.periodic(from: since, by: 0.5)) { context in
                    YapDeckLegend(
                        "Rec \(YapCameraReadout.clock(context.date.timeIntervalSince(since)))",
                        size: size, color: color, weight: .semibold
                    )
                }
            } else {
                YapDeckLegend(state.status.legend, size: size, color: color, weight: .semibold)
            }
        }
        .accessibilityIdentifier("camera_status")
    }
}

/// The shutter as a button, whatever it looks like.
private struct YapCameraShutterButton<Label: View>: View {
    let state: YapCameraDeckState
    let action: () -> Void
    @ViewBuilder var label: Label

    var body: some View {
        Button(action: action) {
            label
        }
        .buttonStyle(YapDeckPressStyle())
        .disabled(!state.isOperable)
        .accessibilityLabel(title)
        .accessibilityHint(state.media == .photo ? "Saves a \(state.mode.accessibilityTitle.lowercased()) photo" : "")
        .accessibilityIdentifier("camera_shutter_button")
    }

    private var title: String {
        switch (state.media, state.isRecording) {
        case (.photo, _): return "Take Photo"
        case (.video, false): return "Start Recording"
        case (.video, true): return "Stop Recording"
        }
    }
}

/// The last photo or clip taken, as a button that opens it. Empty until there is one.
private struct YapCameraLastCapture<Shape: InsettableShape>: View {
    let state: YapCameraDeckState
    let action: () -> Void
    let width: CGFloat
    let height: CGFloat
    let radius: CGFloat
    let shape: Shape

    var body: some View {
        if let last = state.last {
            Button(action: action) {
                YapDeckVisualThumb(moment: last, width: width, height: height, radius: radius, showsDuration: false)
                    .clipShape(shape)
                    .contentShape(shape)
            }
            .buttonStyle(YapDeckPressStyle())
            .accessibilityLabel(last.isVideo ? "Last Clip" : "Last Photo")
            .accessibilityHint("Shows it, with its caption, the cover switch and Delete")
            .accessibilityIdentifier("camera_last_capture")
        } else {
            shape
                .fill(state.deck.dark ? Color.white.opacity(0.05) : Color.black.opacity(0.06))
                .frame(width: width, height: height)
                .overlay(
                    Image(systemName: state.media == .video ? "video" : "photo")
                        .font(.system(size: min(width, height) * 0.3, weight: .medium))
                        .foregroundStyle(state.deck.engrave.opacity(0.7))
                )
                .accessibilityHidden(true)
        }
    }
}

private extension View {
    /// What the mode switch says to VoiceOver and to a test.
    func yapCameraMode(_ mode: YapCameraMode, isSelected: Bool) -> some View {
        accessibilityLabel(mode.accessibilityTitle)
            .accessibilityAddTraits(isSelected ? [.isSelected] : [])
            .accessibilityIdentifier("camera_mode_\(mode.rawValue)")
    }

    func yapCameraLens(_ option: YapCameraLensOption, isActive: Bool, value: String) -> some View {
        accessibilityLabel("\(option.label) times zoom")
            .accessibilityValue(isActive ? value : "")
            .accessibilityAddTraits(isActive ? [.isSelected] : [])
            .accessibilityIdentifier("camera_lens_\(option.label)")
    }
}

private extension YapCameraMode {
    var deckSymbol: String {
        switch self {
        case .whiteboard: return "scribble.variable"
        case .slide: return "play.rectangle"
        case .moment: return "sparkles"
        case .cover: return "square.stack"
        }
    }
}

// MARK: - C · Monolith Disc

private struct YapCameraMonolithDeck: View {
    let state: YapCameraDeckState
    let actions: YapCameraDeckActions

    private var d: YapDeck { state.deck }

    var body: some View {
        // The dial gives way before the columns beside it do, on a narrower iPhone.
        let column: CGFloat = 92
        let dialSize = min(170, max(132, state.width - 28 - column * 2 - 8))
        VStack(spacing: 0) {
            modePills
            ZStack {
                HStack(alignment: .center) {
                    VStack(spacing: 10) {
                        HStack(spacing: 6) {
                            YapDeckLED(deck: d, color: state.status.lamp, on: state.status.isLit, size: 5)
                            YapCameraStatusLegend(state: state, color: d.ink)
                        }
                        ZStack {
                            Circle().fill(d.well).frame(width: 62, height: 62)
                                .overlay(
                                    Circle().strokeBorder(
                                        LinearGradient(colors: [Color.black.opacity(0.7), Color.white.opacity(0.1)], startPoint: .top, endPoint: .bottom),
                                        lineWidth: 1)
                                )
                            YapCameraLastCapture(
                                state: state, action: actions.openLast, width: 52, height: 52, radius: 26, shape: Circle()
                            )
                        }
                        YapDeckLegend(YapCameraReadout.counter(state.count), size: 8.5, color: d.engrave, weight: .semibold)
                            .accessibilityLabel("\(state.count) taken")
                            .accessibilityIdentifier("camera_counter")
                    }
                    .frame(width: column)
                    Spacer(minLength: 0)
                    VStack(spacing: 10) {
                        YapDeckLegend(state.readout, size: 9.5, color: d.ink, weight: .semibold)
                            .accessibilityIdentifier("camera_readout")
                        YapDeckRoundKey(
                            deck: d,
                            key: YapDeckKey(
                                id: "camera_flip_button", label: "Flip", symbol: "arrow.triangle.2.circlepath",
                                lampOn: !state.isBackCamera,
                                isEnabled: state.isOperable && !state.isRecording,
                                accessibilityLabel: state.isBackCamera ? "Switch to Front Camera" : "Switch to Back Camera",
                                action: actions.flip
                            ),
                            size: 52, legendSize: 8.5
                        )
                    }
                    .frame(width: column)
                }
                YapCameraLensDial(state: state, actions: actions, size: dialSize)
            }
            .padding(.top, 12)
        }
        .padding(.horizontal, 14)
        .padding(.top, 14)
        .padding(.bottom, state.bottomInset + 6)
        .background(
            UnevenRoundedRectangle(topLeadingRadius: 26, topTrailingRadius: 26, style: .continuous)
                .fill(d.chassis)
                .overlay(
                    UnevenRoundedRectangle(topLeadingRadius: 26, topTrailingRadius: 26, style: .continuous)
                        .strokeBorder(
                            LinearGradient(colors: [Color.white.opacity(0.16), .clear], startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.2)),
                            lineWidth: 1)
                )
                .shadow(color: .black.opacity(0.55), radius: 14, y: -4)
                .ignoresSafeArea(.container, edges: .bottom)
        )
    }

    /// Four recessed pills, the one in use with its lamp lit.
    private var modePills: some View {
        HStack(spacing: 6) {
            ForEach(YapCameraMode.allCases) { mode in
                let isSelected = mode == state.mode
                Button {
                    actions.setMode(mode)
                } label: {
                    HStack(spacing: 6) {
                        YapDeckLED(deck: d, color: YapDeckInk.orange, on: isSelected, size: 4.5)
                        YapDeckLegend(mode.title, size: 8.5, color: isSelected ? d.ink : d.engrave, weight: .semibold)
                            .minimumScaleFactor(0.8)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 30)
                    .background(
                        Capsule().fill(
                            LinearGradient(colors: [d.keyTop, d.keyBottom], startPoint: .top, endPoint: .bottom))
                            .padding(2)
                            .background(Capsule().fill(d.well))
                    )
                    .overlay(
                        Capsule().strokeBorder(
                            LinearGradient(colors: [Color.black.opacity(0.7), Color.white.opacity(0.1)], startPoint: .top, endPoint: .bottom),
                            lineWidth: 1)
                    )
                    // Tall enough for a finger, drawn as slim as the pill is.
                    .padding(.vertical, 7)
                    .contentShape(Rectangle())
                }
                .buttonStyle(YapDeckPressStyle())
                .disabled(state.isRecording)
                .padding(.vertical, -7)
                .yapCameraMode(mode, isSelected: isSelected)
            }
        }
    }
}

/// The shutter dial: every lens engraved round its upper half, an orange index that says
/// where the zoom is, and the white hub in its middle that is the shutter.
///
/// A touch on a lens goes to it. A finger going round the dial turns the index with it,
/// zooming between the lenses, with a click as it passes each one; let go near a lens and
/// the index settles on it.
private struct YapCameraLensDial: View {
    let state: YapCameraDeckState
    let actions: YapCameraDeckActions
    let size: CGFloat

    /// Where the index has been turned to, while a finger is turning it.
    @State private var turnedTo: Double?
    @State private var drag: YapRotaryDrag?
    @State private var indexAtStart: Double = 0
    @State private var touchAngle: Double = 0
    @State private var hasTurned = false
    @State private var isIgnoring = false
    @State private var click = UIImpactFeedbackGenerator(style: .light)

    private var d: YapDeck { state.deck }

    /// A finger has to turn this far before it is a turn and not a touch.
    private static let turnThreshold = 3.0

    var body: some View {
        let dial = state.dial
        let r = size / 2
        let well = size * 80 / 170
        let hub = size * 66 / 170
        let index = turnedTo ?? dial.angle(forRawZoom: state.rawZoom)
        let activeID = state.activeLensID
        ZStack {
            Circle().fill(Color.black)
                .overlay(
                    Circle().strokeBorder(
                        LinearGradient(colors: [Color.black, Color.white.opacity(0.16)], startPoint: .top, endPoint: .bottom),
                        lineWidth: 1.25)
                )
            Circle()
                .fill(LinearGradient(colors: [Color(hex: 0x2B2B2C), Color(hex: 0x1A1A1B)], startPoint: .top, endPoint: .bottom))
                .padding(4)
                .overlay(
                    Circle()
                        .strokeBorder(
                            LinearGradient(colors: [Color.white.opacity(0.18), Color.white.opacity(0.02)], startPoint: .top, endPoint: .bottom),
                            lineWidth: 1)
                        .padding(4)
                )
            Canvas { ctx, canvas in
                let face = YapDeckDial(ctx: ctx, centre: CGPoint(x: canvas.width / 2, y: canvas.height / 2))
                // The knurled edge: fine cuts all the way round.
                for i in 0..<180 {
                    face.tick(Double(i) * 2, from: r - 5.5, to: r - 2.5, Color.white.opacity(i % 2 == 0 ? 0.13 : 0.05), width: 0.8)
                }
                for i in 0..<90 {
                    let a = Double(i) * 4 - 178
                    let near = dial.stops.contains { abs($0.angle - a) < 2.1 }
                    // The lens under the index has the orange index instead of a white stop.
                    if abs(index - a) < 2.1 { continue }
                    face.tick(a, from: r - (near ? 15 : 11), to: r - 7, Color.white.opacity(near ? 0.85 : 0.2), width: near ? 1.4 : 1)
                }
                if !dial.isEmpty {
                    face.tick(index, from: r - 19, to: r - 5, YapDeckInk.orange, width: 2.2)
                }
            }
            ForEach(dial.stops) { stop in
                let a = (stop.angle - 90) * .pi / 180
                Text(stop.label)
                    .font(.deckMono(9.5, .semibold))
                    .foregroundStyle(stop.id == activeID ? YapDeckInk.orange : d.engrave)
                    .fixedSize()
                    .offset(x: (r - 28) * CGFloat(cos(a)), y: (r - 28) * CGFloat(sin(a)))
                    .accessibilityHidden(true)
            }
            YapDeckLegend(state.isBackCamera ? "Lens" : "Front", size: 7, color: d.engrave.opacity(0.9))
                .offset(y: r - 22)
                .accessibilityHidden(true)
        }
        .frame(width: size, height: size)
        .contentShape(Circle())
        .gesture(turning(dial))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Lens")
        .accessibilityValue(state.zoomLabel)
        .accessibilityAdjustableAction { direction in
            step(direction == .increment ? 1 : -1)
        }
        .accessibilityIdentifier("camera_lens_dial")
        .overlay { lensTargets(dial, radius: r) }
        .overlay {
            ZStack {
                Circle().fill(Color.black).frame(width: well, height: well)
                    .overlay(
                        Circle().strokeBorder(
                            LinearGradient(colors: [Color.black, Color.white.opacity(0.18)], startPoint: .top, endPoint: .bottom),
                            lineWidth: 1)
                    )
                YapCameraShutterButton(state: state, action: actions.shutter) {
                    ZStack {
                        Circle()
                            .fill(RadialGradient(colors: [Color.white, Color(hex: 0xE6E6E2)], center: .center, startRadius: 6, endRadius: hub * 0.55))
                            .frame(width: hub, height: hub)
                            .shadow(color: Color.white.opacity(0.36), radius: 12)
                            .scaleEffect(state.isBusy ? 0.9 : 1)
                        if state.isRecording {
                            RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                                .fill(LinearGradient(colors: [Color(red: 1, green: 0.3, blue: 0.27), YapDeckInk.red], startPoint: .top, endPoint: .bottom))
                                .frame(width: hub * 0.35, height: hub * 0.35)
                                .transition(.scale(scale: 0.6).combined(with: .opacity))
                        } else if state.media == .video {
                            Circle()
                                .fill(LinearGradient(colors: [Color(red: 1, green: 0.3, blue: 0.27), YapDeckInk.red], startPoint: .top, endPoint: .bottom))
                                .frame(width: hub * 0.42, height: hub * 0.42)
                                .transition(.scale(scale: 0.6).combined(with: .opacity))
                        }
                    }
                    .frame(width: well, height: well)
                    .contentShape(Circle())
                }
            }
            .animation(.spring(response: 0.28, dampingFraction: 0.8), value: state.isRecording)
            .animation(.spring(response: 0.28, dampingFraction: 0.8), value: state.media)
            .animation(.easeOut(duration: 0.12), value: state.isBusy)
        }
        .opacity(state.isOperable ? 1 : 0.55)
        .onChange(of: state.lenses) { _, _ in
            turnedTo = nil
        }
    }

    /// Each lens as something VoiceOver and a test can find and press. A touch there is
    /// the dial's own: these take none, so a finger can still start a turn on a lens.
    private func lensTargets(_ dial: YapLensDial, radius r: CGFloat) -> some View {
        ZStack {
            ForEach(Array(zip(dial.stops, state.lenses)), id: \.0.id) { stop, option in
                let a = (stop.angle - 90) * .pi / 180
                Color.clear
                    .frame(width: 30, height: 30)
                    .offset(x: (r - 24) * CGFloat(cos(a)), y: (r - 24) * CGFloat(sin(a)))
                    .allowsHitTesting(false)
                    .accessibilityElement()
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction {
                        select(option)
                    }
                    .yapCameraLens(option, isActive: option.id == state.activeLensID, value: state.zoomLabel)
            }
        }
    }

    private func turning(_ dial: YapLensDial) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { value in
                guard state.isOperable, !dial.isEmpty, !isIgnoring else { return }
                let centre = Double(size) / 2
                let x = Double(value.location.x)
                let y = Double(value.location.y)
                let angle = YapRotary.angle(x: x, y: y, centreX: centre, centreY: centre)
                guard var current = drag else {
                    // The middle is the shutter's.
                    let reach = YapRotary.distance(x: x, y: y, centreX: centre, centreY: centre)
                    guard reach > centre * 0.5, reach <= centre + 10 else {
                        isIgnoring = true
                        return
                    }
                    drag = YapRotaryDrag(startAngle: angle)
                    touchAngle = angle
                    indexAtStart = dial.angle(forRawZoom: state.rawZoom)
                    hasTurned = false
                    click.prepare()
                    return
                }
                current.move(to: angle)
                drag = current
                guard hasTurned || abs(current.turned) > Self.turnThreshold else { return }
                hasTurned = true
                let previous = turnedTo ?? indexAtStart
                let next = dial.clamped(indexAtStart + current.turned)
                guard next != previous else { return }
                if dial.detent(from: previous, to: next) != nil {
                    // A lens went under the index.
                    click.impactOccurred()
                    click.prepare()
                }
                turnedTo = next
                actions.zoom(dial.rawZoom(forAngle: next))
            }
            .onEnded { _ in
                defer {
                    drag = nil
                    isIgnoring = false
                    hasTurned = false
                    turnedTo = nil
                }
                guard state.isOperable, !dial.isEmpty, !isIgnoring, drag != nil else { return }
                if hasTurned {
                    // Let go close to a lens: the index settles on it.
                    if let angle = turnedTo, let stop = dial.stop(near: angle, tolerance: YapLensDial.snapTolerance),
                       let option = state.lenses.first(where: { $0.id == stop.id }) {
                        actions.selectLens(option)
                    }
                } else if let stop = dial.stop(near: YapRotary.signed(touchAngle), tolerance: YapLensDial.standardSpacing / 2),
                          let option = state.lenses.first(where: { $0.id == stop.id }) {
                    // A touch on a lens goes to it.
                    select(option)
                }
            }
    }

    private func select(_ option: YapCameraLensOption) {
        guard state.isOperable else { return }
        click.impactOccurred()
        actions.selectLens(option)
    }

    /// One lens on or back, for VoiceOver's swipe up and down.
    private func step(_ by: Int) {
        guard let index = state.lenses.firstIndex(where: { $0.id == state.activeLensID }) else { return }
        let next = index + by
        guard state.lenses.indices.contains(next) else { return }
        select(state.lenses[next])
    }
}

// MARK: - A · TE Composer

private struct YapCameraTEDeck: View {
    let state: YapCameraDeckState
    let actions: YapCameraDeckActions

    private var d: YapDeck { state.deck }

    var body: some View {
        VStack(spacing: 0) {
            YapDeckOLED(radius: 9) {
                HStack(spacing: 8) {
                    YapDeckLED(deck: d, color: state.isRecording ? YapDeckInk.orange : state.status.lamp, on: state.status.isLit, size: 5)
                    YapCameraStatusLegend(state: state, size: 10, color: YapDeckInk.orange)
                    YapDeckLevelBars(levels: state.levels, color: YapDeckInk.glass, barWidth: 1.5, gap: 1.5)
                        .frame(height: 13)
                    YapDeckLegend(
                        "\(state.media.title) · \(state.zoomLabel) · \(state.readout.components(separatedBy: " · ").first ?? "")",
                        size: 8.5, color: Color.white.opacity(0.62)
                    )
                    .accessibilityIdentifier("camera_readout")
                }
                .padding(.horizontal, 12)
                .frame(maxHeight: .infinity)
            }
            .frame(height: 34)
            HStack(alignment: .top, spacing: 8) {
                ForEach(YapCameraMode.allCases) { mode in
                    let isSelected = mode == state.mode
                    YapDeckPad(
                        deck: d,
                        key: YapDeckKey(
                            id: "camera_mode_\(mode.rawValue)", label: mode.title, symbol: mode.deckSymbol,
                            tone: isSelected ? .ivory : .plain, lampOn: isSelected,
                            isEnabled: !state.isRecording,
                            accessibilityLabel: mode.accessibilityTitle,
                            action: { actions.setMode(mode) }
                        ),
                        height: 50, legendSize: 8, symbolSize: 12
                    )
                    .accessibilityAddTraits(isSelected ? [.isSelected] : [])
                }
            }
            .padding(.top, 10)
            ZStack {
                HStack(alignment: .center) {
                    lensKeys
                    Spacer(minLength: 0)
                    VStack(spacing: 8) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 7, style: .continuous).fill(d.well)
                            YapCameraLastCapture(
                                state: state, action: actions.openLast, width: 84, height: 38, radius: 3,
                                shape: RoundedRectangle(cornerRadius: 3, style: .continuous)
                            )
                        }
                        .frame(width: 92, height: 46)
                        .overlay(alignment: .bottomTrailing) {
                            YapDeckLegend(String(format: "%03d", min(state.count, 999)), size: 7.5, color: .white, weight: .bold)
                                .padding(.horizontal, 4).padding(.vertical, 2)
                                .background(Color.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 3))
                                .padding(7)
                                .allowsHitTesting(false)
                                .accessibilityLabel("\(state.count) taken")
                                .accessibilityIdentifier("camera_counter")
                        }
                        Button(action: actions.flip) {
                            smallKey(on: !state.isBackCamera) {
                                HStack(spacing: 6) {
                                    Image(systemName: "arrow.triangle.2.circlepath").font(.system(size: 11, weight: .semibold))
                                    YapDeckLegend("Flip", size: 8.5, color: state.isBackCamera ? d.keyInk : YapDeckInk.keyInkDark, weight: .semibold)
                                }
                                .foregroundStyle(state.isBackCamera ? d.keyInk : YapDeckInk.keyInkDark)
                            }
                            .frame(width: 92, height: 38)
                        }
                        .buttonStyle(YapDeckPressStyle())
                        .disabled(!state.isOperable || state.isRecording)
                        .accessibilityLabel(state.isBackCamera ? "Switch to Front Camera" : "Switch to Back Camera")
                        .accessibilityIdentifier("camera_flip_button")
                    }
                }
                shutter
            }
            .padding(.top, 12)
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, state.bottomInset + 8)
        .background(
            UnevenRoundedRectangle(topLeadingRadius: 20, topTrailingRadius: 20, style: .continuous)
                .fill(d.chassis)
                .overlay(alignment: .top) {
                    UnevenRoundedRectangle(topLeadingRadius: 20, topTrailingRadius: 20, style: .continuous)
                        .strokeBorder(
                            LinearGradient(colors: [Color.white.opacity(0.2), .clear], startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.2)),
                            lineWidth: 1)
                }
                .shadow(color: .black.opacity(0.5), radius: 14, y: -4)
                .ignoresSafeArea(.container, edges: .bottom)
        )
    }

    /// The lenses as a block of small keys, the one in use in ivory. The front camera has
    /// none, and the block says so.
    @ViewBuilder
    private var lensKeys: some View {
        let activeID = state.activeLensID
        let perRow = state.lenses.count > 4 ? 3 : 2
        let keyWidth: CGFloat = perRow == 3 ? 34 : 42
        if state.lenses.isEmpty {
            smallKey(on: false) {
                YapDeckLegend(state.zoomLabel, size: 8.5, color: d.engrave, weight: .semibold)
            }
            .frame(width: 92, height: 40)
            .accessibilityHidden(true)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(stride(from: 0, to: state.lenses.count, by: perRow)), id: \.self) { start in
                    HStack(spacing: perRow == 3 ? 5 : 8) {
                        ForEach(state.lenses[start..<min(start + perRow, state.lenses.count)]) { option in
                            let isActive = option.id == activeID
                            Button {
                                YapHaptics.light()
                                actions.selectLens(option)
                            } label: {
                                smallKey(on: isActive) {
                                    Text(isActive ? state.zoomLabel : option.label + "×")
                                        .font(.deckMono(perRow == 3 ? 10 : 11.5, .semibold))
                                        .minimumScaleFactor(0.7)
                                        .lineLimit(1)
                                        .foregroundStyle(isActive ? YapDeckInk.keyInkDark : d.keyInk)
                                        .padding(.horizontal, 4)
                                }
                                .frame(width: keyWidth, height: 40)
                            }
                            .buttonStyle(YapDeckPressStyle())
                            .disabled(!state.isOperable)
                            .yapCameraLens(option, isActive: isActive, value: state.zoomLabel)
                        }
                    }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("camera_lens_picker")
        }
    }

    private func smallKey<Content: View>(on: Bool, @ViewBuilder _ content: () -> Content) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 7, style: .continuous).fill(d.well)
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: on ? [Color(hex: 0xF3F0E8), Color(hex: 0xDEDAD0)] : [d.keyTop, d.keyBottom],
                        startPoint: .top, endPoint: .bottom)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .strokeBorder(
                            LinearGradient(colors: [Color.white.opacity(on ? 0.9 : 0.2), Color.white.opacity(0)], startPoint: .top, endPoint: .center),
                            lineWidth: 1)
                )
                .shadow(color: .black.opacity(0.6), radius: 1.2, y: 1.6)
                .padding(3)
            content()
        }
    }

    /// The one orange control: round, like the sampler's orange knob. A white square
    /// while a clip is recording, a white dot when it is set to Video.
    private var shutter: some View {
        VStack(spacing: 6) {
            HStack(spacing: 9) {
                YapDeckLED(deck: d, color: YapDeckInk.orange, on: state.isOperable, size: 5)
                YapDeckLED(deck: d, color: state.isRecording ? YapDeckInk.red : YapDeckInk.orange, on: state.media == .video, size: 5)
            }
            YapCameraShutterButton(state: state, action: actions.shutter) {
                ZStack {
                    Circle().fill(d.well).frame(width: 90, height: 90)
                        .overlay(
                            Circle().strokeBorder(
                                LinearGradient(colors: [Color.black.opacity(0.8), Color.white.opacity(0.14)], startPoint: .top, endPoint: .bottom),
                                lineWidth: 1)
                        )
                    Circle()
                        .fill(LinearGradient(colors: [Color(red: 1, green: 0.47, blue: 0.24), Color(red: 0.9, green: 0.28, blue: 0.07)], startPoint: .top, endPoint: .bottom))
                        .frame(width: 80, height: 80)
                        .overlay(
                            Circle().strokeBorder(
                                LinearGradient(colors: [Color.white.opacity(0.55), Color.white.opacity(0)], startPoint: .top, endPoint: .center),
                                lineWidth: 1.25)
                        )
                        .shadow(color: .black.opacity(0.6), radius: 3, y: 3)
                        .scaleEffect(state.isBusy ? 0.93 : 1)
                    Circle()
                        .fill(LinearGradient(colors: [Color(red: 0.93, green: 0.32, blue: 0.1), Color(red: 1, green: 0.45, blue: 0.22)], startPoint: .top, endPoint: .bottom))
                        .frame(width: 52, height: 52)
                        .overlay(Circle().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.75))
                    if state.isRecording {
                        RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                            .fill(Color.white)
                            .frame(width: 20, height: 20)
                            .shadow(color: .black.opacity(0.25), radius: 1, y: 1)
                            .transition(.scale(scale: 0.6).combined(with: .opacity))
                    } else if state.media == .video {
                        Circle()
                            .fill(Color.white)
                            .frame(width: 18, height: 18)
                            .shadow(color: .black.opacity(0.25), radius: 1, y: 1)
                            .transition(.scale(scale: 0.6).combined(with: .opacity))
                    }
                }
                .contentShape(Circle())
            }
            .animation(.spring(response: 0.28, dampingFraction: 0.8), value: state.isRecording)
            .animation(.spring(response: 0.28, dampingFraction: 0.8), value: state.media)
            .animation(.easeOut(duration: 0.12), value: state.isBusy)
        }
    }
}

// MARK: - B · Alabaster

private struct YapCameraAlabasterDeck: View {
    let state: YapCameraDeckState
    let actions: YapCameraDeckActions

    private var d: YapDeck { state.deck }

    var body: some View {
        VStack(spacing: 10) {
            if !state.lenses.isEmpty {
                lensCapsule
            }
            VStack(spacing: 0) {
                HStack(spacing: 7) {
                    Capsule().fill(state.isRecording ? YapDeckInk.red : Color.black.opacity(0.16)).frame(width: 18, height: 3.5)
                        .shadow(color: state.isRecording ? YapDeckInk.red.opacity(0.8) : .clear, radius: 3)
                    YapCameraStatusLegend(state: state, size: 9, color: d.engrave)
                    Spacer(minLength: 8)
                    YapDeckLegend(state.readout, size: 8.5, color: d.engrave)
                        .accessibilityIdentifier("camera_readout")
                }
                .padding(.horizontal, 6)
                modePills
                    .padding(.top, 12)
                ZStack {
                    HStack(alignment: .center) {
                        // The clip's clock moves; the counter only when something is taken.
                        TimelineView(.periodic(from: .now, by: state.isRecording ? 0.5 : 3_600)) { context in
                            YapDeckMatrixPill(
                                text: counterText(at: context.date), pitch: 2.7, height: 46,
                                lamp: state.isRecording ? YapDeckInk.red : nil
                            )
                        }
                        .padding(5)
                        .background(
                            Capsule().fill(LinearGradient(colors: [Color(hex: 0xE2E3E1), Color(hex: 0xD6D7D5)], startPoint: .top, endPoint: .bottom))
                        )
                        .overlay(
                            Capsule().strokeBorder(
                                LinearGradient(colors: [Color.black.opacity(0.16), Color.white], startPoint: .top, endPoint: .bottom),
                                lineWidth: 1)
                        )
                        .accessibilityIdentifier("camera_counter")
                        Spacer(minLength: 0)
                        HStack(spacing: 10) {
                            YapCameraLastCapture(
                                state: state, action: actions.openLast, width: 48, height: 48, radius: 24, shape: Circle()
                            )
                            .overlay(Circle().strokeBorder(Color.white, lineWidth: 2).allowsHitTesting(false))
                            .shadow(color: .black.opacity(0.2), radius: 2, y: 2)
                            Button(action: actions.flip) {
                                Circle()
                                    .fill(LinearGradient(colors: [Color.white, Color(hex: 0xE9E9E7)], startPoint: .top, endPoint: .bottom))
                                    .frame(width: 48, height: 48)
                                    .overlay(Circle().strokeBorder(Color.black.opacity(0.08), lineWidth: 0.75))
                                    .shadow(color: .black.opacity(0.2), radius: 2.5, y: 2)
                                    .overlay(
                                        Image(systemName: "arrow.triangle.2.circlepath")
                                            .font(.system(size: 16, weight: .medium))
                                            .foregroundStyle(state.isBackCamera ? d.ink : YapDeckInk.orangeDeep)
                                    )
                            }
                            .buttonStyle(YapDeckPressStyle())
                            .disabled(!state.isOperable || state.isRecording)
                            .accessibilityLabel(state.isBackCamera ? "Switch to Front Camera" : "Switch to Back Camera")
                            .accessibilityIdentifier("camera_flip_button")
                        }
                    }
                    shutter
                }
                .padding(.top, 14)
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, state.bottomInset + 8)
            .background(
                UnevenRoundedRectangle(topLeadingRadius: 30, topTrailingRadius: 30, style: .continuous)
                    .fill(.regularMaterial)
                    .overlay(
                        UnevenRoundedRectangle(topLeadingRadius: 30, topTrailingRadius: 30, style: .continuous)
                            .fill(LinearGradient(colors: [Color.white.opacity(0.78), Color(hex: 0xEDEDEB).opacity(0.86)], startPoint: .top, endPoint: .bottom))
                    )
                    .overlay(
                        UnevenRoundedRectangle(topLeadingRadius: 30, topTrailingRadius: 30, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.9), lineWidth: 1)
                    )
                    .shadow(color: .black.opacity(0.25), radius: 16, y: -4)
                    .ignoresSafeArea(.container, edges: .bottom)
            )
        }
    }

    /// The clip's clock while one is recording; otherwise how many have been taken.
    private func counterText(at now: Date) -> String {
        if state.isRecording, let since = state.recordingStartedAt {
            return YapCameraReadout.clock(now.timeIntervalSince(since))
        }
        return String(format: "%03d", min(state.count, 999))
    }

    private var modePills: some View {
        HStack(spacing: 6) {
            ForEach(YapCameraMode.allCases) { mode in
                let isSelected = mode == state.mode
                Button {
                    actions.setMode(mode)
                } label: {
                    Text(mode.title)
                        .font(.deckUI(13, .semibold))
                        .foregroundStyle(isSelected ? Color.white : d.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .padding(.horizontal, 8)
                        .frame(maxWidth: .infinity)
                        .frame(height: 32)
                        .background(
                            Capsule().fill(
                                isSelected
                                    ? LinearGradient(colors: [Color(hex: 0x2C2C2C), Color(hex: 0x111111)], startPoint: .top, endPoint: .bottom)
                                    : LinearGradient(colors: [Color.white, Color(hex: 0xEDEDEB)], startPoint: .top, endPoint: .bottom))
                        )
                        .overlay(Capsule().strokeBorder(Color.black.opacity(0.1), lineWidth: 0.75))
                        .shadow(color: .black.opacity(0.1), radius: 1.5, y: 1)
                        .padding(.vertical, 6)
                        .contentShape(Rectangle())
                }
                .buttonStyle(YapDeckPressStyle())
                .disabled(state.isRecording)
                .padding(.vertical, -6)
                .yapCameraMode(mode, isSelected: isSelected)
            }
        }
    }

    /// The lenses on a frosted strip over the picture, the one in use on black.
    private var lensCapsule: some View {
        let activeID = state.activeLensID
        return HStack(spacing: 4) {
            ForEach(state.lenses) { option in
                let isActive = option.id == activeID
                Button {
                    YapHaptics.light()
                    actions.selectLens(option)
                } label: {
                    Text(isActive ? state.zoomLabel : option.label + "×")
                        .font(.deckMono(isActive ? 12.5 : 11.5, .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .foregroundStyle(isActive ? Color.white : d.ink)
                        .frame(width: 42, height: 34)
                        .background {
                            if isActive { Capsule().fill(Color(hex: 0x151515)) }
                        }
                        .padding(.vertical, 5)
                        .contentShape(Rectangle())
                }
                .buttonStyle(YapDeckPressStyle())
                .disabled(!state.isOperable)
                .padding(.vertical, -5)
                .yapCameraLens(option, isActive: isActive, value: state.zoomLabel)
            }
        }
        .padding(4)
        .background(.regularMaterial, in: Capsule())
        .background(Color.white.opacity(0.55), in: Capsule())
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.8), lineWidth: 0.75))
        .shadow(color: .black.opacity(0.25), radius: 8, y: 3)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("camera_lens_picker")
    }

    /// A white ring lit from its rim. A red dot when it is set to Video, and the red
    /// square that means it is recording.
    private var shutter: some View {
        YapCameraShutterButton(state: state, action: actions.shutter) {
            ZStack {
                Circle()
                    .fill(LinearGradient(colors: [Color(hex: 0xC9CAC8), Color(hex: 0xE9E9E7)], startPoint: .top, endPoint: .bottom))
                    .frame(width: 88, height: 88)
                    .shadow(color: .black.opacity(0.22), radius: 6, y: 5)
                Circle()
                    .fill(LinearGradient(colors: [Color.white, Color(hex: 0xF3F3F1)], startPoint: .top, endPoint: .bottom))
                    .frame(width: 80, height: 80)
                    .overlay(Circle().strokeBorder(Color.white, lineWidth: 2.5).shadow(color: .white, radius: 4))
                    .scaleEffect(state.isBusy ? 0.93 : 1)
                Circle()
                    .strokeBorder(Color.black.opacity(0.1), lineWidth: 0.75)
                    .frame(width: 58, height: 58)
                if state.isRecording {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(LinearGradient(colors: [Color(red: 1, green: 0.3, blue: 0.27), YapDeckInk.red], startPoint: .top, endPoint: .bottom))
                        .frame(width: 28, height: 28)
                        .shadow(color: YapDeckInk.red.opacity(0.55), radius: 5)
                        .transition(.scale(scale: 0.6).combined(with: .opacity))
                } else if state.media == .video {
                    Circle()
                        .fill(LinearGradient(colors: [Color(red: 1, green: 0.3, blue: 0.27), YapDeckInk.red], startPoint: .top, endPoint: .bottom))
                        .frame(width: 30, height: 30)
                        .transition(.scale(scale: 0.6).combined(with: .opacity))
                }
            }
            .contentShape(Circle())
        }
        .animation(.spring(response: 0.28, dampingFraction: 0.8), value: state.isRecording)
        .animation(.spring(response: 0.28, dampingFraction: 0.8), value: state.media)
        .animation(.easeOut(duration: 0.12), value: state.isBusy)
    }
}
