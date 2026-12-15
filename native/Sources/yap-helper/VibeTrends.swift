import SwiftUI

extension VibeAnalytics {
    /// Rebuilt with the report from retained records. No second history store
    /// that could survive deleting a transcript or changing a speaker label.
    struct Trends: Equatable, Sendable {
        enum Source: Hashable, Sendable { case conversations(String), dictations }
        enum Period: String, CaseIterable {
            case day = "Day", week = "Week", month = "Month"
            var component: Calendar.Component {
                switch self {
                case .day: .day
                case .week: .weekOfYear
                case .month: .month
                }
            }
        }
        enum Metric: String, CaseIterable {
            case pace = "Pace", speakingTime = "Time", airtime = "Airtime", length = "Words / turn", questions = "Questions", chill = "Chill"
            var conversationsOnly: Bool { self == .airtime || self == .speakingTime }

            var unit: String {
                switch self {
                case .speakingTime: ""
                case .pace: " wpm"
                case .length: " words"
                default: "%"
                }
            }
        }
        struct Sample: Equatable, Sendable {
            var turns = 0, words = 0, questions = 0, eligible = 0
            var pace = PaceAccumulator()
            var moods = MoodDistribution()
            var speakingSeconds = 0.0
            var seconds = 0.0, totalSeconds = 0.0, equalSeconds = 0.0
            var calls = 0
            var records = 0
            var toneEvidence = 0

            mutating func add(text: String, count: Int, duration: Double?) {
                guard count > 0 else { return }
                turns += 1
                words += count
                if let duration, duration.isFinite { pace.add(words: count, seconds: duration) }
                if count >= 3 {
                    eligible += 1
                    if VoiceDNABuilder.isQuestion(text) { questions += 1 }
                }
            }

            mutating func merge(_ other: Self) {
                turns += other.turns
                words += other.words
                questions += other.questions
                eligible += other.eligible
                pace.merge(other.pace)
                moods.merge(other.moods)
                speakingSeconds += other.speakingSeconds
                seconds += other.seconds
                totalSeconds += other.totalSeconds
                equalSeconds += other.equalSeconds
                calls += other.calls
                records += other.records
                toneEvidence += other.toneEvidence
            }

            var equalShare: Int? {
                totalSeconds > 0 ? Int((100 * equalSeconds / totalSeconds).rounded()) : nil
            }

            func value(_ metric: Metric) -> Int? {
                switch metric {
                case .speakingTime: speakingSeconds > 0 && speakingSeconds < Double(Int.max) ? max(1, Int(speakingSeconds.rounded())) : nil
                case .pace: pace.wordsPerMinute
                case .airtime: totalSeconds > 0 ? Int((100 * seconds / totalSeconds).rounded()) : nil
                case .length: turns >= 3 ? Int((Double(words) / Double(turns)).rounded()) : nil
                case .questions: eligible >= 3 ? Int((100 * Double(questions) / Double(eligible)).rounded()) : nil
                case .chill: moods.total > 0 ? moods.chillScore : nil
                }
            }
        }

        var days: [Source: [Date: Sample]] = [:]
        var names: [String: String] = [:]
        var records: [Record] = []
        var truncatedThrough: Date?

        /// Aggregate raw denominators, never averages of daily percentages.
        func grouped(_ source: Source, by period: Period, calendar: Calendar = .current) -> [(date: Date, sample: Sample)] {
            var buckets: [Date: Sample] = [:]
            for (day, sample) in days[source] ?? [:] where sample.turns > 0 || sample.moods.total > 0 {
                guard let date = calendar.dateInterval(of: period.component, for: day)?.start else { continue }
                buckets[date, default: Sample()].merge(sample)
            }
            return buckets.map { (date: $0.key, sample: $0.value) }.sorted { $0.date > $1.date }
        }
    }
}

struct VibeTrendsButton: View {
    let trends: VibeAnalytics.Trends
    var person = "__you__"
    var labeled = false
    @State private var showing = false

    var body: some View {
        if !trends.days.isEmpty {
            Button { showing = true } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chart.xyaxis.line").font(.system(size: 12))
                    if labeled { Text("Trends").font(.system(size: 12, weight: .medium)) }
                }
                .foregroundStyle(.secondary)
                .frame(minWidth: 24, minHeight: 24).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("See how speaking patterns change over time")
            .accessibilityLabel("Speaking trends")
            .sheet(isPresented: $showing) { VibeTrendsView(trends: trends, person: person) }
        }
    }
}

struct VibeTrendsView: View {
    typealias Trends = VibeAnalytics.Trends
    let trends: Trends
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @State private var source: Trends.Source
    @State private var period = Trends.Period.day
    @State private var metric = Trends.Metric.pace

    init(trends: Trends, person: String = "__you__", metric: Trends.Metric = .pace, period: Trends.Period = .day) {
        self.trends = trends
        _metric = State(initialValue: metric)
        _period = State(initialValue: period)
        let first = trends.names.keys.sorted().first ?? person
        let fallback: Trends.Source = trends.days[.dictations] != nil ? .dictations : .conversations(first)
        _source = State(initialValue: trends.days[.conversations(person)] != nil ? .conversations(person) : fallback)
    }

    private var sources: some View {
        Picker("Speaker", selection: $source) {
            if trends.names["__you__"] != nil {
                Text("You · Conversations").tag(Trends.Source.conversations("__you__"))
            }
            if trends.days[.dictations] != nil {
                Text("You · Dictations").tag(Trends.Source.dictations)
            }
            ForEach(trends.names.keys.filter { $0 != "__you__" }.sorted(), id: \.self) { id in
                Text(trends.names[id] ?? id).tag(Trends.Source.conversations(id))
            }
        }
        .labelsHidden()
        .onChange(of: source) { _, value in
            if value == .dictations && metric.conversationsOnly { metric = .pace }
        }
    }

    var body: some View {
        let series = trends.grouped(source, by: period)
        let active: Trends.Metric = source == .dictations && metric.conversationsOnly ? .pace : metric
        let peak = series.compactMap { $0.sample.value(active) }.max() ?? 0
        let scale = active == .pace || active == .length || active == .speakingTime ? max(1, peak) : 100
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                Text("Speaking trends").font(.system(size: 23, weight: .medium, design: .serif))
                Spacer()
                Button("Done") { dismiss() }.buttonStyle(MatteButtonStyle()).keyboardShortcut(.cancelAction)
            }
            HStack {
                sources.frame(width: 244)
                Spacer()
                Picker("Group by", selection: $period) {
                    ForEach(Trends.Period.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.labelsHidden().pickerStyle(.segmented).frame(width: 225)
            }
            Picker("Metric", selection: $metric) {
                ForEach(Trends.Metric.allCases.filter { source != .dictations || !$0.conversationsOnly }, id: \.self) {
                    Text($0.rawValue).tag($0)
                }
            }.labelsHidden().pickerStyle(.segmented)
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(series, id: \.date) { item in
                        row(date: item.date, sample: item.sample, metric: active, scale: scale)
                        Divider()
                    }
                }
            }
            .frame(height: 252)
            .id([period.rawValue, metric.rawValue, String(describing: source)])
            .overlay {
                if series.isEmpty {
                    Text("No dated speech available.").foregroundStyle(.secondary)
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(guide(active))
                Text(source == .dictations
                     ? "Uses your saved dictations among the latest 1,000 entries. Only periods with data appear."
                     : "Uses saved conversations by start date. Only periods with data appear. Speaker labels can be inaccurate.")
            }
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(22).frame(width: 586, alignment: .leading)
        .background(Palette.paper(scheme)).tint(Palette.accent)
    }

    private func guide(_ metric: Trends.Metric) -> String {
        switch metric {
        case .speakingTime: "Total speaking time across timed turns, including short and solo conversations. Overlapping turns by the same speaker count once."
        case .pace: "Pace uses timed speech of at least three words. Short samples can vary widely."
        case .airtime: "The tick marks an equal split for the group size. Counts calls with two or more speakers and at least 15 seconds of speech."
        case .length: "Average words per turn. At least three turns are needed."
        case .questions: "Estimated from phrasing and punctuation in turns of three or more words. At least three such turns are needed."
        case .chill: "An estimate from local mood tags. Small samples and background noise can shift the score."
        }
    }

    private func label(_ date: Date) -> String {
        let day = date.formatted(.dateTime.month(.abbreviated).day().year())
        switch period {
        case .day: return day
        case .week: return "Week of " + day
        case .month: return date.formatted(.dateTime.month(.wide).year())
        }
    }

    private func evidence(_ sample: Trends.Sample, metric: Trends.Metric) -> String {
        switch metric {
        case .pace: return sample.pace.seconds > 0 ? "\(sample.pace.seconds.formatted(.number.precision(.fractionLength(0))))s timed" : "No timed speech"
        case .airtime:
            guard let equal = sample.equalShare else { return "No group data" }
            return "\(sample.calls) \(sample.calls == 1 ? "call" : "calls") · \(equal)% split"
        case .chill: return "\(sample.moods.total) tagged"
        case .questions: return "\(sample.questions) of \(sample.eligible) turns"
        case .speakingTime, .length: return "\(sample.turns) \(source == .dictations ? "takes" : "turns")"
        }
    }

    private func row(date: Date, sample: Trends.Sample, metric: Trends.Metric, scale: Int) -> some View {
        let value = sample.value(metric)
        let labelText = metric == .speakingTime ? VibeAnalytics.speakingTime(sample.speakingSeconds) : value.map { "\($0)" + metric.unit }
        return HStack(spacing: 10) {
            Text(label(date)).frame(width: 146, alignment: .leading)
            GeometryReader { geo in
                if let value {
                    ZStack(alignment: .leading) {
                        Capsule().fill(.secondary.opacity(0.13))
                        Capsule().fill(Palette.accent).frame(width: geo.size.width * CGFloat(value) / CGFloat(scale))
                        if metric == .airtime, let equal = sample.equalShare {
                            Rectangle().frame(width: 1.5, height: 13).offset(x: geo.size.width * CGFloat(equal) / 100)
                        }
                    }.frame(height: geo.size.height)
                }
            }.frame(height: 7).accessibilityHidden(true)
            Text(labelText ?? "—").fontWeight(.medium)
                .frame(width: 76, alignment: .trailing)
                .accessibilityLabel(labelText ?? "Insufficient data")
            Text(evidence(sample, metric: metric)).font(.callout).foregroundStyle(.secondary)
                .frame(width: 126, alignment: .trailing)
        }
        .monospacedDigit().frame(minHeight: 35).padding(.trailing, 10)
        .accessibilityElement(children: .combine)
    }
}
