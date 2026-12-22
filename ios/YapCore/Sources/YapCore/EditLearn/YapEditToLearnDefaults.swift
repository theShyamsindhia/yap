import Foundation

extension YapEditToLearnEngine {
    /// With the keyboard's own list of ordinary English.
    public static func compare(dictated: String, committed: String, gate: YapEditLearnGate) -> YapEditToLearnOutcome {
        guard gate.isOpen else { return .none(.locked) }
        let english = YapGlideLexicon.english
        return compare(dictated: dictated, committed: committed, gate: gate) { english.containsOrdinaryWord($0) }
    }
}

extension YapGlideLexicon {
    /// Whether `word` is in the list as anything but a name. The list has a few hundred names
    /// for the glide decoder, "Claude" and "GitHub" among them, and those are what there is to
    /// learn here. A word it only ever writes with a capital is one, but for the days, the
    /// months and "I'm".
    func containsOrdinaryWord(_ word: String) -> Bool {
        guard let path = Self.keyPath(of: word), path.count >= 2 else { return false }
        let lowered = word.lowercased()
        let bucket = Int(path[0]) * 26 + Int(path[path.count - 1])
        for item in bucketItems[Int(bucketStart[bucket])..<Int(bucketStart[bucket + 1])] {
            let listed = words[Int(item)]
            guard listed.lowercased() == lowered else { continue }
            if listed == lowered || lowered.hasPrefix("i'") || YapVoiceMagicText.isAlwaysCapitalized(lowered) { return true }
        }
        return false
    }
}
