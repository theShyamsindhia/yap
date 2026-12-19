import Foundation
import NaturalLanguage

/// The three word helpers Yap for Mac's formatter and rewrite validator lean on, ported from
/// `native/Sources/yap-helper/Vocabulary.swift`: whether a word is ordinary English, how
/// close two spellings are, and a rough key for how a word sounds.
public enum YapLexicon {
    /// Everyday English, from the word embedding that ships with the system (about 57,000
    /// words, including inflections such as "running" or "commits"). Loading takes a moment,
    /// so warm it before the first dictation.
    private static let english = NLEmbedding.wordEmbedding(for: .english)

    /// Whether the system word list could be loaded. Without it `isEveryday` falls back to
    /// guessing from capitalization.
    public static var hasWordList: Bool {
        english != nil
    }

    public static func warmUp() {
        _ = english?.contains("warm")
    }

    /// Whether a word is ordinary English. Contractions count when the word they shorten does
    /// ("don't", "it's", "we'll"); the word list has none of them. A name's possessive does not.
    public static func isEveryday(_ word: String) -> Bool {
        let lower = word.lowercased().replacingOccurrences(of: "’", with: "'")
        if let apostrophe = lower.firstIndex(of: "'") {
            let stem = String(lower[..<apostrophe])
            let ending = String(lower[lower.index(after: apostrophe)...])
            guard contractionEndings.contains(ending) else { return false }
            if ending == "t" { return negations.contains(stem) || (stem.hasSuffix("n") && isEveryday(String(stem.dropLast()))) }
            return isEveryday(stem)
        }
        let letters = lower.filter { $0.isLetter }
        guard !letters.isEmpty else { return false }
        guard let english else {
            // No word list on this device: a lowercase word of ordinary length is taken as
            // everyday, which keeps the formatter from repairing words it cannot check.
            return letters.count >= 3 && word == word.lowercased()
        }
        return english.contains(letters)
    }

    private static let contractionEndings: Set<String> = ["t", "s", "re", "ll", "ve", "d", "m"]
    /// "can't", "won't", "shan't", "ain't": the part before "'t" is not the word plus "n".
    private static let negations: Set<String> = ["can", "won", "shan", "ain"]

    /// 1 minus the edit distance over the longer length.
    public static func similarity(_ a: [UInt8], _ b: [UInt8]) -> Double {
        let longest = max(a.count, b.count)
        guard longest > 0 else { return 1 }
        // Too different in length to reach the threshold; skip the full comparison.
        if Double(abs(a.count - b.count)) / Double(longest) > 0.4 { return 0 }
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        var previous = [Int](repeating: 0, count: b.count + 1)
        var current = [Int](repeating: 0, count: b.count + 1)
        for j in 0...b.count { previous[j] = j }
        for i in 1...a.count {
            current[0] = i
            for j in 1...b.count {
                let substitution = previous[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1)
                current[j] = min(substitution, previous[j] + 1, current[j - 1] + 1)
            }
            swap(&previous, &current)
        }
        return 1 - Double(previous[b.count]) / Double(longest)
    }

    /// A rough consonant skeleton of how a word sounds, so "broad" and "prod" share a key.
    public static func soundKey(_ word: String) -> [UInt8] {
        let letters = Array(word.lowercased().utf8.filter { ($0 >= 97 && $0 <= 122) || ($0 >= 48 && $0 <= 57) })
        var key: [UInt8] = []
        func push(_ character: Character) {
            guard let byte = character.asciiValue else { return }
            if key.last != byte { key.append(byte) }
        }
        var index = 0
        while index < letters.count {
            let letter = Character(UnicodeScalar(letters[index]))
            let next = index + 1 < letters.count ? Character(UnicodeScalar(letters[index + 1])) : nil
            let soft = next.map { "eiy".contains($0) } ?? false
            var consumed = 1
            switch letter {
            case "0"..."9": push(letter)
            case "a", "e", "i", "o", "u": if index == 0 { push("A") }
            case "y": if index == 0 { push("Y") }
            case "w": if index == 0 { push("W") }
            case "h": if index == 0 { push("H") }
            case "c":
                if next == "h" { push("X"); consumed = 2 } else if next == "k" { push("K"); consumed = 2 }
                else { push(soft ? "S" : "K") }
            case "s": if next == "h" { push("X"); consumed = 2 } else { push("S") }
            case "t": if next == "h" { push("T"); consumed = 2 } else { push("T") }
            case "p": if next == "h" { push("F"); consumed = 2 } else { push("P") }
            case "g": if next == "h" { consumed = 2 } else { push(soft ? "J" : "K") }
            case "b": push("P")
            case "d": push("T")
            case "j": push("J")
            case "k", "q": push("K")
            case "v", "f": push("F")
            case "z": push("S")
            case "x": push("K"); push("S")
            case "l", "m", "n", "r": push(Character(letter.uppercased()))
            default: break
            }
            index += consumed
        }
        return key
    }
}
