import AVFoundation
import AVKit
import ExtensionKit
import LockedCameraCapture
import SwiftUI
import UIKit
import YapCore

// Yap's camera while the iPhone is locked.
//
// iOS runs this extension when Yap is the app chosen for the hardware capture button or a
// capture control and the phone has not been unlocked. It is a small camera of its own: a
// viewfinder, a shutter, and three kinds of photo. It cannot reach the shared container or
// the network from here, so it does one thing with a photo: writes it into the folder the
// system lends it (`LockedCameraCaptureSession.sessionContentURL`), named so that the app
// knows what it is and which meeting it was taken in (`YapLockedCaptureFile`). Yap picks
// the photos up the next time it runs
// (`YapLockedCaptureImporter`), reads their text there, and files them like any other.
//
// This is the only one of Yap's extensions that links AVFoundation. The keyboard and the
// widget extension must not, and none of this file is compiled into either.

@main
struct YapLockedCameraCapture: LockedCameraCaptureExtension {
    var body: some LockedCameraCaptureExtensionScene {
        LockedCameraCaptureUIScene { session in
            YapLockedCaptureView(session: session)
        }
    }
}

// MARK: - Camera

/// The capture session, off the main thread, and the photos it writes.
final class YapLockedCamera: NSObject, ObservableObject, @unchecked Sendable {
    enum Status: Equatable {
        case starting
        case running
        case denied
        case unavailable
    }

    @Published private(set) var status: Status = .starting
    /// Photos written to the session folder so far.
    @Published private(set) var savedCount = 0
    /// A photo is being taken or written.
    @Published private(set) var isCapturing = false
    /// The last save failed: the shutter says so once.
    @Published private(set) var lastSaveFailed = false

    let session = AVCaptureSession()

    private let queue = DispatchQueue(label: "app.yap.locked-camera.session")
    private let output = AVCapturePhotoOutput()
    private let lifecycle = YapCameraLifecycle()
    private var isConfigured = false
    private let contentURL: URL
    /// What a photo was taken as: its kind, and the meeting being recorded at the time.
    private struct Shot {
        var kind: YapVisualMomentKind
        var meetingId: UUID?
    }

    /// Each photo in flight, by the capture's unique ID. The photo comes back on a queue
    /// of the system's choosing, so it is read under a lock.
    private let pendingLock = NSLock()
    private var pendingShots: [Int64: Shot] = [:]

    private func remember(_ shot: Shot, for id: Int64) {
        pendingLock.lock()
        pendingShots[id] = shot
        pendingLock.unlock()
    }

    private func takeShot(for id: Int64) -> Shot {
        pendingLock.lock()
        defer { pendingLock.unlock() }
        return pendingShots.removeValue(forKey: id) ?? Shot(kind: .whiteboard, meetingId: nil)
    }

    init(contentURL: URL) {
        self.contentURL = contentURL
        super.init()
    }

    // MARK: Lifecycle

    func start() {
        let ticket = lifecycle.start()
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            run(ticket)
        case .notDetermined:
            // Locked, the system cannot ask: the answer is "no" until Yap has been opened
            // once and allowed. Unlocked, this asks.
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                guard let self, self.lifecycle.isCurrent(ticket) else { return }
                if granted {
                    self.run(ticket)
                } else {
                    self.publish(.denied)
                }
            }
        default:
            publish(.denied)
        }
    }

    func stop() {
        lifecycle.stop()
        queue.async { [weak self] in
            guard let self, self.session.isRunning else { return }
            self.session.stopRunning()
        }
    }

    private func run(_ ticket: Int) {
        queue.async { [weak self] in
            guard let self, self.lifecycle.isCurrent(ticket) else { return }
            if !self.isConfigured {
                guard self.configure() else {
                    self.publish(.unavailable)
                    return
                }
                self.isConfigured = true
            }
            if !self.session.isRunning {
                self.session.startRunning()
            }
            // The viewfinder went away while the session was starting.
            guard self.lifecycle.isCurrent(ticket) else {
                self.session.stopRunning()
                return
            }
            self.publish(self.session.isRunning ? .running : .unavailable)
        }
    }

    private func configure() -> Bool {
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
                ?? AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device) else { return false }
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        session.sessionPreset = .photo
        guard session.canAddInput(input), session.canAddOutput(output) else { return false }
        session.addInput(input)
        session.addOutput(output)
        output.maxPhotoQualityPrioritization = .balanced
        // The hardware button's own zoom and exposure sliders, where the phone has them.
        if session.supportsControls {
            let controls: [AVCaptureControl] = [
                AVCaptureSystemZoomSlider(device: device),
                AVCaptureSystemExposureBiasSlider(device: device)
            ]
            for control in controls where session.canAddControl(control) {
                session.addControl(control)
            }
            session.setControlsDelegate(self, queue: queue)
        }
        return true
    }

    private func publish(_ status: Status) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.status != status else { return }
            self.status = status
        }
    }

    // MARK: Shutter

    /// Takes one photo of `kind`, for the meeting being recorded if there is one. A press
    /// while another is being taken is dropped.
    func capture(kind: YapVisualMomentKind, meetingId: UUID?) {
        guard status == .running, !isCapturing else { return }
        isCapturing = true
        lastSaveFailed = false
        queue.async { [weak self] in
            guard let self else { return }
            let settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.jpeg])
            settings.photoQualityPrioritization = .balanced
            self.remember(Shot(kind: kind, meetingId: meetingId), for: settings.uniqueID)
            self.output.capturePhoto(with: settings, delegate: self)
        }
    }

    /// Writes one photo into the session folder under the name the app reads it by, which
    /// says what it is and which meeting it was taken in. Atomically: the app never finds
    /// half a file, or a photo without its meeting.
    private func save(_ data: Data, shot: Shot) -> Bool {
        let file = YapLockedCaptureFile(kind: shot.kind, meetingId: shot.meetingId)
        do {
            try FileManager.default.createDirectory(at: contentURL, withIntermediateDirectories: true)
            try data.write(to: contentURL.appendingPathComponent(file.fileName), options: .atomic)
            return true
        } catch {
            return false
        }
    }
}

extension YapLockedCamera: AVCapturePhotoCaptureDelegate {
    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        let shot = takeShot(for: photo.resolvedSettings.uniqueID)
        var saved = false
        if error == nil, let data = photo.fileDataRepresentation() {
            saved = save(data, shot: shot)
        }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.isCapturing = false
            if saved {
                self.savedCount += 1
            } else {
                self.lastSaveFailed = true
            }
        }
    }
}

extension YapLockedCamera: AVCaptureSessionControlsDelegate {
    func sessionControlsDidBecomeActive(_ session: AVCaptureSession) {}
    func sessionControlsWillEnterFullscreenAppearance(_ session: AVCaptureSession) {}
    func sessionControlsWillExitFullscreenAppearance(_ session: AVCaptureSession) {}
    func sessionControlsDidBecomeInactive(_ session: AVCaptureSession) {}
}

// MARK: - Viewfinder

/// The live picture. Its layer is the preview layer, so it is never a frame behind.
final class YapLockedPreviewView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }

    /// The hardware capture button and both volume buttons, as a shutter.
    var onShutter: (() -> Void)?
    private var captureInteraction: AVCaptureEventInteraction?

    var previewLayer: AVCaptureVideoPreviewLayer {
        // The layer class above is what makes this cast hold.
        layer as! AVCaptureVideoPreviewLayer
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            installCaptureInteraction()
        } else if let captureInteraction {
            removeInteraction(captureInteraction)
            self.captureInteraction = nil
        }
    }

    /// One click, on release, exactly as in the system camera.
    private func installCaptureInteraction() {
        guard captureInteraction == nil else { return }
        let interaction = AVCaptureEventInteraction { [weak self] event in
            guard let self, self.window != nil, event.phase == .ended else { return }
            self.onShutter?()
        }
        addInteraction(interaction)
        captureInteraction = interaction
    }
}

struct YapLockedPreview: UIViewRepresentable {
    let session: AVCaptureSession
    let onShutter: () -> Void

    func makeUIView(context: Context) -> YapLockedPreviewView {
        let view = YapLockedPreviewView()
        view.backgroundColor = .black
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspectFill
        view.onShutter = onShutter
        return view
    }

    func updateUIView(_ view: YapLockedPreviewView, context: Context) {
        view.onShutter = onShutter
    }
}

// MARK: - Screen

/// The locked camera: viewfinder edge to edge, the three kinds of photo, a shutter, and
/// a way into Yap for anything more.
struct YapLockedCaptureView: View {
    let session: LockedCameraCaptureSession

    @StateObject private var camera: YapLockedCamera
    @State private var kind: YapVisualMomentKind = .whiteboard
    /// The meeting Yap was recording when it last said: every photo taken here is its.
    @State private var meetingId: UUID?
    @State private var flash = false
    @State private var isOpeningApp = false
    @Environment(\.scenePhase) private var scenePhase

    init(session: LockedCameraCaptureSession) {
        self.session = session
        _camera = StateObject(wrappedValue: YapLockedCamera(contentURL: session.sessionContentURL))
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            switch camera.status {
            case .running, .starting:
                YapLockedPreview(session: camera.session, onShutter: takePhoto)
                    .ignoresSafeArea()
                    .overlay {
                        // The shutter's blink.
                        Color.white
                            .opacity(flash ? 0.55 : 0)
                            .ignoresSafeArea()
                            .allowsHitTesting(false)
                    }
            case .denied:
                message(
                    symbol: "camera.fill",
                    title: "Camera Access Is Off",
                    detail: "Open Yap and allow the camera, then try again."
                )
            case .unavailable:
                message(
                    symbol: "exclamationmark.triangle.fill",
                    title: "Camera Unavailable",
                    detail: "Yap couldn’t start the camera."
                )
            }

            VStack(spacing: 0) {
                topBar
                Spacer(minLength: 0)
                if camera.status == .running || camera.status == .starting {
                    bottomBar
                }
            }
        }
        .preferredColorScheme(.dark)
        .task {
            await adoptAppContext()
        }
        .onAppear { camera.start() }
        .onDisappear { camera.stop() }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                camera.start()
                // Back from somewhere a meeting can be started or ended.
                Task { await adoptMeeting() }
            case .background: camera.stop()
            default: break
            }
        }
    }

    // MARK: Chrome

    private var topBar: some View {
        HStack {
            if camera.savedCount > 0 {
                Label(
                    camera.savedCount == 1 ? "1 saved" : "\(camera.savedCount) saved",
                    systemImage: "checkmark.circle.fill"
                )
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .frame(height: 32)
                .background(.black.opacity(0.45), in: Capsule())
                .accessibilityIdentifier("locked_camera_saved_count")
            } else if camera.lastSaveFailed {
                Label("Couldn’t save that one", systemImage: "exclamationmark.circle.fill")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .frame(height: 32)
                    .background(.black.opacity(0.45), in: Capsule())
            }
            Spacer()
            Button {
                openYap()
            } label: {
                HStack(spacing: 5) {
                    Text("Open Yap")
                    Image(systemName: "arrow.up.forward")
                        .font(.caption.weight(.bold))
                }
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .frame(height: 32)
                .background(.black.opacity(0.45), in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(isOpeningApp)
            .accessibilityIdentifier("locked_camera_open_app")
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
    }

    private var bottomBar: some View {
        VStack(spacing: 18) {
            HStack(spacing: 6) {
                ForEach(YapCameraCaptureContext.lockedKinds) { option in
                    let isOn = option == kind
                    Button {
                        kind = option
                    } label: {
                        Text(Self.title(for: option))
                            .font(.subheadline.weight(isOn ? .semibold : .regular))
                            .foregroundStyle(isOn ? .black : .white)
                            .padding(.horizontal, 14)
                            .frame(height: 34)
                            .background(isOn ? Color.white : Color.black.opacity(0.45), in: Capsule())
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isOn ? .isSelected : [])
                    .accessibilityIdentifier("locked_camera_kind_\(option.rawValue)")
                }
            }

            Button(action: takePhoto) {
                ZStack {
                    Circle()
                        .strokeBorder(.white, lineWidth: 4)
                        .frame(width: 76, height: 76)
                    Circle()
                        .fill(.white)
                        .frame(width: 62, height: 62)
                        .scaleEffect(camera.isCapturing ? 0.86 : 1)
                        .animation(.snappy(duration: 0.12), value: camera.isCapturing)
                }
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(camera.status != .running)
            .opacity(camera.status == .running ? 1 : 0.5)
            .accessibilityLabel("Take Photo")
            .accessibilityIdentifier("locked_camera_shutter")

            Text("Saved to Yap. Text is read once your phone is unlocked.")
                .font(.caption)
                .foregroundStyle(.white.opacity(0.75))
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 22)
        .padding(.top, 18)
        .frame(maxWidth: .infinity)
        .background(
            LinearGradient(colors: [.clear, .black.opacity(0.6)], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
        )
    }

    private func message(symbol: String, title: String, detail: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.largeTitle)
                .foregroundStyle(.white.opacity(0.8))
            Text(title)
                .font(.headline)
                .foregroundStyle(.white)
            Text(detail)
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.7))
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 32)
    }

    private static func title(for kind: YapVisualMomentKind) -> String {
        switch kind {
        case .whiteboard: return "Whiteboard"
        case .slide: return "Slide"
        case .ambientPhoto: return "Moment"
        case .dayCover: return "Cover"
        }
    }

    // MARK: Actions

    private func takePhoto() {
        guard camera.status == .running, !camera.isCapturing else { return }
        camera.capture(kind: kind, meetingId: meetingId)
        withAnimation(.easeOut(duration: 0.06)) { flash = true }
        withAnimation(.easeIn(duration: 0.18).delay(0.06)) { flash = false }
    }

    /// What Yap last said the camera should open on: a whiteboard while a meeting is
    /// being recorded, for one. And which meeting that is, for the photos' names.
    private func adoptAppContext() async {
        guard let context = try? await YapCaptureVisualNoteIntent.appContext else { return }
        kind = context.lockedKind
        meetingId = context.meetingId
    }

    /// The meeting alone, when the camera comes back to the front: the kind is the user's
    /// by then.
    private func adoptMeeting() async {
        guard let context = try? await YapCaptureVisualNoteIntent.appContext else { return }
        meetingId = context.meetingId
    }

    /// Hands over to Yap's own camera. iOS asks for the passcode or a glance first; the
    /// photos taken here are already in the session folder and are picked up there.
    private func openYap() {
        guard !isOpeningApp else { return }
        isOpeningApp = true
        let activity = NSUserActivity(activityType: NSUserActivityTypeLockedCameraCapture)
        activity.userInfo = [YapLockedCaptureFile.prefix: kind.rawValue]
        Task {
            try? await session.openApplication(for: activity)
            isOpeningApp = false
        }
    }
}
