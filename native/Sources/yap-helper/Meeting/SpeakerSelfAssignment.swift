import Foundation

extension SpeakerVoiceprintStore {
    enum AssignmentError: LocalizedError {
        case changed, ambiguous, name, remote, incompatible, conflict, quality, full, excluded

        var errorDescription: String? {
            switch self {
            case .changed: return "The speaker profiles changed. Review them and try again."
            case .ambiguous: return "Resolve duplicate names, IDs or self profiles before marking this speaker as you."
            case .name: return "Give this speaker a distinct name before marking them as you."
            case .remote: return "This speaker is linked to another Mac or has shared samples. Only local samples can become your Voice ID."
            case .incompatible: return "A sample is invalid or uses a different voice model. No samples were moved."
            case .conflict: return "Two different samples have the same ID or recording source. Review the samples first."
            case .quality: return "These samples don’t match closely enough to combine safely. Check both profiles for other voices."
            case .full: return "The combined Voice ID would exceed \(maxSamplesPerProfile) samples. Remove unwanted samples first."
            case .excluded: return "A sample comes from a protected recording or a corrected or unavailable turn. Review the samples first."
            }
        }
    }

    /// The confirmation and the write use the same identities and samples. A sync, edit or
    /// turn correction between the two must never change what the user approved.
    struct SelfAssignment: Sendable {
        let source: Entry
        let owner: Entry?
        let result: Entry

        init(source: Entry, profiles: [Entry]) throws {
            let owners = profiles.filter(\.isSelfProfile)
            guard owners.count <= 1 else { throw AssignmentError.ambiguous }
            let owner = owners.first
            for profile in [source, owner].compactMap({ $0 }) {
                let name = profile.name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !MeetingSpeaker.isUnnamedLabel(name), name.lowercased() != "you", name == profile.name
                else { throw AssignmentError.name }
                guard !profile.id.isEmpty, profiles.filter({ $0.id == profile.id }).count == 1,
                      profiles.filter({ $0.name.trimmingCharacters(in: .whitespacesAndNewlines)
                          .caseInsensitiveCompare(name) == .orderedSame }).count == 1
                else { throw AssignmentError.ambiguous }
                guard profiles.contains(profile) else { throw AssignmentError.changed }
                guard profile.samples.count == profile.sampleCount,
                      profile.samples.isEmpty == profile.centroid.isEmpty, profile.samples.allSatisfy({
                    !$0.id.isEmpty && $0.resolvedModelVersion == currentModelVersion &&
                    $0.embedding.count == weSpeakerDimension && $0.embedding.allSatisfy(\.isFinite) &&
                    abs(cosine($0.embedding, $0.embedding) - 1) < 0.01
                }) else { throw AssignmentError.incompatible }
            }
            guard source.isSelfProfile || (source.linkedDeviceId == nil && !source.samples.contains(where: \.isShared))
            else { throw AssignmentError.remote }
            self.source = source
            self.owner = owner
            var combined = owner ?? source
            combined.isSelf = true
            if owner == nil {
                // Promotion keeps the original ID. Reject ambiguous duplicate IDs rather than
                // letting a later sample removal delete two unrelated clips.
                guard Set(source.samples.map(\.id)).count == source.samples.count else { throw AssignmentError.conflict }
            } else if !source.isSelfProfile {
                // A profile being absorbed cannot be a competing voice for its own samples.
                let others = profiles.filter { $0.id != source.id }
                for sample in source.samples {
                    if try Self.isDuplicate(sample, in: combined.samples) { continue }
                    guard outlierRejectionReason(sample.embedding, profile: combined, among: others) == nil
                    else { throw AssignmentError.quality }
                    combined.samples.append(sample)
                    combined.centroid = recomputeCentroid(from: combined.samples)
                }
                combined.sampleCount = combined.samples.count
                if let notes = source.notes, notes != combined.notes {
                    combined.notes = [combined.notes, notes].compactMap { $0 }.joined(separator: "\n\n")
                }
            }
            guard combined.sampleCount <= maxSamplesPerProfile else { throw AssignmentError.full }
            guard (combined.samples.isEmpty || !combined.centroid.isEmpty),
                  pruneOutlierSamples([combined]).pruned == 0 else { throw AssignmentError.quality }
            result = combined
        }

        // A harvest ordinal (#t0) can be reused for a different turn on a subsequent review.
        // Never deduplicate distinct saved turns just because the voices sound alike.
        private static func isDuplicate(_ sample: VoiceSample, in saved: [VoiceSample]) throws -> Bool {
            var duplicate = false
            for old in saved {
                let sameMeeting = sample.meetingId != nil && sample.meetingId == old.meetingId
                let sameTurn = sameMeeting && sample.segmentID != nil && sample.segmentID == old.segmentID
                let sameAggregate = sameMeeting && sample.segmentID == nil && old.segmentID == nil &&
                    sample.speakerId != nil && sample.speakerId == old.speakerId &&
                    sample.speakerId?.contains("#t") == false
                if old.id == sample.id || sameTurn || sameAggregate {
                    guard old.embedding == sample.embedding,
                          old.id != sample.id || (sample.meetingId == old.meetingId &&
                              sample.speakerId == old.speakerId && sample.segmentID == old.segmentID)
                    else { throw AssignmentError.conflict }
                    duplicate = true
                } else if old.embedding == sample.embedding, sample.meetingId == old.meetingId,
                          sample.segmentID == old.segmentID, sample.speakerId == old.speakerId {
                    duplicate = true
                }
            }
            return duplicate
        }
    }

    /// Commit the profile change in one atomic replacement. Don't use load/save here: those
    /// intentionally prune old outliers, repair multiple owners and swallow I/O failures.
    static func markAsMe(_ approved: SelfAssignment, root: URL = MeetingStore.rootDirectory) throws -> Entry {
        try MeetingStore.withSpeakerReviewLock {
            let url = fileURL(root: root)
            let data = try Data(contentsOf: url)
            let profiles = try JSONDecoder().decode([Entry].self, from: data)
            // Replaying the same confirmation after a successful write is a no-op. A new
            // profile reusing the old name or ID must never be treated as part of that merge.
            if let current = selfEntry(in: profiles), current.id == approved.result.id,
               profiles.filter(\.isSelfProfile).count == 1,
               !profiles.contains(where: { !$0.isSelfProfile && ($0.id == approved.source.id ||
                   $0.name.caseInsensitiveCompare(approved.source.name) == .orderedSame) }) {
                var expected = approved.result
                expected.updatedAt = current.updatedAt
                if current == expected { return current }
            }
            guard let index = profiles.firstIndex(where: { $0.id == approved.source.id }),
                  profiles[index] == approved.source, selfEntry(in: profiles) == approved.owner
            else { throw AssignmentError.changed }
            let plan = try SelfAssignment(source: profiles[index], profiles: profiles)
            try validateSampleSources(plan.source.samples, root: root)
            var result = plan.result
            result.updatedAt = ISO8601DateFormatter().string(from: Date())
            // Preserve legacy/unknown fields on unrelated profiles, including centroid-only records.
            guard var records = try JSONSerialization.jsonObject(with: data) as? [[String: Any]],
                  let replacement = try JSONSerialization.jsonObject(with: JSONEncoder().encode(result)) as? [String: Any],
                  let target = profiles.firstIndex(where: { $0.id == result.id }) else { throw AssignmentError.changed }
            records[target] = replacement
            var expected = profiles
            expected[target] = result
            if target != index {
                records.remove(at: index)
                expected.remove(at: index)
            }
            let updated = try JSONSerialization.data(withJSONObject: records, options: [.prettyPrinted, .sortedKeys])
            guard try JSONDecoder().decode([Entry].self, from: updated) == expected,
                  try Data(contentsOf: url) == data else { throw AssignmentError.changed }
            try updated.write(to: url, options: .atomic)
            return result
        }
    }

    private static func validateSampleSources(_ samples: [VoiceSample], root: URL) throws {
        for (id, clips) in Dictionary(grouping: samples, by: \.meetingId) {
            guard let id else { continue }
            guard !id.isEmpty, id != ".", id != "..", !id.contains("/") else { throw AssignmentError.excluded }
            let dir = root.appendingPathComponent(id, isDirectory: true)
            // Profiles outlive deleted sessions. Never open a vault or resample any recording.
            guard FileManager.default.fileExists(atPath: dir.path) else { continue }
            guard !AmbientVault.isSessionEncrypted(in: dir),
                  (try dir.resourceValues(forKeys: [.isSymbolicLinkKey])).isSymbolicLink != true,
                  let doc = MeetingStore.loadTranscript(in: dir), doc.id == id, doc.collab == nil
            else { throw AssignmentError.excluded }
            for sample in clips {
                if let segment = sample.segmentID {
                    guard let turn = doc.segments.first(where: { $0.id == segment }),
                          !turn.isPeerMuted, !turn.isProvisional, !turn.isOverlap,
                          turn.excludedFromSpeakerID == nil, !doc.isMarkedUnknown(turn.speakerId)
                    else { throw AssignmentError.excluded }
                } else if let speaker = sample.speakerId?.components(separatedBy: "#t").first {
                    guard !doc.mixedVoiceIDs.contains(speaker), !doc.isMarkedUnknown(speaker),
                          !doc.segments.contains(where: { $0.speakerId == speaker && ($0.isPeerMuted || $0.isProvisional) })
                    else { throw AssignmentError.excluded }
                }
            }
        }
    }
}

extension MeetingTranscriptDocument {
    /// Match the resolved identity, never a stale segment label. Keep speaker/turn IDs intact
    /// for exclusions, search links and future corrections. A guess must remain a guess.
    mutating func applySelfLabels(from source: String, to owner: String, unknown: Set<String>) -> Set<String> {
        var changed = Set<String>()
        var confirmed = Set<String>()
        for i in speakers.indices {
            let id = speakers[i].id
            guard speakers[i].deviceId == nil, speakers[i].participantId == nil,
                  !unknown.contains(id), !isMarkedUnknown(id) else { continue }
            let label = resolvedLabel(for: id)
            let matches = label.caseInsensitiveCompare(source) == .orderedSame
            if var guess = activeSuggestion(for: id) {
                if matches { guess.assumedName = owner }
                if guess.runnerUpName?.caseInsensitiveCompare(source) == .orderedSame {
                    guess.runnerUpName = owner
                }
                if guess != speakerSuggestions?[id],
                   guess.runnerUpName?.caseInsensitiveCompare(guess.assumedName) == .orderedSame {
                    guess.runnerUpName = nil
                    guess.runnerUpPercent = nil
                }
                speakerSuggestions?[id] = guess
            } else if matches {
                speakers[i].isYou = true
                confirmed.insert(id)
            }
            if matches {
                changed.insert(id)
                speakers[i].displayName = owner
                speakerRenames[id] = owner
            }
        }
        for i in segments.indices where changed.contains(segments[i].speakerId) &&
            !segments[i].isPeerMuted && !segments[i].isProvisional {
            segments[i].speakerLabel = owner
        }
        return confirmed
    }
}

extension MeetingStore {
    /// Run on the library queue after voiceprints.json is durable. Individual session failures
    /// are reported separately: a failed export must never prompt a second Voice ID merge.
    static func updateSelfLabels(from source: String, to owner: String, root: URL) throws -> Int {
        let directories = try FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: .skipsHiddenFiles)
        var failures = 0
        for dir in directories {
            do {
                let info = try dir.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                guard info.isDirectory == true, info.isSymbolicLink != true, !AmbientVault.isSessionEncrypted(in: dir),
                      FileManager.default.fileExists(atPath: dir.appendingPathComponent("transcript.json").path)
                else { continue }
                guard let prior = loadTranscript(in: dir), prior.id == dir.lastPathComponent else {
                    failures += 1
                    continue
                }
                guard prior.status == .completed, prior.collab == nil,
                      prior.speakers.contains(where: { prior.resolvedLabel(for: $0.id).caseInsensitiveCompare(source) == .orderedSame })
                        || prior.speakerSuggestions?.values.contains(where: {
                            $0.runnerUpName?.caseInsensitiveCompare(source) == .orderedSame
                        }) == true else { continue }
                var unknown = Set<String>()
                for event in readManifest(in: dir) {
                    switch event {
                    case .speakerMarkedUnknown(let id): unknown.insert(id)
                    case .speakerRenamed(let id, _): unknown.remove(id)
                    default: break
                    }
                }
                var doc = prior
                let confirmed = doc.applySelfLabels(from: source, to: owner, unknown: unknown)
                guard doc != prior else { continue }
                try withSpeakerReviewLock {
                    guard !AmbientVault.isSessionEncrypted(in: dir), loadTranscript(in: dir) == prior else {
                        throw SpeakerVoiceprintStore.AssignmentError.changed
                    }
                    try saveTranscript(doc, in: dir)
                    for id in confirmed where prior.resolvedLabel(for: id) != owner {
                        try appendManifestEvent(.speakerRenamed(speakerId: id, displayName: owner), in: dir)
                    }
                }
            } catch {
                failures += 1
            }
        }
        return failures
    }
}

extension SpeakerVoiceprintStore.SelfAssignment {
    var confirmationMessage: String {
        let effect: String
        if let owner {
            let count = result.sampleCount - owner.sampleCount
            let added = count == 1 ? "1 new sample" : "\(count) new samples"
            effect = "Merge “\(source.name)” into “\(owner.name)” and remove the separate profile. You’ll keep your existing samples, add \(added) and combine notes. Your name, role and color stay the same."
        } else {
            effect = "“\(source.name)” will become your profile with \(source.sampleCount == 1 ? "1 saved sample" : "\(source.sampleCount) saved samples")."
        }
        let voice = result.hasVoiceprint
            ? "Only confirm if the samples are yours. Voice ID is used for “Only me” commands and private searches, and can be shared when you join a room."
            : "Add a sample later to enable Voice ID."
        return effect + "\n\nYap will update matching labels in completed local recordings. Commands restricted to “\(source.name)” will need review.\n\n" + voice
    }
}
