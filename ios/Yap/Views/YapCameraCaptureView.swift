import AVFoundation
import AVKit
import SwiftUI
import UIKit
import YapCore

// Yap's camera: a full-screen viewfinder for snapping a whiteboard, a slide, a moment or the
// day's Vibes cover.
//
// One click takes the photo: the on-screen shutter, either volume button, or the Camera
// Control (`AVCaptureEventInteraction`). The photo is saved the moment it is taken; the card
// that slides up over the viewfinder is for adding to it (a voice caption, the cover switch)
// or throwing it away, and the viewfinder stays live behind it for the next one.

// MARK: - Modes

/// What the camera is pointed at. It decides the kind of moment a photo becomes.
enum YapCameraMode: String, CaseIterable, Identifiable {
    case whiteboard
    case slide
    case moment
    case cover

    var id: String { rawValue }

    /// Short enough for all four to sit side by side on the narrowest iPhone.
    var title: String {
        switch self {
        case .whiteboard: return "Whiteboard"
        case .slide: return "Slide"
        case .moment: return "Moment"
        case .cover: return "Cover"
        }
    }

    var accessibilityTitle: String {
        switch self {
        case .whiteboard: return "Whiteboard"
        case .slide: return "Slide"
        case .moment: return "Ambient Moment"
        case .cover: return "Vibes Cover"
        }
    }

    var kind: YapVisualMomentKind {
        switch self {
        case .whiteboard: return .whiteboard
        case .slide: return .slide
        case .moment: return .ambientPhoto
        case .cover: return .dayCover
        }
    }

    /// One line under the pills, so it is clear what a photo taken now turns into. With
    /// "Real-Photo Day Covers" off a cover is kept but not shown in Vibes, and the line
    /// says that.
    func hint(useRealPhotoDayCovers: Bool) -> String {
        switch self {
        case .whiteboard: return "Text is read on this iPhone and added to Catch-Up"
        case .slide: return "Text is read on this iPhone and added to Catch-Up"
        case .moment: return "Saved to your Ambient timeline"
        case .cover: return YapPhotoCoverCopy.cameraHint(useRealPhotoDayCovers: useRealPhotoDayCovers)
        }
    }

    init(kind: YapVisualMomentKind) {
        switch kind {
        case .whiteboard: self = .whiteboard
        case .slide: self = .slide
        case .ambientPhoto: self = .moment
        case .dayCover: self = .cover
        }
    }
}

// MARK: - Capture Session

/// Owns the `AVCaptureSession`. Everything that touches the session happens on one serial
/// queue; what the views read is published on the main thread.
///
/// The session is for photos and nothing else. It never gets a microphone input and is told
/// to leave the app's audio session alone, so taking a photo cannot interrupt or reconfigure
/// the `AVAudioEngine` that Ambient Listening or a meeting is recording with.
///
/// Whether the session may start at all is `YapCameraLifecycle`'s to say: the viewfinder can
/// be dismissed while iOS is still asking for camera access.
final class YapCameraController: NSObject, ObservableObject, AVCapturePhotoCaptureDelegate {
    enum State: Equatable {
        case starting
        case running
        /// Camera access is off for Yap.
        case denied
        /// No camera here: the Simulator.
        case unavailable
        case failed
    }

    @Published private(set) var state: State = .starting
    @Published private(set) var isCapturing = false
    @Published private(set) var position: AVCaptureDevice.Position = .back
    /// The camera in use. The preview makes its rotation coordinator from it.
    @Published private(set) var device: AVCaptureDevice?

    /// Set up before anything else touches it: with this off, starting the session does
    /// not change the audio session's category, mode or route, and does not interrupt it.
    let session: AVCaptureSession = {
        let session = AVCaptureSession()
        session.automaticallyConfiguresApplicationAudioSession = false
        return session
    }()

    private let lifecycle = YapCameraLifecycle()
    private let queue = DispatchQueue(label: "com.yap-dictate.ios.camera", qos: .userInitiated)
    private let output = AVCapturePhotoOutput()
    private var input: AVCaptureDeviceInput?
    private var isConfigured = false
    private var completion: ((Data?) -> Void)?
    /// Set by the preview: the angle a photo taken now has to be turned by to be upright.
    var captureRotationAngle: () -> CGFloat? = { nil }

    /// The viewfinder is on screen. Called on the main thread.
    func start() {
        let ticket = lifecycle.start()
        state = .starting
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            configureAndRun(ticket)
        case .notDetermined:
            // iOS answers whenever the user taps, on a queue of its own. By then the
            // viewfinder may be gone.
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                guard let self else { return }
                switch self.lifecycle.afterPermission(granted: granted, ticket: ticket) {
                case .run: self.configureAndRun(ticket)
                case .showDenied: self.publish(.denied, for: ticket)
                case .ignore: break
                }
            }
        default:
            publish(.denied, for: ticket)
        }
    }

    /// The viewfinder is gone. Called on the main thread. From this line on no start that
    /// is still under way may turn the camera on, and the shutter does nothing.
    func stop() {
        lifecycle.stop()
        state = .starting
        queue.async { [session] in
            if session.isRunning {
                session.stopRunning()
            }
        }
    }

    /// Publishes what became of the start `ticket` was for, unless it was stopped since.
    private func publish(_ state: State, for ticket: Int) {
        DispatchQueue.main.async {
            guard self.lifecycle.isCurrent(ticket) else { return }
            self.state = state
        }
    }

    private func configureAndRun(_ ticket: Int) {
        queue.async { [weak self] in
            guard let self, self.lifecycle.isCurrent(ticket) else { return }
            if !self.isConfigured {
                if let problem = self.configure(position: .back) {
                    self.publish(problem, for: ticket)
                    return
                }
                self.isConfigured = true
            }
            guard self.lifecycle.isCurrent(ticket) else { return }
            if !self.session.isRunning {
                self.session.startRunning()
            }
            // `startRunning()` takes a while. Stopped meanwhile: `stop()` has queued its own
            // `stopRunning()` behind this block, and this makes sure of it.
            guard self.lifecycle.isCurrent(ticket) else {
                if self.session.isRunning {
                    self.session.stopRunning()
                }
                return
            }
            self.publish(self.session.isRunning ? .running : .failed, for: ticket)
        }
    }

    /// Points the session at the camera on `position`: one video input and the photo
    /// output, never an audio input. On the session queue. Returns what went wrong, or
    /// `nil` when the session is ready.
    private func configure(position: AVCaptureDevice.Position) -> State? {
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: position) else {
            return .unavailable
        }
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        session.sessionPreset = .photo

        if let input {
            session.removeInput(input)
            self.input = nil
        }
        guard let newInput = try? AVCaptureDeviceInput(device: device), session.canAddInput(newInput) else {
            return .failed
        }
        session.addInput(newInput)
        input = newInput

        if !session.outputs.contains(output) {
            guard session.canAddOutput(output) else {
                return .failed
            }
            session.addOutput(output)
            output.maxPhotoQualityPrioritization = .balanced
        }
        if #available(iOS 18.0, *) {
            configureCameraControl(for: device)
        }
        DispatchQueue.main.async {
            self.position = position
            self.device = device
        }
        return nil
    }

    /// The Camera Control's own zoom and exposure sliders, on iPhones that have it. A light
    /// press shows them; a full press is the shutter (`AVCaptureEventInteraction`).
    @available(iOS 18.0, *)
    private func configureCameraControl(for device: AVCaptureDevice) {
        guard session.supportsControls else { return }
        for control in session.controls {
            session.removeControl(control)
        }
        let controls: [AVCaptureControl] = [
            AVCaptureSystemZoomSlider(device: device),
            AVCaptureSystemExposureBiasSlider(device: device)
        ]
        for control in controls where session.canAddControl(control) {
            session.addControl(control)
        }
        session.setControlsDelegate(self, queue: queue)
    }

    func flip() {
        queue.async { [weak self] in
            guard let self, self.isConfigured else { return }
            let current = self.input?.device.position ?? .back
            let next: AVCaptureDevice.Position = current == .back ? .front : .back
            guard self.configure(position: next) != nil else { return }
            // No such camera, or it would not start: go back to the one that works.
            if let problem = self.configure(position: current) {
                DispatchQueue.main.async {
                    // Only while the viewfinder is still up.
                    if self.state == .running {
                        self.state = problem
                    }
                }
            }
        }
    }

    /// Takes one photo. `completion` gets the camera's file (HEIC or JPEG) on the main
    /// thread, or `nil` when nothing was taken.
    func capturePhoto(_ completion: @escaping (Data?) -> Void) {
        guard state == .running, !isCapturing else { return }
        isCapturing = true
        let angle = captureRotationAngle()
        queue.async { [weak self] in
            guard let self else { return }
            guard self.session.isRunning, let connection = self.output.connection(with: .video) else {
                DispatchQueue.main.async {
                    self.isCapturing = false
                    completion(nil)
                }
                return
            }
            if let angle, connection.isVideoRotationAngleSupported(angle) {
                connection.videoRotationAngle = angle
            }
            self.completion = completion
            let settings = AVCapturePhotoSettings()
            settings.photoQualityPrioritization = .balanced
            settings.flashMode = .off
            self.output.capturePhoto(with: settings, delegate: self)
        }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        let data = error == nil ? photo.fileDataRepresentation() : nil
        // `completion` is only ever touched on the session queue.
        queue.async {
            let completion = self.completion
            self.completion = nil
            DispatchQueue.main.async {
                self.isCapturing = false
                completion?(data)
            }
        }
    }
}

@available(iOS 18.0, *)
extension YapCameraController: AVCaptureSessionControlsDelegate {
    func sessionControlsDidBecomeActive(_ session: AVCaptureSession) {}
    func sessionControlsWillEnterFullscreenAppearance(_ session: AVCaptureSession) {}
    func sessionControlsWillExitFullscreenAppearance(_ session: AVCaptureSession) {}
    func sessionControlsDidBecomeInactive(_ session: AVCaptureSession) {}
}

// MARK: - Preview

/// The viewfinder. It also carries the interaction that makes the hardware buttons a shutter.
private final class YapCameraPreviewUIView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }

    var previewLayer: AVCaptureVideoPreviewLayer {
        // Always this class: `layerClass` above names it.
        layer as! AVCaptureVideoPreviewLayer
    }

    var onShutter: (() -> Void)?
    private var rotation: AVCaptureDevice.RotationCoordinator?
    private var captureInteraction: UIInteraction?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        previewLayer.videoGravity = .resizeAspectFill
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    /// The interaction is on the view exactly as long as the view is in a window.
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            removeCaptureInteraction()
        } else {
            installCaptureInteraction()
        }
    }

    /// The Camera Control and both volume buttons take the photo: one click, on release,
    /// exactly as in Camera.
    private func installCaptureInteraction() {
        guard captureInteraction == nil, #available(iOS 17.2, *) else { return }
        let interaction = AVCaptureEventInteraction { [weak self] event in
            // A press that arrives after the viewfinder went away takes nothing.
            guard let self, self.window != nil, event.phase == .ended else { return }
            self.onShutter?()
        }
        addInteraction(interaction)
        captureInteraction = interaction
    }

    private func removeCaptureInteraction() {
        guard let captureInteraction else { return }
        removeInteraction(captureInteraction)
        self.captureInteraction = nil
    }

    /// The viewfinder is being taken down: the hardware buttons stop being a shutter here
    /// and now, and the view lets go of the session.
    func tearDown() {
        removeCaptureInteraction()
        onShutter = nil
        rotation = nil
        previewLayer.session = nil
    }

    func setDevice(_ device: AVCaptureDevice?) {
        guard rotation?.device != device else { return }
        rotation = device.map { AVCaptureDevice.RotationCoordinator(device: $0, previewLayer: previewLayer) }
        applyPreviewRotation()
    }

    /// The angle that makes a photo taken now upright, however the iPhone is held.
    var captureRotationAngle: CGFloat? {
        rotation?.videoRotationAngleForHorizonLevelCapture
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        applyPreviewRotation()
    }

    private func applyPreviewRotation() {
        guard let rotation, let connection = previewLayer.connection else { return }
        let angle = rotation.videoRotationAngleForHorizonLevelPreview
        if connection.isVideoRotationAngleSupported(angle) {
            connection.videoRotationAngle = angle
        }
    }
}

private struct YapCameraPreview: UIViewRepresentable {
    @ObservedObject var camera: YapCameraController
    let onShutter: () -> Void

    func makeUIView(context: Context) -> YapCameraPreviewUIView {
        let view = YapCameraPreviewUIView()
        view.previewLayer.session = camera.session
        view.onShutter = onShutter
        camera.captureRotationAngle = { [weak view] in view?.captureRotationAngle }
        return view
    }

    func updateUIView(_ view: YapCameraPreviewUIView, context: Context) {
        view.onShutter = onShutter
        view.setDevice(camera.device)
    }

    static func dismantleUIView(_ view: YapCameraPreviewUIView, coordinator: ()) {
        view.tearDown()
    }
}

// MARK: - Frosted Glass

private extension View {
    /// Liquid Glass where there is any, the thin material before that. Always monochrome.
    @ViewBuilder
    func yapCameraGlass<S: Shape>(in shape: S) -> some View {
        if #available(iOS 26.0, *) {
            glassEffect(.regular, in: shape)
        } else {
            background(.ultraThinMaterial, in: shape)
        }
    }
}

// MARK: - Camera Screen

struct YapCameraCaptureView: View {
    @EnvironmentObject private var model: YapAppModel
    @ObservedObject private var visual = YapVisualCaptureService.shared
    @StateObject private var camera = YapCameraController()
    @Environment(\.dismiss) private var dismiss

    @State private var mode: YapCameraMode
    /// The photo the review card is about.
    @State private var reviewID: UUID?
    @State private var viewing: YapVisualMoment?
    @State private var shutterFlash = false
    @State private var isSaving = false
    @State private var failureMessage: String?

    init() {
        _mode = State(initialValue: YapCameraMode(kind: YapVisualCaptureService.shared.defaultKind))
    }

    private var review: YapVisualMoment? {
        visual.moment(reviewID)
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            viewfinder
                .ignoresSafeArea()

            Color.white
                .opacity(shutterFlash ? 0.55 : 0)
                .ignoresSafeArea()
                .allowsHitTesting(false)

            VStack(spacing: 0) {
                topBar
                Spacer(minLength: 12)
                if let review {
                    YapCaptureReviewCard(
                        moment: review,
                        showsPhotoCovers: model.settings.useRealPhotoDayCovers,
                        onOpen: { viewing = review },
                        onDelete: {
                            visual.delete(review)
                            reviewID = nil
                        },
                        onClose: { reviewID = nil }
                    )
                    .padding(.horizontal, 14)
                    .padding(.bottom, 14)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                controls
            }
        }
        // A camera is dark whatever the rest of the app is set to.
        .environment(\.colorScheme, .dark)
        .tint(.white)
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .animation(.spring(response: 0.34, dampingFraction: 0.86), value: reviewID)
        .onAppear {
            camera.start()
        }
        .onDisappear {
            camera.stop()
            visual.cancelVoiceCaption()
            // What was just taken goes to the Mac now, with whatever was added to it.
            visual.mediaSync.uploadPendingSoon(after: 0.5, reason: .afterCapture)
        }
        .sheet(item: $viewing) { moment in
            YapVisualMomentDetailView(momentID: moment.id)
                .environmentObject(model)
        }
        .accessibilityIdentifier("camera_capture_view")
    }

    // MARK: Viewfinder

    @ViewBuilder
    private var viewfinder: some View {
        switch camera.state {
        case .starting, .running:
            YapCameraPreview(camera: camera, onShutter: shoot)
        case .denied:
            unavailable(
                title: "Camera Access Is Off",
                message: "Allow the camera for Yap in Settings to snap whiteboards, slides and moments.",
                systemImage: "camera.badge.ellipsis"
            ) {
                Button("Open Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("camera_open_settings")
            }
        case .unavailable:
            unavailable(
                title: "No Camera",
                message: "This device has no camera Yap can use.",
                systemImage: "camera"
            ) {
                #if DEBUG && targetEnvironment(simulator)
                // The Simulator has no camera. A drawn whiteboard goes through everything a
                // photo does: storing, reading the text, Catch-Up, Vibes and the Mac.
                Button("Use Sample Whiteboard") {
                    save(YapCameraSample.whiteboardPhoto())
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("camera_sample_whiteboard")
                #endif
            }
        case .failed:
            unavailable(
                title: "Camera Unavailable",
                message: "The camera couldn't be started. Close other apps using it and try again.",
                systemImage: "exclamationmark.triangle"
            ) {
                Button("Try Again") {
                    camera.start()
                }
                .buttonStyle(.bordered)
            }
        }
    }

    private func unavailable<Actions: View>(
        title: String,
        message: String,
        systemImage: String,
        @ViewBuilder actions: () -> Actions
    ) -> some View {
        ContentUnavailableView {
            Label(title, systemImage: systemImage)
        } description: {
            Text(message)
        } actions: {
            actions()
        }
        .padding(.horizontal, 24)
        .accessibilityIdentifier("camera_unavailable")
    }

    // MARK: Top Bar

    private var topBar: some View {
        HStack {
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 16, weight: .semibold))
                    .frame(width: 44, height: 44)
                    .yapCameraGlass(in: Circle())
            }
            .accessibilityLabel("Close Camera")
            .accessibilityIdentifier("camera_close_button")

            Spacer()

            if let meeting = model.activeMeeting {
                // Says where a whiteboard taken now is filed.
                HStack(spacing: 6) {
                    Circle()
                        .fill(YapTheme.recording)
                        .frame(width: 7, height: 7)
                    Text(meeting.title.isEmpty ? "Meeting" : meeting.title)
                        .font(.footnote.weight(.semibold))
                        .lineLimit(1)
                }
                .padding(.horizontal, 12)
                .frame(height: 32)
                .yapCameraGlass(in: Capsule())
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Recording \(meeting.title.isEmpty ? "meeting" : meeting.title)")
            }

            Spacer()

            Button {
                YapHaptics.light()
                camera.flip()
            } label: {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 16, weight: .semibold))
                    .frame(width: 44, height: 44)
                    .yapCameraGlass(in: Circle())
            }
            .disabled(camera.state != .running)
            .opacity(camera.state == .running ? 1 : 0.4)
            .accessibilityLabel(camera.position == .back ? "Switch to Front Camera" : "Switch to Back Camera")
            .accessibilityIdentifier("camera_flip_button")
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }

    // MARK: Controls

    private var controls: some View {
        VStack(spacing: 14) {
            if let failureMessage {
                Text(failureMessage)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .yapCameraGlass(in: Capsule())
                    .accessibilityIdentifier("camera_failure_message")
            } else if review == nil {
                Text(mode.hint(useRealPhotoDayCovers: model.settings.useRealPhotoDayCovers))
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.85))
                    .shadow(color: .black.opacity(0.5), radius: 3, y: 1)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .accessibilityIdentifier("camera_mode_hint")
            }
            modePills
            shutterRow
        }
        .padding(.bottom, 18)
    }

    /// Monochrome pills on one strip of glass: the selected one is filled. Centered when
    /// they fit, and scrolling when larger text makes them wider than the screen.
    private var modePills: some View {
        ViewThatFits(in: .horizontal) {
            pillStrip
            ScrollView(.horizontal, showsIndicators: false) {
                pillStrip
            }
        }
        .animation(.easeOut(duration: 0.18), value: mode)
    }

    private var pillStrip: some View {
        HStack(spacing: 4) {
            ForEach(YapCameraMode.allCases) { item in
                let isSelected = item == mode
                Button {
                    guard mode != item else { return }
                    YapHaptics.light()
                    mode = item
                } label: {
                    Text(item.title)
                        .font(.subheadline.weight(isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? Color.black : Color.white)
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 13)
                        .frame(height: 34)
                        .background(isSelected ? Color.white : Color.clear, in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(item.accessibilityTitle)
                .accessibilityAddTraits(isSelected ? [.isSelected] : [])
                .accessibilityIdentifier("camera_mode_\(item.rawValue)")
            }
        }
        .padding(4)
        .yapCameraGlass(in: Capsule())
        .padding(.horizontal, 16)
    }

    private var shutterRow: some View {
        HStack {
            lastCaptureButton
                .frame(maxWidth: .infinity)

            Button(action: shoot) {
                ZStack {
                    Circle()
                        .strokeBorder(.white, lineWidth: 4)
                        .frame(width: 76, height: 76)
                    Circle()
                        .fill(.white)
                        .frame(width: 62, height: 62)
                        .scaleEffect(camera.isCapturing || isSaving ? 0.86 : 1)
                }
            }
            .buttonStyle(YapShutterButtonStyle())
            .disabled(camera.state != .running)
            .opacity(camera.state == .running ? 1 : 0.35)
            .accessibilityLabel("Take Photo")
            .accessibilityHint("Saves a \(mode.accessibilityTitle.lowercased()) photo")
            .accessibilityIdentifier("camera_shutter_button")

            Color.clear
                .frame(width: 52, height: 52)
                .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 24)
        .animation(.easeOut(duration: 0.12), value: camera.isCapturing)
    }

    /// The last photo taken, as in Camera: tap it to see it at full size.
    @ViewBuilder
    private var lastCaptureButton: some View {
        if let last = visual.moments.first {
            Button {
                viewing = last
            } label: {
                YapVisualThumbnail(moment: last, side: 52, cornerRadius: 10)
                    .overlay {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(.white.opacity(0.7), lineWidth: 1)
                    }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Last Photo")
            .accessibilityIdentifier("camera_last_capture")
        } else {
            Color.clear.frame(width: 52, height: 52)
        }
    }

    // MARK: Shooting

    /// The on-screen shutter, a volume button or the Camera Control.
    private func shoot() {
        // A volume button pressed while a photo is open at full size is not a shutter.
        guard camera.state == .running, !camera.isCapturing, viewing == nil else { return }
        // A caption still being dictated belongs to the photo before this one.
        visual.finishVoiceCaption()
        failureMessage = nil
        withAnimation(.easeOut(duration: 0.06)) {
            shutterFlash = true
        }
        withAnimation(.easeIn(duration: 0.22).delay(0.06)) {
            shutterFlash = false
        }
        camera.capturePhoto { data in
            guard let data else {
                failureMessage = "That photo didn't come out. Try again."
                YapHaptics.warning()
                return
            }
            save(data)
        }
    }

    private func save(_ photoData: Data) {
        let kind = mode.kind
        isSaving = true
        Task { @MainActor in
            let moment = await visual.capture(photoData: photoData, kind: kind)
            isSaving = false
            if let moment {
                reviewID = moment.id
                YapHaptics.light()
            } else {
                failureMessage = "That photo couldn't be saved."
                YapHaptics.warning()
            }
        }
    }
}

private struct YapShutterButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}

// MARK: - Review Card

/// What slides up after a photo is taken. The photo is already saved; this adds to it.
private struct YapCaptureReviewCard: View {
    let moment: YapVisualMoment
    /// "Real-Photo Day Covers". Off, Vibes shows no photo as a cover, and the card says so
    /// beside its cover switch.
    let showsPhotoCovers: Bool
    let onOpen: () -> Void
    let onDelete: () -> Void
    let onClose: () -> Void

    @ObservedObject private var visual = YapVisualCaptureService.shared

    private var isCaptioning: Bool {
        visual.captioningID == moment.id
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                Button(action: onOpen) {
                    YapVisualThumbnail(moment: moment, side: 60, cornerRadius: 12)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("View Photo")

                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        YapVisualKindPill(kind: moment.kind)
                        Label("Saved", systemImage: "checkmark")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                    }
                    summary
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Button(action: onClose) {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 30, height: 30)
                        .background(Color.white.opacity(0.12), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Hide")
                .accessibilityIdentifier("camera_review_close")
            }

            VStack(alignment: .leading, spacing: 4) {
                if moment.kind != .dayCover {
                    Toggle(isOn: Binding(
                        get: { moment.useAsDayCover },
                        set: { visual.setDayCover(moment, $0) }
                    )) {
                        Label("Set as Today’s Vibes Cover", systemImage: "sparkles")
                            .font(.subheadline)
                    }
                    .toggleStyle(YapSwitchStyle())
                    .accessibilityHint(showsPhotoCovers ? "" : YapPhotoCoverCopy.offExplanation)
                    .accessibilityIdentifier("camera_review_cover_toggle")
                } else {
                    Label("Today’s Vibes Cover", systemImage: "sparkles")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                // The choice is kept either way. Off, Vibes does not show it, and the
                // card does not let it look as if it did.
                if !showsPhotoCovers {
                    Label(YapPhotoCoverCopy.offNote, systemImage: "eye.slash")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("camera_review_cover_off_note")
                }
            }

            HStack(spacing: 10) {
                Button {
                    visual.toggleVoiceCaption(for: moment)
                } label: {
                    HStack(spacing: 8) {
                        if isCaptioning {
                            YapWaveformView(level: visual.captionLevel, isActive: true, barCount: 5, tint: .black, maxBarHeight: 16)
                            Text("Done")
                        } else {
                            Image(systemName: "mic.fill")
                            Text(moment.trimmedCaption == nil ? "Voice Caption" : "Redo Caption")
                        }
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(isCaptioning ? Color.black : Color.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 42)
                    .background(isCaptioning ? Color.white : Color.white.opacity(0.14), in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(!isCaptioning && !visual.canRecordCaption)
                .opacity(!isCaptioning && !visual.canRecordCaption ? 0.4 : 1)
                .accessibilityLabel(isCaptioning ? "Finish Voice Caption" : "Record Voice Caption")
                .accessibilityIdentifier("camera_review_caption_button")

                Button(role: .destructive, action: onDelete) {
                    Image(systemName: "trash")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 42, height: 42)
                        .background(Color.white.opacity(0.14), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Delete Photo")
                .accessibilityIdentifier("camera_review_delete")
            }
        }
        .padding(14)
        .foregroundStyle(.white)
        .yapCameraGlass(in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .accessibilityIdentifier("camera_review_card")
    }

    /// The caption being dictated, the caption, the text in the photo, or that it is being read.
    @ViewBuilder
    private var summary: some View {
        if isCaptioning {
            Text(visual.captionPartial.isEmpty ? "Listening…" : visual.captionPartial)
                .font(.footnote)
                .lineLimit(2)
                .accessibilityIdentifier("camera_review_caption_partial")
        } else {
            if let caption = moment.trimmedCaption {
                Text(caption)
                    .font(.footnote.weight(.medium))
                    .lineLimit(2)
                    .accessibilityIdentifier("camera_review_caption")
            }
            if let text = moment.trimmedOCRText {
                Text(YapVisualOCRText.preview(text))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(moment.trimmedCaption == nil ? 2 : 1)
                    .accessibilityIdentifier("camera_review_ocr")
            } else if visual.readingIDs.contains(moment.id) {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.mini)
                    Text("Reading text…")
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
            } else if moment.trimmedCaption == nil {
                Text(moment.kind.readsText ? "No text found" : moment.capturedAt.formatted(date: .omitted, time: .shortened))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - Presenting the Camera

/// Puts the camera over the whole app whenever something asks for it: the Ambient tab's
/// camera button, the capture intent, or `yap://camera`.
struct YapCameraCaptureHost: ViewModifier {
    @EnvironmentObject private var model: YapAppModel
    @ObservedObject private var visual = YapVisualCaptureService.shared

    func body(content: Content) -> some View {
        content.fullScreenCover(isPresented: $visual.isCameraPresented) {
            YapCameraCaptureView()
                .environmentObject(model)
                .environmentObject(model.sync)
        }
    }
}

// MARK: - Simulator Sample

#if DEBUG && targetEnvironment(simulator)
enum YapCameraSample {
    /// A whiteboard drawn in code, as the JPEG a camera would hand over.
    static func whiteboardPhoto() -> Data {
        let size = CGSize(width: 2_000, height: 1_500)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor(white: 0.96, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: size))
            let lines: [(String, UIColor, CGFloat)] = [
                ("LAUNCH PLAN", UIColor(red: 0.05, green: 0.15, blue: 0.6, alpha: 1), 150),
                ("Ship beta Friday", .darkGray, 110),
                ("QA sign-off Thursday", .darkGray, 110),
                ("Budget 42K approved", UIColor(red: 0.75, green: 0.1, blue: 0.1, alpha: 1), 110)
            ]
            var y: CGFloat = 170
            for (text, color, pointSize) in lines {
                let attributes: [NSAttributedString.Key: Any] = [
                    .font: UIFont.systemFont(ofSize: pointSize, weight: .bold),
                    .foregroundColor: color
                ]
                (text as NSString).draw(at: CGPoint(x: 150, y: y), withAttributes: attributes)
                y += pointSize * 2.1
            }
        }
        return image.jpegData(compressionQuality: 0.92) ?? Data()
    }
}
#endif
