import AVFoundation
import AppKit
import CoreGraphics
import SwiftUI

// MARK: - The Mac's camera, for Quick Capture

/// One camera the Mac can see: built in, plugged in, or an iPhone through Continuity Camera.
struct QuickCaptureDevice: Identifiable, Equatable {
    let id: String
    let name: String
    let isContinuity: Bool

    var symbol: String { isContinuity ? "iphone" : "desktopcomputer" }
}

/// Runs the camera for the Quick Capture panel: a live preview, a still, or a short silent clip.
/// The session lives only while the panel is open, and everything it captures is handed straight
/// to the attachment store. Session work happens on its own queue; what the view reads is
/// published on the main thread.
final class QuickCaptureCamera: NSObject, ObservableObject, @unchecked Sendable {
    enum Mode: String, CaseIterable, Identifiable {
        case photo = "Photo"
        case video = "Video"
        var id: String { rawValue }
    }

    enum Availability: Equatable {
        /// Nothing has been asked of the camera yet.
        case idle
        case starting
        case live
        /// The user has not been asked, and this build may ask.
        case needsPermission
        case denied
        case noCamera
        /// This build of Yap carries no camera usage description, so it must not ask.
        case unsupported
        case failed

        var message: String {
            switch self {
            case .idle, .starting: return "Starting the camera…"
            case .live: return ""
            case .needsPermission: return "Yap needs your permission to use the camera."
            case .denied: return "Camera access is off for Yap. Turn it on in System Settings › Privacy & Security › Camera."
            case .noCamera: return "No camera is connected."
            case .unsupported: return "This build of Yap can’t use the camera. Rebuild the app to add camera access."
            case .failed: return "The camera couldn’t be started."
            }
        }
    }

    /// The longest clip Quick Capture records.
    static let maxClipSeconds: Double = 60

    @Published private(set) var availability: Availability = .idle
    @Published private(set) var devices: [QuickCaptureDevice] = []
    @Published private(set) var selectedDeviceID: String?
    @Published var mode: Mode = .photo
    @Published private(set) var isRecording = false
    @Published private(set) var recordingStartedAt: Date?
    @Published private(set) var isCapturing = false

    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "yap.quick-capture.camera", qos: .userInitiated)
    private let photoOutput = AVCapturePhotoOutput()
    private let movieOutput = AVCaptureMovieFileOutput()
    private var input: AVCaptureDeviceInput?
    private var configured = false
    private var photoCompletion: ((Data?) -> Void)?
    private var movieCompletion: ((URL?) -> Void)?
    private var observers: [NSObjectProtocol] = []

    /// Whether this build may ask for the camera at all. Asking without a usage description
    /// ends the process, so a build without one never asks.
    static var buildSupportsCamera: Bool {
        Bundle.main.object(forInfoDictionaryKey: "NSCameraUsageDescription") != nil
    }

    static func discover() -> [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera],
            mediaType: .video, position: .unspecified
        ).devices
    }

    static func describe(_ device: AVCaptureDevice) -> QuickCaptureDevice {
        QuickCaptureDevice(
            id: device.uniqueID, name: device.localizedName,
            isContinuity: device.deviceType == .continuityCamera || device.isContinuityCamera)
    }

    /// The camera to open first: the one chosen last time if it is still there, else the Mac's
    /// own before an iPhone, else whatever there is.
    static func preferred(_ devices: [QuickCaptureDevice], remembered: String?) -> QuickCaptureDevice? {
        if let remembered, let match = devices.first(where: { $0.id == remembered }) { return match }
        return devices.first(where: { !$0.isContinuity }) ?? devices.first
    }

    private static let rememberedKey = "yap.quickCapture.cameraID"

    // MARK: Lifecycle

    /// Opens the camera, asking for permission first when it has never been asked.
    func start() {
        guard Self.buildSupportsCamera else {
            availability = .unsupported
            return
        }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            begin()
        case .notDetermined:
            availability = .needsPermission
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                DispatchQueue.main.async {
                    guard let self else { return }
                    if granted { self.begin() } else { self.availability = .denied }
                }
            }
        case .denied, .restricted:
            availability = .denied
        @unknown default:
            availability = .denied
        }
    }

    private func begin() {
        availability = .starting
        watchDevices()
        refreshDevices()
        let wanted = Self.preferred(devices, remembered: UserDefaults.standard.string(forKey: Self.rememberedKey))?.id
        queue.async { [weak self] in
            guard let self else { return }
            self.configureIfNeeded()
            let opened = self.open(deviceID: wanted)
            if opened, !self.session.isRunning { self.session.startRunning() }
            let running = self.session.isRunning
            DispatchQueue.main.async {
                self.selectedDeviceID = opened ? wanted : nil
                self.availability = opened && running ? .live : (self.devices.isEmpty ? .noCamera : .failed)
            }
        }
    }

    /// Closes the camera: the light goes out, and a clip being recorded is finished and kept.
    func stop() {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
        queue.async { [weak self] in
            guard let self else { return }
            if self.movieOutput.isRecording { self.movieOutput.stopRecording() }
            if self.session.isRunning { self.session.stopRunning() }
            DispatchQueue.main.async {
                if self.availability == .live || self.availability == .starting { self.availability = .idle }
            }
        }
    }

    private func watchDevices() {
        guard observers.isEmpty else { return }
        for name in [AVCaptureDevice.wasConnectedNotification, AVCaptureDevice.wasDisconnectedNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.devicesChanged()
            })
        }
    }

    private func refreshDevices() {
        let found = Self.discover().map(Self.describe)
        if found != devices { devices = found }
    }

    private func devicesChanged() {
        refreshDevices()
        // The camera in use was unplugged: move to another, or say there is none.
        if let selectedDeviceID, !devices.contains(where: { $0.id == selectedDeviceID }) {
            if let next = Self.preferred(devices, remembered: nil) {
                select(next.id)
            } else {
                self.selectedDeviceID = nil
                availability = .noCamera
            }
        } else if selectedDeviceID == nil, availability == .noCamera, let next = Self.preferred(devices, remembered: nil) {
            select(next.id)
        }
    }

    /// Switches to another camera.
    func select(_ deviceID: String) {
        guard deviceID != selectedDeviceID, !isRecording else { return }
        UserDefaults.standard.set(deviceID, forKey: Self.rememberedKey)
        queue.async { [weak self] in
            guard let self else { return }
            self.configureIfNeeded()
            let opened = self.open(deviceID: deviceID)
            if opened, !self.session.isRunning { self.session.startRunning() }
            DispatchQueue.main.async {
                if opened {
                    self.selectedDeviceID = deviceID
                    self.availability = .live
                } else {
                    self.availability = .failed
                }
            }
        }
    }

    // MARK: Session (on `queue`)

    private func configureIfNeeded() {
        guard !configured else { return }
        configured = true
        session.beginConfiguration()
        if session.canSetSessionPreset(.high) { session.sessionPreset = .high }
        if session.canAddOutput(photoOutput) { session.addOutput(photoOutput) }
        if session.canAddOutput(movieOutput) { session.addOutput(movieOutput) }
        movieOutput.maxRecordedDuration = CMTime(seconds: Self.maxClipSeconds, preferredTimescale: 600)
        // A clip ends before it would be too large to attach, rather than being turned away.
        movieOutput.maxRecordedFileSize = Int64(AmbientLocalAttachmentStore.maxBytes - 4 * 1024 * 1024)
        session.commitConfiguration()
    }

    private func open(deviceID: String?) -> Bool {
        guard let deviceID, let device = Self.discover().first(where: { $0.uniqueID == deviceID }),
              let next = try? AVCaptureDeviceInput(device: device)
        else { return false }
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        if let input { session.removeInput(input) }
        guard session.canAddInput(next) else {
            if let input, session.canAddInput(input) { session.addInput(input) }
            return false
        }
        session.addInput(next)
        input = next
        return true
    }

    // MARK: Capture

    /// Takes a still. `completion` hears its JPEG on the main thread, or nil.
    func snapPhoto(completion: @escaping (Data?) -> Void) {
        guard availability == .live, !isCapturing, !isRecording else {
            completion(nil)
            return
        }
        isCapturing = true
        queue.async { [weak self] in
            guard let self, self.session.isRunning, self.photoOutput.connection(with: .video) != nil else {
                DispatchQueue.main.async {
                    self?.isCapturing = false
                    completion(nil)
                }
                return
            }
            self.photoCompletion = completion
            let settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.jpeg])
            self.photoOutput.capturePhoto(with: settings, delegate: self)
        }
    }

    /// Starts a clip, or finishes the one being recorded. `completion` hears the finished clip's
    /// temporary file on the main thread, or nil; the caller removes it.
    func toggleClip(completion: @escaping (URL?) -> Void) {
        guard availability == .live else {
            completion(nil)
            return
        }
        if isRecording {
            queue.async { [weak self] in
                if self?.movieOutput.isRecording == true { self?.movieOutput.stopRecording() }
            }
            return
        }
        let url = Self.temporaryClipURL()
        isRecording = true
        recordingStartedAt = Date()
        queue.async { [weak self] in
            guard let self, self.session.isRunning, self.movieOutput.connection(with: .video) != nil else {
                DispatchQueue.main.async {
                    self?.isRecording = false
                    self?.recordingStartedAt = nil
                    completion(nil)
                }
                return
            }
            self.movieCompletion = completion
            self.movieOutput.startRecording(to: url, recordingDelegate: self)
        }
    }

    /// A file in this user's own temporary folder, named for nothing but a UUID.
    static func temporaryClipURL() -> URL {
        QuickCaptureScratch.url(extension: "mov")
    }
}

extension QuickCaptureCamera: AVCapturePhotoCaptureDelegate {
    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        let data = error == nil ? photo.fileDataRepresentation() : nil
        let completion = photoCompletion
        photoCompletion = nil
        DispatchQueue.main.async { [weak self] in
            self?.isCapturing = false
            completion?(data)
        }
    }
}

extension QuickCaptureCamera: AVCaptureFileOutputRecordingDelegate {
    func fileOutput(
        _ output: AVCaptureFileOutput, didFinishRecordingTo outputFileURL: URL,
        from connections: [AVCaptureConnection], error: Error?
    ) {
        // Reaching the longest clip length is how a clip is meant to end, not a failure.
        let finished = (error as NSError?)?.userInfo[AVErrorRecordingSuccessfullyFinishedKey] as? Bool
        let ok = error == nil || finished == true
        let completion = movieCompletion
        movieCompletion = nil
        if !ok { unlink(outputFileURL.path) }
        DispatchQueue.main.async { [weak self] in
            self?.isRecording = false
            self?.recordingStartedAt = nil
            completion?(ok ? outputFileURL : nil)
        }
    }
}

/// Where a capture sits for the moment between being made and being kept: a folder of this
/// user's own, readable by no one else.
enum QuickCaptureScratch {
    static var directory: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("yap-quick-capture", isDirectory: true)
    }

    static func url(extension ext: String) -> URL {
        let directory = directory
        try? FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return directory.appendingPathComponent("\(UUID().uuidString).\(ext)", isDirectory: false)
    }

    /// Whether `url` is one of these temporary files.
    static func holds(_ url: URL) -> Bool {
        url.deletingLastPathComponent().standardizedFileURL.path == directory.standardizedFileURL.path
    }

    /// Removes whatever an interrupted capture left behind.
    static func sweep() {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        for name in names { unlink(directory.appendingPathComponent(name).path) }
    }
}

/// The live picture from the camera.
struct QuickCapturePreviewView: NSViewRepresentable {
    let session: AVCaptureSession

    func makeNSView(context: Context) -> PreviewHost {
        let view = PreviewHost()
        view.previewLayer.session = session
        return view
    }

    func updateNSView(_ nsView: PreviewHost, context: Context) {
        if nsView.previewLayer.session !== session { nsView.previewLayer.session = session }
    }

    final class PreviewHost: NSView {
        let previewLayer = AVCaptureVideoPreviewLayer()

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
            previewLayer.videoGravity = .resizeAspectFill
            previewLayer.backgroundColor = NSColor.black.cgColor
            layer = previewLayer
        }

        required init?(coder: NSCoder) { nil }
    }
}

// MARK: - A region of the screen

/// Grabs a region of the screen with the system's own picker (`screencapture -i`), into a
/// temporary file that is handed on and then removed. Cancelling leaves nothing behind.
enum ScreenRegionGrabber {
    enum Outcome: Equatable {
        case captured(URL)
        case cancelled
        /// Screen Recording is not allowed for Yap. The system has been asked to show its prompt.
        case permissionDenied
        case failed
    }

    static let tool = URL(fileURLWithPath: "/usr/sbin/screencapture")

    /// What the tool is asked to do: pick a region interactively, no sound, PNG, to `url`.
    static func arguments(output url: URL) -> [String] {
        ["-i", "-x", "-t", "png", url.path]
    }

    /// What a finished run means: a real picture was written, or the user pressed Escape.
    static func outcome(exitStatus: Int32, output url: URL) -> Outcome {
        guard let stamp = PhoneSyncFileStamp.of(url), stamp.size > 0 else {
            unlink(url.path)
            return exitStatus == 0 || exitStatus == 1 ? .cancelled : .failed
        }
        return .captured(url)
    }

    /// Whether Yap may record the screen. Asks the system to show its prompt when it may not.
    static func hasPermission(requestIfNeeded: Bool = true) -> Bool {
        if CGPreflightScreenCaptureAccess() { return true }
        if requestIfNeeded { CGRequestScreenCaptureAccess() }
        return false
    }

    /// Lets the user drag over part of the screen. `completion` hears the outcome on the main
    /// thread; a captured file is the caller's to remove.
    static func grab(completion: @escaping (Outcome) -> Void) {
        guard hasPermission() else {
            completion(.permissionDenied)
            return
        }
        guard FileManager.default.isExecutableFile(atPath: tool.path) else {
            completion(.failed)
            return
        }
        let output = QuickCaptureScratch.url(extension: "png")
        let process = Process()
        process.executableURL = tool
        process.arguments = arguments(output: output)
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { finished in
            let result = outcome(exitStatus: finished.terminationStatus, output: output)
            DispatchQueue.main.async { completion(result) }
        }
        do {
            try process.run()
        } catch {
            completion(.failed)
        }
    }
}

extension AppStore {
    /// Grabs a region of the screen and attaches it to whatever is live. `willGrab` is called
    /// just before the picker opens and `didGrab` when it has closed, so a panel can step out
    /// of the picture.
    func grabScreenRegion(willGrab: (() -> Void)? = nil, didGrab: (() -> Void)? = nil) {
        let target = liveAttachmentTarget
        let taken = Date()
        willGrab?()
        // A beat for a panel that stepped aside to be off the screen before the picker opens.
        DispatchQueue.main.asyncAfter(deadline: .now() + (willGrab == nil ? 0 : 0.18)) { [weak self] in
            ScreenRegionGrabber.grab { [weak self] outcome in
                didGrab?()
                guard let self else { return }
                switch outcome {
                case .captured(let url):
                    self.attachments.attach(
                        urls: [url], as: .screenGrab, target: target, capturedAt: taken,
                        displayName: "Screen grab")
                case .cancelled:
                    break
                case .permissionDenied:
                    self.attachments.say("Allow Yap to record the screen in System Settings › Privacy & Security › Screen & System Audio Recording, then try again.", isError: true)
                case .failed:
                    self.attachments.say("Yap couldn’t grab the screen.", isError: true)
                }
            }
        }
    }
}
