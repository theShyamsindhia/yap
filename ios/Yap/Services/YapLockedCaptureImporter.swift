import Foundation
import LockedCameraCapture
import YapCore

/// Brings the photos taken in Yap's locked camera into Yap.
///
/// The locked camera (`YapLockedCameraCapture`, a separate extension) runs while the
/// iPhone is locked and can only write into a folder the system lends it. iOS hands those
/// folders to the app once it runs: all of them when it starts, and each new one as it
/// appears. Every photo in one goes through `YapVisualCaptureService.capture`, the same
/// door a photo from Yap's own camera uses, so its text is read, it joins the meeting that
/// was being recorded, and it syncs like the rest. A folder is handed back to the system
/// once everything in it is in.
@available(iOS 18.0, *)
@MainActor
final class YapLockedCaptureImporter {
    static let shared = YapLockedCaptureImporter()

    private var ledger = YapLockedCaptureLedger()
    private var listening: Task<Void, Never>?

    private init() {}

    /// Starts following the system's list of session folders. Safe to call more than once.
    func start() {
        guard listening == nil else { return }
        listening = Task { [weak self] in
            for await update in LockedCameraCaptureManager.shared.sessionContentUpdates {
                guard let self else { return }
                switch update {
                case .initial(let urls):
                    for url in urls {
                        await self.importSession(at: url)
                    }
                case .added(let url):
                    await self.importSession(at: url)
                case .removed:
                    break
                @unknown default:
                    break
                }
            }
        }
    }

    /// Tells the locked camera what to open on, the next time it is used: a whiteboard
    /// while a meeting is being recorded, a moment otherwise. Written as Yap leaves the
    /// screen, which is the last chance before the phone is locked.
    func publishContext(isMeetingActive: Bool) {
        let context = YapCameraCaptureContext(
            preferredKind: isMeetingActive ? .whiteboard : .ambientPhoto,
            isMeetingActive: isMeetingActive
        )
        Task {
            try? await YapCaptureVisualNoteIntent.updateAppContext(context)
        }
    }

    /// The locked camera handed over to Yap ("Open Yap"): take in what it has, now.
    func importPending() async {
        for url in LockedCameraCaptureManager.shared.sessionContentURLs {
            await importSession(at: url)
        }
    }

    private func importSession(at directory: URL) async {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        let files = YapLockedCaptureFile.photos(inDirectoryListing: names)
        var imported = 0
        var failed = 0
        for file in files {
            // Announced twice, or asked for while the first pass is still reading it.
            guard ledger.claim(file) else { continue }
            let url = directory.appendingPathComponent(file.fileName)
            let data = await Task.detached(priority: .utility) { try? Data(contentsOf: url) }.value
            guard let data,
                  await YapVisualCaptureService.shared.capture(
                      photoData: data, kind: file.kind, capturedAt: file.capturedAt
                  ) != nil
            else {
                failed += 1
                ledger.release(file)
                continue
            }
            imported += 1
            try? FileManager.default.removeItem(at: url)
        }
        guard !files.isEmpty || !names.isEmpty else { return }
        yapLog(.app, "locked_camera.imported", ["photos": imported, "failed": failed, "files": names.count])
        // Everything Yap could read is in: the folder goes back to the system. One with a
        // photo that would not import is kept for the next launch.
        if failed == 0 {
            try? await LockedCameraCaptureManager.shared.invalidateSessionContent(at: directory)
        }
    }
}
