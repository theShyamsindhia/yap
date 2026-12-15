import Foundation

extension VibeAnalytics.Trends {
    // A transient index built alongside the existing report. No transcript text,
    // voiceprints, audio or speaker selections in preferences.
    struct Record: Identifiable, Equatable, Sendable {
        let id: String
        let date: Date
        let title: String
        let ambient: Bool
        let voices: Int
        let samples: [Source: Sample]
    }

    enum Focus: String, CaseIterable {
        case participation = "Participation", delivery = "Delivery", curiosity = "Curiosity", tone = "Tone"
        func pins(dictation: Bool) -> [Metric] {
            switch self {
            case .participation: return dictation ? [.pace, .length, .questions] : [.speakingTime, .airtime, .pace]
            case .delivery: return [.pace, .length, dictation ? .questions : .speakingTime]
            case .curiosity: return [.questions, .length, dictation ? .pace : .airtime]
            case .tone: return [.chill, .pace, dictation ? .length : .speakingTime]
            }
        }
        static func decode(_ raw: String, dictation: Bool) -> [Metric] {
            var result: [Metric] = []
            for token in raw.split(separator: "|") {
                if let m = Metric(rawValue: String(token)), !(dictation && m.conversationsOnly), !result.contains(m) {
                    result.append(m)
                    if result.count == 3 { break }
                }
            }
            return result.isEmpty ? participation.pins(dictation: dictation) : result
        }
    }

    enum Span: String, CaseIterable {
        case week = "7d", fortnight = "14d", weeks = "8w", months = "6mo"
        var count: Int { switch self { case .week: 7; case .fortnight: 14; case .weeks: 8; case .months: 6 } }
        var scale: String { switch self { case .week, .fortnight: "Daily"; case .weeks: "Weekly"; case .months: "Monthly" } }
        func periods(now: Date, offset: Int = 0, calendar cal: Calendar = .current) -> [Range<Date>] {
            let unit: Calendar.Component = self == .months ? .month : .day
            let step = self == .weeks ? 7 : 1
            let latest = self == .months ? cal.dateInterval(of: .month, for: now)!.end :
                cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: now))!
            let edges = (0...(count * 2)).map { i in
                cal.date(byAdding: unit, value: (i - count * (2 + offset)) * step, to: latest)!
            }
            return zip(edges, edges.dropFirst()).map { $0..<$1 }
        }
    }

    enum Group: String, CaseIterable {
        case all = "All", pair = "1∶1", group = "Groups"
        func matches(_ voices: Int) -> Bool {
            switch self { case .all: true; case .pair: voices == 2; case .group: voices > 2 }
        }
    }

    struct Bucket: Identifiable {
        let range: Range<Date>
        var id: Date { range.lowerBound }
        var sample = Sample()
    }

    struct Series {
        let current: [Bucket]
        let previous: [Bucket]
        let records: [Record]
        let priorRecords: [Record]
        let truncated: Bool
        let priorTruncated: Bool
        var range: Range<Date> { current.first!.id..<current.last!.range.upperBound }
        var prior: Range<Date> { previous.first!.id..<previous.last!.range.upperBound }
        var total: Sample { Sample.sum(current.map(\.sample)) }
        var baseline: Sample { Sample.sum(previous.map(\.sample)) }
        func change(_ metric: Metric) -> Int? {
            guard !truncated, !priorTruncated, total.enough(metric), baseline.enough(metric),
                  let now = total.value(metric), let before = baseline.value(metric) else { return nil }
            return now - before
        }
        func shared(with id: String, group: Group) -> [Record] {
            records.filter { $0.samples[.conversations("__you__")]?.calls == 1 &&
                $0.samples[.conversations(id)]?.calls == 1 && group.matches($0.voices) }
        }
    }

    func series(_ source: Source, span: Span, now: Date, offset: Int = 0, calendar: Calendar = .current) -> Series {
        let intervals = span.periods(now: now, offset: offset, calendar: calendar)
        var buckets = intervals.map { Bucket(range: $0) }
        let start = intervals[span.count].lowerBound
        let stop = intervals.last!.upperBound
        for (day, sample) in days[source] ?? [:] where day >= intervals[0].lowerBound && day < stop {
            if let i = intervals.firstIndex(where: { $0.contains(day) }) { buckets[i].sample.merge(sample) }
        }
        let cut = source == .dictations ? truncatedThrough : nil
        return Series(current: Array(buckets.suffix(span.count)), previous: Array(buckets.prefix(span.count)),
                      records: records.filter { $0.date >= start && $0.date < stop && $0.samples[source] != nil },
                      priorRecords: records.filter { $0.date >= intervals[0].lowerBound && $0.date < start && $0.samples[source] != nil },
                      truncated: cut.map { $0 >= start } ?? false,
                      priorTruncated: cut.map { $0 >= intervals[0].lowerBound } ?? false)
    }
}

extension VibeAnalytics.Trends.Sample {
    static func sum(_ samples: [Self]) -> Self {
        samples.reduce(into: Self()) { $0.merge($1) }
    }
    func enough(_ metric: VibeAnalytics.Trends.Metric) -> Bool {
        guard records >= 3, value(metric) != nil else { return false }
        switch metric {
        case .speakingTime: return speakingSeconds > 0
        case .pace: return pace.seconds >= 60
        case .questions: return eligible >= 12
        case .length: return turns >= 12
        case .airtime: return calls >= 3
        case .chill: return toneEvidence >= VibeAnalytics.minimumRankTurns
        }
    }
}
