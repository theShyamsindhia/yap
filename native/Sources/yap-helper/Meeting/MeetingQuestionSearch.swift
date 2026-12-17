import AppKit

enum MeetingQuestionMode: String, Codable {
    case off, local, onClick
}

/// Reads the latest committed caption, never a saved transcript or an audio tap.
/// Use meeting time for freshness and a monotonic wall clock for chip lifetime.
struct MeetingQuestionGate {
    private var session: String?
    private var after = 0.0
    private var frontier = 0.0
    private var lastQuestion: String?
    private var lastShown = -Double.infinity

    mutating func reset(session: String?, at time: Double) {
        self = Self()
        self.session = session
        after = time
        frontier = time
    }

    mutating func next(session id: String, at time: Double, segments: [MeetingSegment]) -> MeetingSegment? {
        guard session == id, time.isFinite, time >= after else { return nil }
        // A label revision, a provisional continuation or an overlapping voice
        // must never expose an older question.
        let recent = segments.suffix(12)
        guard let latest = recent.max(by: { $0.end < $1.end }),
              !latest.isProvisional, latest.start >= after, latest.end > frontier,
              latest.start < latest.end, (0.5...10).contains(time - latest.end) else { return nil }
        frontier = latest.end
        guard latest.channel != .mixed, !latest.isPeerMuted, !latest.isOverlap,
              latest.words.allSatisfy({ !$0.isOverlap && $0.start >= after }),
              !recent.contains(where: { $0.id != latest.id && $0.end > latest.start && $0.start < latest.end }),
              let question = AmbientSearchPrompt.question(latest.text),
              question != lastQuestion || time - lastShown >= 20 else { return nil }
        lastQuestion = question
        lastShown = time
        return latest
    }
}

/// Driven by the existing meeting preview tick. Meetings have separate consent,
/// no private memory index, no automatic network requests and no second ASR.
final class MeetingQuestionSearch {
    private var gate = MeetingQuestionGate()
    private let chip = AmbientSearchChip()
    private var session: String?
    private var shown = -Double.infinity
    private var dismissedUntil = -Double.infinity
    private var currentID: String?
    private var currentText: String?
    private var task: Task<Void, Never>?
    private let allowed: () -> Bool
    private var now: Double { ProcessInfo.processInfo.systemUptime }

    init(allowed: @escaping () -> Bool) {
        self.allowed = allowed
        chip.canExpand = { [weak self] _ in self?.allowed() == true }
        chip.onDismiss = { [weak self] in
            guard let self else { return }
            self.dismissedUntil = self.now + 12
            self.clear()
        }
        chip.onSearch = { [weak self] prompt in
            guard let self, self.allowed(), self.chip.expanded, self.chip.current?.prompt == prompt,
                  !prompt.automatic, let url = prompt.webURL else { return }
            self.clear()
            NSWorkspace.shared.open(url)
        }
    }

    private func clear() {
        task?.cancel()
        task = nil
        currentID = nil
        currentText = nil
        chip.hide()
    }

    func reset() {
        clear()
        session = nil
        gate = MeetingQuestionGate()
    }

    func update(session id: String, time: Double, segments: [MeetingSegment], config: Config) {
        guard allowed() else { reset(); return }
        if session != id {
            reset()
            session = id
            gate.reset(session: id, at: time)
        }
        if let currentID, now - shown >= (chip.expanded ? 25 : 8) ||
            !segments.suffix(12).contains(where: {
                $0.id == currentID && $0.text == currentText && !$0.isOverlap && !$0.isPeerMuted && !$0.isProvisional
            }) { clear() }
        guard let segment = gate.next(session: id, at: time, segments: segments),
              now >= dismissedUntil, !chip.expanded else { return }
        clear()
        shown = now
        currentID = segment.id
        currentText = segment.text
        let engine = config.meetingQuestionSearch == .onClick ? config.ambientWebEngine : nil
        let local = config.ambientLocalAnswers
        task = Task { @MainActor [weak self] in
            let hit = await Task.detached(priority: .utility) {
                AmbientLiveSearch(webEngine: engine, localAnswers: local).candidate(segment.text)
            }.value
            guard let self, !Task.isCancelled, self.session == id, self.allowed(), self.now - self.shown < 8 else { return }
            self.chip.update(hit)
        }
    }
}
