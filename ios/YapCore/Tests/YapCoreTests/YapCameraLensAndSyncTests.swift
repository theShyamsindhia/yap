import XCTest
@testable import YapCore

/// The camera's lenses, Undo after the shutter, taking a photo back from the Mac, and
/// where a photo goes when the iPhone and the Mac are both recording.
///
/// The cameras themselves are in the app and in the locked camera extension, which are
/// not part of this package. What they decide is in YapCore and is tested for what it
/// does; how they are wired to it is checked by reading their source, as the earlier
/// builds' tests do.
final class YapCameraLensAndSyncTests: XCTestCase {
    // MARK: - Reading the Sources

    private var ios: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // YapCoreTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // YapCore
            .deletingLastPathComponent() // ios
    }

    private func source(_ path: String) throws -> String {
        try String(contentsOf: ios.appendingPathComponent(path), encoding: .utf8)
    }

    /// The source without its comments.
    private func code(_ source: String) -> String {
        source.components(separatedBy: .newlines)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .joined(separator: "\n")
    }

    /// From `opening` to the brace that closes it.
    private func block(
        in code: String,
        from opening: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) -> String {
        guard let start = code.range(of: opening) else {
            XCTFail("\(opening) is missing", file: file, line: line)
            return ""
        }
        var depth = 1
        var index = start.upperBound
        while index < code.endIndex {
            switch code[index] {
            case "{": depth += 1
            case "}":
                depth -= 1
                if depth == 0 { return String(code[start.lowerBound...index]) }
            default: break
            }
            index = code.index(after: index)
        }
        XCTFail("\(opening) is never closed", file: file, line: line)
        return ""
    }

    // MARK: - Helpers

    /// Answers each address from a script and records what was sent where.
    private final class ScriptedTransport: YapSyncTransport, @unchecked Sendable {
        struct Call {
            var request: YapHTTPRequest
            var endpoint: YapSyncEndpoint
            var timeout: TimeInterval
        }

        private let lock = NSLock()
        private var recorded: [Call] = []
        private let script: @Sendable (YapSyncEndpoint) throws -> YapHTTPResponse

        init(script: @escaping @Sendable (YapSyncEndpoint) throws -> YapHTTPResponse) {
            self.script = script
        }

        var calls: [Call] {
            lock.lock()
            defer { lock.unlock() }
            return recorded
        }

        func send(_ request: YapHTTPRequest, to endpoint: YapSyncEndpoint, timeout: TimeInterval) async throws -> YapHTTPResponse {
            lock.lock()
            recorded.append(Call(request: request, endpoint: endpoint, timeout: timeout))
            lock.unlock()
            return try script(endpoint)
        }
    }

    private func stops(
        ultraWide: Bool, switchOvers: [Double], min: Double = 1, max: Double
    ) -> [YapCameraLensOption] {
        YapCameraLensPlanner.options(
            hasUltraWide: ultraWide, switchOverZoomFactors: switchOvers, minZoom: min, maxZoom: max
        )
    }

    // MARK: - The Stops of Each Camera

    func testAProCameraOffersItsUltraWideItsMainLensATwoTimesCropAndItsTelephoto() {
        // Ultra-wide, wide and a 3× telephoto. The device counts from the ultra-wide:
        // the main lens starts at 2.0 and the telephoto at 6.0.
        let three = stops(ultraWide: true, switchOvers: [2, 6], max: 123.75)
        XCTAssertEqual(three.map(\.label), ["0.5", "1", "2", "3"])
        XCTAssertEqual(three.map(\.displayFactor), [0.5, 1, 2, 3])
        XCTAssertEqual(three.map(\.rawZoomFactor), [1, 2, 4, 6])
        XCTAssertEqual(three.map(\.id), ["0.5", "1", "2", "3"])

        // The same with a 5× telephoto, which starts at 10.0.
        let five = stops(ultraWide: true, switchOvers: [2, 10], max: 123.75)
        XCTAssertEqual(five.map(\.label), ["0.5", "1", "2", "5"])
        XCTAssertEqual(five.map(\.rawZoomFactor), [1, 2, 4, 10])

        // It opens on the main lens, never on the ultra-wide the device counts from.
        for switchOvers in [[2.0, 6.0], [2.0, 10.0]] {
            let opensOn = YapCameraLensPlanner.defaultZoomFactor(
                hasUltraWide: true, switchOverZoomFactors: switchOvers, minZoom: 1, maxZoom: 123.75
            )
            XCTAssertEqual(opensOn, 2)
            XCTAssertEqual(YapCameraLensPlanner.displayFactor(forRawZoom: opensOn, wideRawFactor: 2), 1)
        }
    }

    func testACameraWithAnUltraWideAndNoTelephotoOffersHalfOneAndTwo() {
        let dualWide = stops(ultraWide: true, switchOvers: [2], max: 12)
        XCTAssertEqual(dualWide.map(\.label), ["0.5", "1", "2"])
        XCTAssertEqual(dualWide.map(\.rawZoomFactor), [1, 2, 4])
        XCTAssertEqual(
            YapCameraLensPlanner.defaultZoomFactor(hasUltraWide: true, switchOverZoomFactors: [2], minZoom: 1, maxZoom: 12),
            2
        )
        // A device that names no switch-over is taken to change lens at 2.0, as they do.
        XCTAssertEqual(YapCameraLensPlanner.wideRawFactor(hasUltraWide: true, switchOverZoomFactors: []), 2)
        XCTAssertEqual(stops(ultraWide: true, switchOvers: [], max: 12).map(\.label), ["0.5", "1", "2"])
    }

    func testACameraWithATelephotoAndNoUltraWideCountsFromItsMainLens() {
        // Wide and a 2× telephoto: the telephoto is the 2×, and no crop is put beside it.
        let dual = stops(ultraWide: false, switchOvers: [2], max: 16)
        XCTAssertEqual(dual.map(\.label), ["1", "2"])
        XCTAssertEqual(dual.map(\.rawZoomFactor), [1, 2])
        XCTAssertEqual(
            YapCameraLensPlanner.defaultZoomFactor(hasUltraWide: false, switchOverZoomFactors: [2], minZoom: 1, maxZoom: 16),
            1
        )
        // A 2.5× telephoto keeps its own name, beside the 2× crop.
        let longer = stops(ultraWide: false, switchOvers: [2.5], max: 16)
        XCTAssertEqual(longer.map(\.label), ["1", "2", "2.5"])
        XCTAssertEqual(longer.map(\.rawZoomFactor), [1, 2, 2.5])
    }

    func testASingleLensOffersOneAndTwoAndNothingItCannotReach() {
        let single = stops(ultraWide: false, switchOvers: [], max: 16)
        XCTAssertEqual(single.map(\.label), ["1", "2"])
        XCTAssertEqual(single.map(\.rawZoomFactor), [1, 2])
        XCTAssertEqual(
            YapCameraLensPlanner.defaultZoomFactor(hasUltraWide: false, switchOverZoomFactors: [], minZoom: 1, maxZoom: 16),
            1
        )
        // A camera that cannot zoom to 2× has one stop, and so no picker.
        XCTAssertEqual(stops(ultraWide: false, switchOvers: [], max: 1.5).map(\.label), ["1"])
        // A telephoto past what the device allows is not offered.
        XCTAssertEqual(stops(ultraWide: true, switchOvers: [2, 10], max: 8).map(\.label), ["0.5", "1", "2"])
        // Numbers that are not numbers ask for nothing but 1×.
        XCTAssertEqual(stops(ultraWide: false, switchOvers: [.nan], min: .nan, max: .infinity).map(\.label), ["1"])
    }

    func testTwoStopsNeverSitOnTopOfEachOtherAndARealLensWinsOverACrop() {
        // A telephoto at 2.2× is named 2, and is the one kept: the 2× crop gives way.
        let close = stops(ultraWide: true, switchOvers: [2, 4.4], max: 60)
        XCTAssertEqual(close.map(\.label), ["0.5", "1", "2"])
        XCTAssertEqual(close.last?.rawZoomFactor, 4.4)
        // Sorted, widest first, whatever order the device names its lenses in.
        let unsorted = stops(ultraWide: true, switchOvers: [2, 10, 6], max: 123.75)
        XCTAssertEqual(unsorted.map(\.label), ["0.5", "1", "2", "3", "5"])
        for options in [close, unsorted] {
            for (wider, longer) in zip(options, options.dropFirst()) {
                XCTAssertGreaterThanOrEqual(
                    longer.displayFactor - wider.displayFactor, YapCameraLensPlanner.minimumStopSpacing
                )
            }
        }
    }

    // MARK: - What the Picker Says

    func testTheSelectedStopSaysTheZoomAndTheOthersABareNumber() {
        XCTAssertEqual(YapCameraLensPlanner.formattedZoom(1.0, isSelected: true), "1×")
        XCTAssertEqual(YapCameraLensPlanner.formattedZoom(0.5, isSelected: true), "0.5×")
        XCTAssertEqual(YapCameraLensPlanner.formattedZoom(1.4, isSelected: true), "1.4×")
        XCTAssertEqual(YapCameraLensPlanner.formattedZoom(3.0, isSelected: true), "3×")
        XCTAssertEqual(YapCameraLensPlanner.formattedZoom(10.0, isSelected: true), "10×")
        // To a tenth, and a whole number has no decimal.
        XCTAssertEqual(YapCameraLensPlanner.formattedZoom(1.04, isSelected: true), "1×")
        XCTAssertEqual(YapCameraLensPlanner.formattedZoom(1.96, isSelected: true), "2×")
        XCTAssertEqual(YapCameraLensPlanner.formattedZoom(0.5, isSelected: false), ".5")
        XCTAssertEqual(YapCameraLensPlanner.formattedZoom(1.0, isSelected: false), "1")
        XCTAssertEqual(YapCameraLensPlanner.formattedZoom(2.0, isSelected: false), "2")
        XCTAssertEqual(YapCameraLensPlanner.formattedZoom(2.5, isSelected: false), "2.5")
        XCTAssertEqual(YapCameraLensPlanner.formattedZoom(5.0, isSelected: false), "5")

        XCTAssertEqual(YapCameraLensPlanner.displayFactor(forRawZoom: 1, wideRawFactor: 2), 0.5)
        XCTAssertEqual(YapCameraLensPlanner.displayFactor(forRawZoom: 2.8, wideRawFactor: 2), 1.4, accuracy: 0.0001)
        XCTAssertEqual(YapCameraLensPlanner.displayFactor(forRawZoom: 3, wideRawFactor: 1), 3)
        // Nothing to divide by: 1×.
        XCTAssertEqual(YapCameraLensPlanner.displayFactor(forRawZoom: 3, wideRawFactor: 0), 1)
    }

    func testTheActiveStopIsTheLongestLensTheZoomHasReached() {
        let options = stops(ultraWide: true, switchOvers: [2, 6], max: 123.75)
        func active(_ raw: Double) -> String? {
            YapCameraLensPlanner.activeLensID(forRawZoom: raw, options: options)
        }
        XCTAssertEqual(active(1), "0.5")
        XCTAssertEqual(active(1.6), "0.5")
        XCTAssertEqual(active(2), "1")
        // Pinched to 1.4×: still the main lens.
        XCTAssertEqual(active(2.8), "1")
        XCTAssertEqual(active(4), "2")
        // A glide that stops a hair short of the stop is on it.
        XCTAssertEqual(active(3.99), "2")
        XCTAssertEqual(active(6), "3")
        XCTAssertEqual(active(20), "3")
        // Below the widest, or not a number: the widest.
        XCTAssertEqual(active(0.4), "0.5")
        XCTAssertEqual(active(.nan), "0.5")
        XCTAssertNil(YapCameraLensPlanner.activeLensID(forRawZoom: 2, options: []))
    }

    func testACamerasZoomSetupNamesItsStopsItsLimitsAndWhatEachStopSays() {
        let pro = YapCameraZoomSetup(hasUltraWide: true, switchOverZoomFactors: [2, 6], minZoom: 1, maxZoom: 123.75)
        XCTAssertEqual(pro.options.map(\.label), ["0.5", "1", "2", "3"])
        XCTAssertEqual(pro.wideRawFactor, 2)
        XCTAssertEqual(pro.defaultRawFactor, 2)
        XCTAssertEqual(pro.minRawFactor, 1)
        // A pinch stops at ten times the main lens, far short of what the device allows.
        XCTAssertEqual(pro.maxPinchRawFactor, 20)
        XCTAssertEqual(pro.clamped(100), 20)
        XCTAssertEqual(pro.clamped(0.2), 1)
        XCTAssertEqual(pro.clamped(.nan), 1)

        func titles(_ raw: Double) -> [String] {
            pro.options.map { pro.title(for: $0, rawZoom: raw) }
        }
        // As it opens: 1× is selected.
        XCTAssertEqual(titles(pro.defaultRawFactor), [".5", "1×", "2", "3"])
        XCTAssertEqual(titles(1), ["0.5×", "1", "2", "3"])
        // Pinched between two stops, the one it is on says where.
        XCTAssertEqual(titles(2.8), [".5", "1.4×", "2", "3"])
        XCTAssertEqual(titles(1.4), ["0.7×", "1", "2", "3"])
        XCTAssertEqual(titles(4), [".5", "1", "2×", "3"])
        XCTAssertEqual(titles(6), [".5", "1", "2", "3×"])
        XCTAssertEqual(titles(20), [".5", "1", "2", "10×"])

        // The device allows less than ten times: that is the limit.
        let dualWide = YapCameraZoomSetup(hasUltraWide: true, switchOverZoomFactors: [2], minZoom: 1, maxZoom: 12)
        XCTAssertEqual(dualWide.maxPinchRawFactor, 12)
        XCTAssertEqual(YapCameraLensPlanner.maxPinchZoomFactor(wideRawFactor: 1, minZoom: 1, maxZoom: 16), 10)

        // The front camera: no picker, and it opens where it is.
        let front = YapCameraZoomSetup(
            hasUltraWide: false, switchOverZoomFactors: [], minZoom: 1, maxZoom: 16, showsLensPicker: false
        )
        XCTAssertTrue(front.options.isEmpty)
        XCTAssertEqual(front.defaultRawFactor, 1)
        XCTAssertNil(front.activeLensID(forRawZoom: 1))
        XCTAssertTrue(YapCameraZoomSetup.none.options.isEmpty)
        XCTAssertEqual(YapCameraZoomSetup.none.maxPinchRawFactor, 1)
    }

    // MARK: - Taking a Photo Back From the Mac

    func testDeleteAsksTheMacForOnePhotoByItsID() async throws {
        let id = try XCTUnwrap(UUID(uuidString: "0F1E2D3C-4B5A-4978-8695-A4B3C2D1E0F9"))
        let request = YapVisualMediaClient.deleteRequest(token: "tok-123", id: id)
        XCTAssertEqual(request.method, "DELETE")
        XCTAssertEqual(request.path, "/v1/media/0F1E2D3C-4B5A-4978-8695-A4B3C2D1E0F9")
        XCTAssertEqual(request.headers, ["Authorization": "Bearer tok-123"])
        XCTAssertTrue(request.body.isEmpty)
        let wire = String(decoding: request.serialized(hostHeader: "studio.local:48391"), as: UTF8.self)
        XCTAssertTrue(wire.hasPrefix("DELETE /v1/media/0F1E2D3C-4B5A-4978-8695-A4B3C2D1E0F9 HTTP/1.1\r\n"))
        XCTAssertTrue(wire.contains("\r\nAuthorization: Bearer tok-123\r\n"))
        XCTAssertTrue(wire.contains("\r\nContent-Length: 0\r\n"))

        let mac = YapSyncEndpoint(host: "studio.local", port: 48_391)
        let transport = ScriptedTransport { _ in YapHTTPResponse(status: 204) }
        let deleted = await YapVisualMediaClient(transport: transport, timeout: 20)
            .delete(id: id, candidates: [mac], token: "tok-123")
        XCTAssertTrue(deleted)
        XCTAssertEqual(transport.calls.count, 1)
        XCTAssertEqual(transport.calls.first?.request, request)
        XCTAssertEqual(transport.calls.first?.endpoint, mac)
        // A removal does not get the twenty seconds a photo does.
        XCTAssertEqual(transport.calls.first?.timeout, 8)
    }

    func testOnlyAnAnswerThatSaysThePhotoIsGoneCountsAsDeleted() async {
        let mac = YapSyncEndpoint(host: "studio.local", port: 48_391)
        // Removed, or never there.
        for status in [200, 204, 404] {
            let transport = ScriptedTransport { _ in YapHTTPResponse(status: status) }
            let deleted = await YapVisualMediaClient(transport: transport).delete(id: UUID(), candidates: [mac], token: "tok")
            XCTAssertTrue(deleted, "\(status)")
            XCTAssertTrue(YapVisualMediaClient.isDeleted(YapHTTPResponse(status: status)), "\(status)")
        }
        // A Mac that does not allow it (405), a token it refuses, a Mac that is busy: its
        // copy stays, and nothing is asked twice.
        for status in [405, 401, 403, 423, 500, 503] {
            let transport = ScriptedTransport { _ in YapHTTPResponse(status: status) }
            let deleted = await YapVisualMediaClient(transport: transport).delete(id: UUID(), candidates: [mac], token: "tok")
            XCTAssertFalse(deleted, "\(status)")
            XCTAssertEqual(transport.calls.count, 1, "\(status)")
        }

        // What the log is told keeps the three apart. "Not there" is all a 404 says: a
        // Mac without this route answers it too, and still has its copy.
        XCTAssertEqual(YapVisualMediaClient.deleteOutcome(for: YapHTTPResponse(status: 200)), .removed)
        XCTAssertEqual(YapVisualMediaClient.deleteOutcome(for: YapHTTPResponse(status: 204)), .removed)
        XCTAssertEqual(YapVisualMediaClient.deleteOutcome(for: YapHTTPResponse(status: 404)), .notFound)
        XCTAssertEqual(YapVisualMediaClient.deleteOutcome(for: YapHTTPResponse(status: 405)), .refused(status: 405))
        XCTAssertEqual(
            [YapMediaDeleteOutcome.removed, .notFound, .refused(status: 405), .unreachable].map(\.diagnosticName),
            ["removed", "not_found", "http_405", "unreachable"]
        )
        XCTAssertEqual(
            [YapMediaDeleteOutcome.removed, .notFound, .refused(status: 405), .unreachable].map(\.isGone),
            [true, true, false, false]
        )
        let dead = ScriptedTransport { _ in throw YapPeerSyncError.timedOut }
        let outcome = await YapVisualMediaClient(transport: dead).deleteOutcome(id: UUID(), candidates: [mac], token: "tok")
        XCTAssertEqual(outcome, .unreachable)
    }

    func testDeleteTriesTheNextAddressOnlyWhenOneCannotBeReachedAndNeverThrows() async {
        let away = YapSyncEndpoint(host: "10.0.0.9", port: 48_391)
        let home = YapSyncEndpoint(host: "studio.local", port: 48_391)
        let never = YapSyncEndpoint(host: "unused.local", port: 48_391)

        let transport = ScriptedTransport { endpoint in
            if endpoint == away { throw YapPeerSyncError.unreachable("down") }
            return YapHTTPResponse(status: 200)
        }
        let deleted = await YapVisualMediaClient(transport: transport).delete(id: UUID(), candidates: [away, home, never], token: "tok")
        XCTAssertTrue(deleted)
        XCTAssertEqual(transport.calls.map(\.endpoint), [away, home])

        // The Mac answered 405 at the first address: the other is the same Mac.
        let old = ScriptedTransport { _ in YapHTTPResponse(status: 405) }
        let refused = await YapVisualMediaClient(transport: old).delete(id: UUID(), candidates: [away, home], token: "tok")
        XCTAssertFalse(refused)
        XCTAssertEqual(old.calls.count, 1)

        // Nothing answers: not deleted, and no error either.
        let dead = ScriptedTransport { _ in throw YapPeerSyncError.timedOut }
        let unreachable = await YapVisualMediaClient(transport: dead).delete(id: UUID(), candidates: [away, home], token: "tok")
        XCTAssertFalse(unreachable)
        XCTAssertEqual(dead.calls.count, 2)

        // An answer that was not one, or anything else going wrong, ends it there.
        let garbled = ScriptedTransport { _ in throw YapPeerSyncError.badResponse }
        let broken = await YapVisualMediaClient(transport: garbled).delete(id: UUID(), candidates: [away, home], token: "tok")
        XCTAssertFalse(broken)
        XCTAssertEqual(garbled.calls.count, 1)
        let cancelled = ScriptedTransport { _ in throw CancellationError() }
        let stopped = await YapVisualMediaClient(transport: cancelled).delete(id: UUID(), candidates: [away, home], token: "tok")
        XCTAssertFalse(stopped)
        XCTAssertEqual(cancelled.calls.count, 1)

        // No address, or no token: nothing is sent.
        let quiet = ScriptedTransport { _ in YapHTTPResponse(status: 200) }
        let nowhere = await YapVisualMediaClient(transport: quiet).delete(id: UUID(), candidates: [], token: "tok")
        XCTAssertFalse(nowhere)
        let unpaired = await YapVisualMediaClient(transport: quiet).delete(id: UUID(), candidates: [home], token: "")
        XCTAssertFalse(unpaired)
        XCTAssertTrue(quiet.calls.isEmpty)
    }

    func testAPhotoIsTakenBackOnlyWhenTheMacMayHaveItAndPhotosMayLeave() {
        // Nothing about a photo leaves under Privacy Lock, or with photo sync off.
        XCTAssertTrue(YapVisualMediaRemoval.isAllowed(privacyLockEnabled: false, mediaSyncEnabled: true))
        XCTAssertFalse(YapVisualMediaRemoval.isAllowed(privacyLockEnabled: true, mediaSyncEnabled: true))
        XCTAssertFalse(YapVisualMediaRemoval.isAllowed(privacyLockEnabled: false, mediaSyncEnabled: false))
        XCTAssertFalse(YapVisualMediaRemoval.isAllowed(privacyLockEnabled: true, mediaSyncEnabled: false))

        // Just taken, never sent: Undo costs no request.
        let fresh = YapVisualMoment(kind: .whiteboard)
        XCTAssertFalse(YapVisualMediaRemoval.macMayHave(fresh, wasSent: false))
        XCTAssertEqual(YapVisualMediaRemoval.ids(for: fresh), [fresh.id])

        // An upload was started and its answer never came: the Mac may have it.
        XCTAssertTrue(YapVisualMediaRemoval.macMayHave(fresh, wasSent: true))

        // The Mac saved it.
        var synced = fresh
        synced.syncedToMacAt = Date()
        XCTAssertTrue(YapVisualMediaRemoval.macMayHave(synced, wasSent: false))

        // Saved, then captioned: this version has not gone, the one before is on the Mac.
        // Both ids are asked for, the version first.
        var edited = synced
        edited.macReceipt = YapMediaReceipt(attachedTo: "meeting")
        edited.needsUploadAgain()
        XCTAssertFalse(edited.isSyncedToMac)
        XCTAssertNotEqual(edited.uploadId, edited.id)
        XCTAssertTrue(YapVisualMediaRemoval.macMayHave(edited, wasSent: false))
        XCTAssertEqual(YapVisualMediaRemoval.ids(for: edited), [edited.uploadId, edited.id])
    }

    // MARK: - Where a Photo Goes

    func testThePlaceAPhotoGoesIsNamedForEveryMixOfIPhoneAndMacRecording() {
        func label(meeting: Bool, ambient: Bool, mac: YapRemoteMacSessionMode?) -> String? {
            YapCaptureDestination.label(
                localMeetingTitle: meeting ? "Design Review" : nil,
                isLocalAmbient: ambient,
                remoteMacMode: mac,
                remoteMacTitle: "Studio"
            )
        }
        // Nothing is being recorded anywhere: "Saved" stands alone.
        XCTAssertNil(label(meeting: false, ambient: false, mac: nil))
        XCTAssertNil(label(meeting: false, ambient: false, mac: .idle))

        // One recording.
        XCTAssertEqual(label(meeting: true, ambient: false, mac: nil), "Meeting")
        XCTAssertEqual(label(meeting: false, ambient: true, mac: nil), "Ambient")
        XCTAssertEqual(label(meeting: false, ambient: false, mac: .meeting), "Mac Meeting")
        XCTAssertEqual(label(meeting: false, ambient: false, mac: .ambient), "Mac Ambient")

        // Two on this iPhone.
        XCTAssertEqual(label(meeting: true, ambient: true, mac: nil), "Meeting & Ambient")
        XCTAssertEqual(label(meeting: true, ambient: true, mac: .idle), "Meeting & Ambient")

        // This iPhone and the Mac: the iPhone's own first.
        XCTAssertEqual(label(meeting: true, ambient: false, mac: .ambient), "Meeting & Mac Ambient")
        XCTAssertEqual(label(meeting: true, ambient: false, mac: .meeting), "Meeting & Mac Meeting")
        XCTAssertEqual(label(meeting: false, ambient: true, mac: .meeting), "Ambient & Mac Meeting")
        XCTAssertEqual(label(meeting: false, ambient: true, mac: .ambient), "Ambient & Mac Ambient")

        // All three: two are named, the meeting here and what the Mac is doing.
        XCTAssertEqual(label(meeting: true, ambient: true, mac: .ambient), "Meeting & Mac Ambient")
        XCTAssertEqual(label(meeting: true, ambient: true, mac: .meeting), "Meeting & Mac Meeting")

        // A meeting that has no title yet is a meeting all the same.
        XCTAssertEqual(
            YapCaptureDestination.label(localMeetingTitle: "", isLocalAmbient: false, remoteMacMode: nil),
            "Meeting"
        )
        // A cover is a picture for Vibes, whatever is being recorded. The other kinds go
        // where the recording is.
        let busy = YapCaptureDestination(localMeetingTitle: "Standup", isLocalAmbient: true, remoteMacMode: .meeting)
        XCTAssertEqual(busy.label(for: .dayCover), "Vibes Cover")
        XCTAssertEqual(YapCaptureDestination().label(for: .dayCover), "Vibes Cover")
        for kind in [YapVisualMomentKind.whiteboard, .slide, .ambientPhoto] {
            XCTAssertEqual(busy.label(for: kind), "Meeting & Mac Meeting")
        }
    }

    func testTheCameraSaysWhatIsBeingRecordedHereAndOnTheMac() {
        // Ambient on this iPhone alone has no pill, as before.
        XCTAssertNil(YapCaptureDestination(isLocalAmbient: true).statusTitle)
        XCTAssertNil(YapCaptureDestination(isLocalAmbient: true, remoteMacMode: .idle).statusAccessibilityLabel)

        let here = YapCaptureDestination(localMeetingTitle: "Design Review")
        XCTAssertEqual(here.statusTitle, "Design Review")
        XCTAssertEqual(here.statusAccessibilityLabel, "Recording Design Review")
        XCTAssertTrue(here.isMeetingUnderWay)
        XCTAssertEqual(YapCaptureDestination(localMeetingTitle: "  ").statusTitle, "Meeting")
        XCTAssertEqual(YapCaptureDestination(localMeetingTitle: "").statusAccessibilityLabel, "Recording meeting")

        // The Mac's meeting shows with nothing recording here, and opens on Whiteboard.
        let mac = YapCaptureDestination(isLocalAmbient: true, remoteMacMode: .meeting, remoteMacTitle: "Studio")
        XCTAssertEqual(mac.statusTitle, "Mac Meeting")
        XCTAssertEqual(mac.statusAccessibilityLabel, "Meeting on Studio")
        XCTAssertTrue(mac.isMeetingUnderWay)
        XCTAssertFalse(mac.hasLocalMeeting)

        let listening = YapCaptureDestination(remoteMacMode: .ambient)
        XCTAssertEqual(listening.statusTitle, "Mac Ambient")
        XCTAssertEqual(listening.statusAccessibilityLabel, "Ambient on your Mac")
        XCTAssertFalse(listening.isMeetingUnderWay)

        // Both at once.
        let both = YapCaptureDestination(localMeetingTitle: "Standup", remoteMacMode: .ambient, remoteMacTitle: "Studio")
        XCTAssertEqual(both.statusTitle, "Standup · Mac Ambient")
        XCTAssertEqual(both.statusAccessibilityLabel, "Recording Standup, Ambient on Studio")
    }

    func testUndoStaysUpLongEnoughToReachAndAPhotoWaitsBeforeItGoes() {
        XCTAssertEqual(YapCaptureUndo.savedDuration, 6)
        XCTAssertEqual(YapCaptureUndo.undoneDuration, 1.8)
        XCTAssertEqual(YapCaptureUndo.savedDuration(voiceOverRunning: false), 6)
        XCTAssertGreaterThan(YapCaptureUndo.savedDuration(voiceOverRunning: true), 6)
        // A photo goes to the Mac two seconds after it was taken: an Undo before that
        // has nothing to take back, and one after it still has four seconds to be tapped.
        XCTAssertEqual(YapCaptureUndo.uploadDelay, 2)
        XCTAssertLessThan(YapCaptureUndo.uploadDelay, YapCaptureUndo.savedDuration)
    }

    // MARK: - How the Cameras Are Wired

    func testYapsCameraUsesEveryBackLensOpensOnOneTimesAndNeverTouchesAudio() throws {
        let camera = code(try source("Yap/Views/YapCameraCaptureView.swift"))

        // Photos only. Ambient Listening and a meeting record through the audio session,
        // and the camera leaves it exactly as it is.
        XCTAssertTrue(camera.contains("session.automaticallyConfiguresApplicationAudioSession = false"))
        XCTAssertFalse(camera.contains(".audio"))
        XCTAssertFalse(camera.contains("AVAudioSession"))
        XCTAssertFalse(camera.contains("AVCaptureAudioDataOutput"))
        XCTAssertEqual(camera.components(separatedBy: "session.addInput(").count - 1, 1)

        // The best back camera there is, in this order.
        XCTAssertTrue(camera.contains(
            ".builtInTripleCamera, .builtInDualWideCamera, .builtInDualCamera, .builtInWideAngleCamera"
        ))
        XCTAssertTrue(camera.contains("position == .back ? backCameras : [.builtInWideAngleCamera]"))
        let setup = block(in: camera, from: "private static func zoomSetup(for device: AVCaptureDevice, position: AVCaptureDevice.Position) -> YapCameraZoomSetup {")
        XCTAssertTrue(setup.contains("$0.deviceType == .builtInUltraWideCamera"))
        XCTAssertTrue(setup.contains("device.virtualDeviceSwitchOverVideoZoomFactors.map(\\.doubleValue)"))
        // The front camera has no picker.
        XCTAssertTrue(setup.contains("showsLensPicker: position == .back"))

        // 1× is set once the session has settled on its format, which is when the
        // configuration is committed: before that, committing would put the zoom back.
        let configure = block(in: camera, from: "private func configure(position: AVCaptureDevice.Position) -> State? {")
        let connected = try XCTUnwrap(configure.range(of: "connect(device)"))
        let zoomed = try XCTUnwrap(configure.range(of: "setZoom(zoom, on: device)"))
        XCTAssertLessThan(connected.lowerBound, zoomed.lowerBound)
        XCTAssertTrue(configure.contains("let zoom = CGFloat(setup.defaultRawFactor)"))
        XCTAssertFalse(configure.contains("beginConfiguration"))
        let connect = block(in: camera, from: "private func connect(_ device: AVCaptureDevice) -> State? {")
        XCTAssertTrue(connect.contains("session.beginConfiguration()\n        defer { session.commitConfiguration() }"))
        // And it is on 1× before the camera is published as running.
        let run = block(in: camera, from: "private func configureAndRun(_ ticket: Int) {")
        let started = try XCTUnwrap(run.range(of: "self.session.startRunning()"))
        let restored = try XCTUnwrap(run.range(of: "self.restoreZoomAfterStart()"))
        let published = try XCTUnwrap(run.range(of: "self.publish(self.session.isRunning ? .running : .failed, for: ticket)"))
        XCTAssertLessThan(started.lowerBound, restored.lowerBound)
        XCTAssertLessThan(restored.lowerBound, published.lowerBound)

        // A stop glides, a pinch follows the fingers, and both stay inside the limits.
        let select = block(in: camera, from: "func selectLens(_ option: YapCameraLensOption) {")
        XCTAssertTrue(select.contains("device.cancelVideoZoomRamp()"))
        XCTAssertTrue(select.contains("device.ramp(toVideoZoomFactor: clamped, withRate: 12)"))
        XCTAssertTrue(select.contains("try? device.lockForConfiguration()"))
        let pinch = block(in: camera, from: "func setPinchZoom(rawFactor: CGFloat) {")
        XCTAssertTrue(pinch.contains("min(max(rawFactor, minRawZoom), max(minRawZoom, maxPinchRawZoom))"))
        XCTAssertTrue(camera.contains("addGestureRecognizer(UIPinchGestureRecognizer(target: self, action: #selector(pinched(_:))))"))
        XCTAssertTrue(camera.contains("onPinchZoom?(zoomAtPinchStart * pinch.scale)"))

        // The picker is there for the back camera with two stops or more.
        XCTAssertTrue(camera.contains("camera.position == .back, camera.lensOptions.count >= 2"))
        XCTAssertTrue(camera.contains(".frame(width: 34, height: 34)"))
        XCTAssertTrue(camera.contains(".accessibilityIdentifier(\"camera_lens_picker\")"))
    }

    func testTheShutterSavesAtOnceAndASmallPillOffersUndo() throws {
        let camera = code(try source("Yap/Views/YapCameraCaptureView.swift"))

        // Nothing covers the viewfinder any more.
        XCTAssertFalse(camera.contains("YapCaptureReviewCard"))
        XCTAssertFalse(camera.contains("camera_review"))
        XCTAssertFalse(camera.contains("reviewID"))

        // Saved as the shutter is pressed, with where it went.
        let save = block(in: camera, from: "private func save(_ photoData: Data) {")
        XCTAssertTrue(save.contains("await visual.capture(photoData: photoData, kind: kind)"))
        XCTAssertTrue(save.contains("visual.captureDestinationLabel(for: kind)"))
        XCTAssertTrue(save.contains(".saved(id: moment.id, destination: destination)"))

        // The pill: thumbnail, "Saved", Undo.
        let pill = block(in: camera, from: "private struct YapCaptureUndoPill: View {")
        XCTAssertTrue(pill.contains("YapVisualThumbnail(moment: moment, side: 38, cornerRadius: 9)"))
        XCTAssertTrue(pill.contains("Text(\"Saved\")"))
        XCTAssertTrue(pill.contains("Text(\"Undo\")"))
        XCTAssertTrue(pill.contains(".accessibilityIdentifier(\"camera_undo_button\")"))
        // Its thumbnail opens the photo, where the caption, the cover switch, the text
        // and Delete are.
        XCTAssertTrue(camera.contains("onOpen: { viewing = saved.moment }"))
        XCTAssertTrue(camera.contains("YapVisualMomentDetailView(momentID: moment.id)"))
        let detail = code(try source("Yap/Views/YapVisualMomentViews.swift"))
        XCTAssertTrue(detail.contains("visual.toggleVoiceCaption(for: moment)"))
        XCTAssertTrue(detail.contains(".accessibilityIdentifier(\"visual_detail_voice_caption\")"))
        XCTAssertTrue(detail.contains(".accessibilityIdentifier(\"visual_detail_cover_toggle\")"))
        XCTAssertTrue(detail.contains(".accessibilityIdentifier(\"visual_detail_delete\")"))

        // It goes away by itself, and the next photo or Undo cancels that.
        let show = block(in: camera, from: "private func show(_ notice: YapCaptureNotice, for seconds: TimeInterval) {")
        XCTAssertTrue(show.contains("noticeDismissal?.cancel()"))
        XCTAssertTrue(show.contains("guard !Task.isCancelled, self.notice == notice else { return }"))
        let undo = block(in: camera, from: "private func undo(_ moment: YapVisualMoment) {")
        let cancelled = try XCTUnwrap(undo.range(of: "noticeDismissal?.cancel()"))
        let undone = try XCTUnwrap(undo.range(of: "visual.undoCapture(moment)"))
        XCTAssertLessThan(cancelled.lowerBound, undone.lowerBound)
        XCTAssertTrue(undo.contains("YapHaptics.medium()"))
        XCTAssertTrue(undo.contains("show(.undone, for: YapCaptureUndo.undoneDuration)"))

        // The pill at the top is for the Mac's session as well as this iPhone's meeting.
        let recording = block(in: camera, from: "private var recordingPill: some View {")
        XCTAssertTrue(recording.contains("model.activeMeeting"))
        XCTAssertTrue(recording.contains("model.remoteMacSession?.status.mode"))
    }

    func testUndoDeletesHereCallsOffTheCopyToPhotosAndTakesThePhotoBackFromTheMac() throws {
        let service = code(try source("Yap/Services/YapVisualCaptureService.swift"))

        // A whiteboard while a meeting is recorded here or on the Mac.
        let kind = block(in: service, from: "var defaultKind: YapVisualMomentKind {")
        XCTAssertTrue(kind.contains("app?.activeMeeting != nil || app?.remoteMacSession?.status.mode == .meeting"))

        // The Mac is named as a place a photo goes only when the photo will go there.
        let destination = block(in: service, from: "var captureDestination: YapCaptureDestination {")
        XCTAssertTrue(destination.contains("!app.settings.privacyLockEnabled, app.settings.syncVisualMediaToMac"))
        XCTAssertTrue(destination.contains("remote.macID == app.sync.state.primaryMac?.id"))
        XCTAssertTrue(destination.contains("destination.remoteMacMode = nil"))

        let undo = block(in: service, from: "func undoCapture(_ moment: YapVisualMoment) {")
        XCTAssertTrue(undo.contains("photoSaves.finish(ticket)"))
        XCTAssertTrue(undo.contains("photoSaveTasks.removeValue(forKey: ticket)?.cancel()"))
        XCTAssertTrue(undo.contains("delete(moment)"))
        // Deleting is what takes it back from the Mac, so Delete anywhere does too. A
        // caption being dictated for the photo is dropped first.
        let delete = block(in: service, from: "func delete(_ moment: YapVisualMoment) {")
        XCTAssertTrue(delete.contains("cancelVoiceCaption()"))
        let removed = try XCTUnwrap(delete.range(of: "store.deleteVisualMoment(id: moment.id)"))
        let takenBack = try XCTUnwrap(delete.range(of: "mediaSync.deleteRemote(moment: current)"))
        XCTAssertLessThan(removed.lowerBound, takenBack.lowerBound)

        // A new photo goes after two seconds, read or not.
        XCTAssertTrue(service.contains("static let uploadDelayAfterCapture: TimeInterval = YapCaptureUndo.uploadDelay"))
        XCTAssertEqual(
            service.components(separatedBy: "mediaSync.uploadPendingSoon(after: Self.uploadDelayAfterCapture, reason: .afterCapture)").count - 1,
            2
        )
        XCTAssertFalse(service.contains("uploadPendingSoon(reason: .afterCapture)"))

        let sync = code(try source("Yap/Services/YapVisualMediaSync.swift"))
        let remote = block(in: sync, from: "func deleteRemote(moment: YapVisualMoment) {")
        XCTAssertTrue(remote.contains("YapVisualMediaRemoval.isAllowed("))
        XCTAssertTrue(remote.contains("privacyLockEnabled: isPrivacyLockEnabled()"))
        XCTAssertTrue(remote.contains("mediaSyncEnabled: isMediaSyncEnabled()"))
        XCTAssertTrue(remote.contains("YapVisualMediaRemoval.macMayHave(moment, wasSent: sentMomentIDs.contains(moment.id))"))
        // On its way right now: taken back when that upload is over, not before it.
        XCTAssertTrue(remote.contains("removedWhileInFlight[moment.id] = moment"))
        let pass = block(in: sync, from: "private func uploadPending() async {")
        let uploaded = try XCTUnwrap(pass.range(of: "inFlightUploadMomentID = nil"))
        let afterwards = try XCTUnwrap(pass.range(of: "removedWhileInFlight.removeValue(forKey: moment.id)"))
        XCTAssertLessThan(uploaded.lowerBound, afterwards.lowerBound)
        // To the Primary Sync Mac under its own token, as a photo is sent.
        let send = block(in: sync, from: "private func sendDelete(of moment: YapVisualMoment, ids: [UUID], startedUnder pairing: Int) async {")
        XCTAssertTrue(send.contains("primaryMacAccess("))
        XCTAssertTrue(send.contains("planner.isCurrent(pairing)"))
        XCTAssertTrue(send.contains("client.deleteOutcome(id: id, candidates: mac.candidates, token: mac.token)"))
        XCTAssertFalse(sync.contains("tokens.loadToken"))
    }

    func testAPhotoSnappedInAMeetingShowsOnItsLivePage() throws {
        let live = code(try source("Yap/Views/LiveMeetingView.swift"))
        let strip = block(in: live, from: "private func photoStrip(for meeting: YapMeetingSession) -> some View {")
        // Its own photos, and none of them under Privacy Lock.
        XCTAssertTrue(strip.contains("isPrivacyLocked ? [] : visual.moments.filter { $0.meetingId == meeting.id }"))
        XCTAssertTrue(strip.contains("if !photos.isEmpty {"))
        XCTAssertTrue(strip.contains("photos.count == 1 ? \"1 photo\" : \"\\(photos.count) photos\""))
        XCTAssertTrue(strip.contains("viewingPhoto = moment"))
        XCTAssertTrue(live.contains(".frame(width: 56, height: 44)"))
        XCTAssertTrue(live.contains(".sheet(item: $viewingPhoto) { moment in\n            YapVisualMomentDetailView(momentID: moment.id)"))
        // Between the tabs and what they show.
        let workspace = block(in: live, from: "private func workspace(_ meeting: YapMeetingSession) -> some View {")
        let tabs = try XCTUnwrap(workspace.range(of: ".accessibilityIdentifier(\"live_meeting_tabs\")"))
        let photos = try XCTUnwrap(workspace.range(of: "photoStrip(for: meeting)"))
        let content = try XCTUnwrap(workspace.range(of: "switch tab {"))
        XCTAssertLessThan(tabs.lowerBound, photos.lowerBound)
        XCTAssertLessThan(photos.lowerBound, content.lowerBound)
    }

    func testTheLockedCameraHasTheSameLensesAndUndoAndStillReachesNothing() throws {
        let locked = code(try source("YapLockedCameraCapture/YapLockedCameraCaptureExtension.swift"))

        // The same back cameras and the same planner, opening on 1×.
        XCTAssertTrue(locked.contains(
            ".builtInTripleCamera, .builtInDualWideCamera, .builtInDualCamera, .builtInWideAngleCamera"
        ))
        XCTAssertTrue(locked.contains("YapCameraZoomSetup("))
        let configure = block(in: locked, from: "private func configure() -> Bool {")
        let connected = try XCTUnwrap(configure.range(of: "connect(device)"))
        let zoomed = try XCTUnwrap(configure.range(of: "setZoom(zoom, on: device)"))
        XCTAssertLessThan(connected.lowerBound, zoomed.lowerBound)
        XCTAssertTrue(configure.contains("let zoom = CGFloat(setup.defaultRawFactor)"))
        XCTAssertTrue(locked.contains("device.ramp(toVideoZoomFactor: clamped, withRate: 12)"))
        XCTAssertTrue(locked.contains("UIPinchGestureRecognizer(target: self, action: #selector(pinched(_:)))"))
        XCTAssertTrue(locked.contains(".accessibilityIdentifier(\"locked_camera_lens_picker\")"))

        // Photos only here too.
        XCTAssertTrue(locked.contains("session.automaticallyConfiguresApplicationAudioSession = false"))
        XCTAssertFalse(locked.contains(".audio"))
        XCTAssertEqual(locked.components(separatedBy: "session.addInput(").count - 1, 1)

        // Undo removes the one file that was just written, and the count goes back down.
        let undo = block(in: locked, from: "func undoLastSave() -> Bool {")
        XCTAssertTrue(undo.contains("savedCount = max(0, savedCount - 1)"))
        XCTAssertTrue(undo.contains("contentURL.appendingPathComponent(saved.fileName)"))
        XCTAssertTrue(undo.contains("try? FileManager.default.removeItem(at: url)"))
        XCTAssertTrue(locked.contains(".accessibilityIdentifier(\"locked_camera_undo_button\")"))
        XCTAssertTrue(locked.contains("YapCaptureUndo.savedDuration("))

        // It still reaches neither the shared container nor the network, and imports
        // nothing new.
        for banned in [
            "YapSharedStore", "group.com.yap", "UserDefaults", "URLSession", "NWConnection",
            "YapVisualMediaClient", "import Vision", "import Photos", "import Network", "import ImageIO"
        ] {
            XCTAssertFalse(locked.contains(banned), banned)
        }
        let imports = locked.components(separatedBy: .newlines).filter { $0.hasPrefix("import ") }
        XCTAssertEqual(imports, [
            "import AVFoundation", "import AVKit", "import ExtensionKit", "import LockedCameraCapture",
            "import SwiftUI", "import UIKit", "import YapCore"
        ])
        let entitlements = try XCTUnwrap(
            try PropertyListSerialization.propertyList(
                from: Data(contentsOf: ios.appendingPathComponent("YapLockedCameraCapture/YapLockedCameraCapture.entitlements")),
                format: nil
            ) as? [String: Any]
        )
        XCTAssertTrue(entitlements.isEmpty, "the locked camera has no entitlements at all")

        // What the cameras decide with is plain Foundation, fit for any extension.
        for file in ["YapCameraLensPlanner.swift", "YapCaptureDestination.swift"] {
            let core = code(try source("YapCore/Sources/YapCore/\(file)"))
            let coreImports = core.components(separatedBy: .newlines).filter { $0.hasPrefix("import ") }
            XCTAssertEqual(coreImports, ["import Foundation"], file)
        }
    }
}
