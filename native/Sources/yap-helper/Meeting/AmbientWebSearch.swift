import Foundation

enum AmbientWebEngine: String, Codable, CaseIterable, Sendable {
    case duckDuckGo, google, bing, brave

    var name: String {
        switch self {
        case .duckDuckGo: "DuckDuckGo"
        case .google: "Google"
        case .bing: "Bing"
        case .brave: "Brave Search"
        }
    }

    private var endpoint: String {
        switch self {
        case .duckDuckGo: "https://duckduckgo.com/"
        case .google: "https://www.google.com/search"
        case .bing: "https://www.bing.com/search"
        case .brave: "https://search.brave.com/search"
        }
    }

    func url(for query: String) -> URL? {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              query.count <= 120, !query.contains(where: \.isNewline),
              var parts = URLComponents(string: endpoint) else { return nil }
        parts.queryItems = [URLQueryItem(name: "q", value: query)]
        // Engines interpret a raw '+' as a space (e.g. C++).
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return parts.url
    }
}

/// Automatic requests require independent consent. Only a click opens
/// the selected search engine in the browser.
struct AmbientSearchPrompt: Equatable, Sendable {
    let text: String
    let engine: AmbientWebEngine?
    let askModel: Bool
    var automatic = false

    // Restrict background lookups to short factual questions. Fragments,
    // free-form topic mentions and private recall stay click-only.
    static func canSend(_ text: String) -> Bool {
        let words = AmbientLiveSearch.words(text)
        guard words.joined(separator: " ") == text, (3...12).contains(words.count),
              let first = words.first, ["who", "where", "what", "why", "when", "how"].contains(first),
              suggestion(text) == text, !text.hasPrefix("how to "), !needsWeb(text) else { return false }
        let privateTerms: Set<String> = ["name", "called", "meeting", "client", "salary", "doctor", "hospital",
            "medical", "diagnosis", "dose", "bank", "card", "home", "live", "office", "location", "number",
            "key", "keys", "login", "code", "api", "contact", "message", "conversation", "project", "company",
            "his", "her", "him", "their", "them", "us", "patient", "treatment", "prescription", "insurance",
            "payment", "credit", "debit", "tax", "street", "school", "birthday", "passport", "ssn", "file",
            "employee", "manager", "boss", "mom", "dad", "wife", "husband", "son", "daughter", "s", "re",
            "happening", "wrong", "going", "doing", "here", "there", "next", "again", "someone", "everyone"]
        return privateTerms.isDisjoint(with: words) && !words.contains { $0.contains(where: \.isNumber) }
    }

    // A cut such as "what is" can hide the recall cue from the local ranker.
    // Avoid sending questions embedded in private context or longer speech.
    static func canSend(_ text: String, from partial: String) -> Bool {
        guard canSend(text), partial.count <= 600 else { return false }
        let words = AmbientLiveSearch.words(partial.replacingOccurrences(
            of: #"(?i)\b(what|where|when|who|why|how)['’]s\b"#, with: "$1 is", options: .regularExpression))
        let count = text.split(separator: " ").count
        guard words.suffix(count).joined(separator: " ") == text,
              partial.rangeOfCharacter(from: CharacterSet(charactersIn: "@/#=+")) == nil else { return false }
        return words.dropLast(count).allSatisfy { ["so", "okay", "anyway", "well", "um", "uh", "hey"].contains($0) }
    }

    var webURL: URL? { engine?.url(for: text) }

    /// These need fresh information. Leave them to an explicitly opened search.
    static func needsWeb(_ text: String) -> Bool {
        let terms = Set(AmbientLiveSearch.words(text))
        return !terms.isDisjoint(with: ["current", "currently", "latest", "news", "weather", "forecast",
                                          "today", "tomorrow", "now", "price", "prices", "stock", "score", "live"])
    }

    private static let starts = [
        "what is", "what are", "what was", "what causes", "what does", "what did",
        "where is", "where are", "where was", "when is", "when was", "when did",
        "who is", "who was", "who invented", "who wrote", "who discovered",
        "how many", "how much", "how far", "how fast", "how long", "how tall", "how old",
        "how is", "how do", "how does", "how to", "why do", "why does", "why is", "why are",
        "tell me about", "talking about", "reading about", "search for", "look up"
    ].map { $0.split(separator: " ").map(String.init) }
    private static let topicPrefixes = Set(["tell", "talking", "reading", "search", "look"])
    private static let skip: Set<String> = [
        "i", "me", "my", "mine", "our", "ours", "we", "you", "your", "he", "she", "they",
        "yesterday", "earlier", "remember", "password", "passcode", "address", "email",
        "phone", "otp", "pin", "account", "token", "secret", "private", "confidential",
        "that", "it", "this", "there", "actually", "instead", "sorry", "forget", "cancel", "scratch", "nevermind"
    ]

    /// Suggest only a short, recognizable question or topic from the current
    /// spoken clause. This filter reduces noise. It cannot certify privacy.
    static func suggestion(_ partial: String) -> String? {
        let clause = partial.suffix(600).trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: { ".?!;\n".contains($0) }).last ?? ""
        let words = Array(AmbientLiveSearch.words(String(clause)
            .replacingOccurrences(of: #"(?i)\b(what|where|when|who|why|how)['’]s\b"#,
                                  with: "$1 is", options: .regularExpression)).suffix(18))
        for i in words.indices.reversed() {
            guard let start = starts.first(where: { $0.first == words[i] && words[i...].starts(with: $0) }) else { continue }
            let subject = words.dropFirst(i + start.count)
            guard let last = subject.last, subject.count <= 10,
                  !subject.contains(where: { skip.contains($0) || $0.count > 30 || ($0.count >= 5 && $0.contains(where: \.isNumber)) }),
                  !["and", "of", "a", "an", "the", "in", "to", "for", "or", "is", "are", "on", "with"].contains(last)
            else { return nil }
            let topic = topicPrefixes.contains(words[i])
            let query = (topic ? subject : words[i...]).joined(separator: " ")
            let count = AmbientLiveSearch.Query(subject.joined(separator: " ")).terms.count
            guard query.count <= 120, count >= (topic ? 2 : 1) else { return nil }
            return query
        }
        return nil
    }
}
