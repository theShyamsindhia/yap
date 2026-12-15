import SwiftUI

typealias VibeStats = VibeAnalytics.Trends

extension VibeStats.Metric {
    func title(_ dictation: Bool) -> String {
        switch self {
        case .speakingTime: "Speaking time"
        case .length: dictation ? "Words per take" : "Words per turn"
        default: rawValue
        }
    }

    var symbol: String {
        switch self {
        case .speakingTime: "clock"
        case .airtime: "chart.pie"
        case .pace: "speedometer"
        case .questions: "questionmark.bubble"
        case .length: "text.alignleft"
        case .chill: "water.waves"
        }
    }

    func tint(_ scheme: ColorScheme) -> Color {
        switch self {
        case .airtime: scheme == .dark ? Color(red: 0.69, green: 0.81, blue: 0.60) : Color(red: 0.26, green: 0.44, blue: 0.22)
        case .pace: scheme == .dark ? Color(red: 0.95, green: 0.76, blue: 0.45) : Color(red: 0.60, green: 0.34, blue: 0.08)
        case .questions, .length: scheme == .dark ? Color(red: 0.80, green: 0.70, blue: 0.97) : Color(red: 0.44, green: 0.29, blue: 0.66)
        default: scheme == .dark ? Color(red: 0.61, green: 0.77, blue: 0.87) : Color(red: 0.18, green: 0.41, blue: 0.57)
        }
    }

    func display(_ value: Int?) -> String {
        guard let value else { return "—" }
        switch self {
        case .speakingTime: return AmbientFormat.preciseDuration(Double(value))
        case .chill: return "\(value)/100"
        case .length: return "\(value)"
        default: return "\(value)" + unit
        }
    }

    func formatted(_ sample: VibeStats.Sample) -> String {
        if self == .speakingTime { return VibeAnalytics.speakingTime(sample.speakingSeconds) ?? "—" }
        return display(sample.value(self))
    }

    func delta(_ diff: Int?) -> String {
        guard let diff else { return "—" }
        if diff == 0 { return "No change" }
        let sign = diff < 0 ? "−" : "+"
        switch self {
        case .questions, .airtime, .chill: return sign + "\(abs(diff)) pts"
        default: return sign + display(abs(diff))
        }
    }

    func evidence(_ s: VibeStats.Sample, dictation: Bool) -> String {
        let turns = dictation ? "takes" : "turns"
        switch self {
        case .speakingTime: return "Includes solo conversations. Overlapping speech by the same person counts once."
        case .airtime: return s.equalShare.map { "An equal split across these group sizes would be \($0)%. Unnamed voices count." } ?? "Needs at least two voices and 15 seconds of speech in a conversation."
        case .pace: return "\(AmbientFormat.preciseDuration(s.pace.seconds)) of timed speech in \(turns) of at least three words and 0.8 seconds."
        case .questions: return "\(s.questions) of \(s.eligible) eligible \(turns) sounded like questions. Requires three \(turns) of at least three words."
        case .length: return "\(s.words) words across \(s.turns) \(turns). Requires at least three \(turns)."
        case .chill: return "Estimated from \(s.moods.total) tone tags. Voice and background noise can affect the score." + (dictation ? " Calm tags get one fifth weight." : "")
        }
    }
}

extension Range where Bound == Date {
    var vibeLabel: String {
        let end = upperBound.addingTimeInterval(-1)
        let style = Date.FormatStyle.dateTime.month(.abbreviated).day()
        let cal = Calendar.current
        let first = lowerBound.formatted(style)
        if cal.isDate(lowerBound, inSameDayAs: end) { return first }
        let last = end.formatted(style)
        if cal.isDate(lowerBound, equalTo: end, toGranularity: .month) {
            let day = lowerBound.formatted(.dateTime.day())
            if first.hasPrefix(day) { return day + "–" + last }
            return first + "–" + end.formatted(.dateTime.day())
        }
        return first + "–" + last
    }
}

struct VibePlot: View {
    let metric: VibeStats.Metric
    let series: VibeStats.Series
    let span: VibeStats.Span
    var showPrevious = false
    var large = false
    var compact = false
    var showDates = true
    var selection: ClosedRange<Int>? = nil
    var choose: (Int, Int) -> Void = { _, _ in }
    @Environment(\.colorScheme) private var scheme
    @FocusState private var focused: Bool
    @State private var hover: Int?
    @State private var anchor: Int?
    @State private var cursor: Int?

    private func key(_ step: Int, extend: Bool) {
        let start = cursor ?? selection?.lowerBound ?? (step > 0 ? -1 : span.count)
        let end = min(span.count - 1, max(0, start + step))
        if !extend || anchor == nil { anchor = min(span.count - 1, max(0, extend ? start : end)) }
        cursor = end
        choose(anchor ?? end, end)
    }

    var body: some View {
        let values = series.current.map { $0.sample.value(metric) }
        let past = series.previous.map { $0.sample.value(metric) }
        let peak = max(1, (values + (showPrevious ? past : [])).compactMap { $0 }.max() ?? 1)
        let scale = [.questions, .airtime, .chill].contains(metric) ? 100 : peak
        let ink = metric.tint(scheme)
        let height: CGFloat = compact ? 26 : (large ? 108 : 52)
        let axis: CGFloat = large ? 60 : 0
        HStack(spacing: 0) {
            if large {
                VStack(alignment: .leading) {
                    Text(metric.display(scale)).lineLimit(1).minimumScaleFactor(0.7)
                    Spacer()
                    Text(metric.display(0))
                }.font(.caption).foregroundStyle(.secondary).frame(width: axis, height: height, alignment: .leading)
                    .padding(.bottom, 20)
            }
            GeometryReader { geo in
                let w = geo.size.width / CGFloat(span.count)
                let index: (CGFloat) -> Int = { min(span.count - 1, max(0, Int($0 / max(w, 1)))) }
                Canvas { ctx, size in
                    if !compact {
                        for i in 0...3 {
                            let line = CGRect(x: 0, y: height * CGFloat(i) / 3, width: size.width, height: 0.7)
                            ctx.fill(Path(line), with: .color(.secondary.opacity(i == 3 ? 0.4 : 0.17)))
                        }
                    }
                    var previous: CGPoint?
                    for i in values.indices {
                        let x = w * (CGFloat(i) + 0.5)
                        if !compact && (hover == i || selection?.contains(i) == true) {
                            ctx.fill(Path(roundedRect: CGRect(x: x - w / 2, y: 0, width: w, height: height), cornerRadius: 4),
                                     with: .color(ink.opacity(0.18)))
                        }
                        let bw = min(w * (showPrevious ? 0.29 : 0.54), showPrevious ? 24 : 36)
                        if showPrevious, let old = past[i] {
                            let h = max(2, height * CGFloat(old) / CGFloat(scale))
                            ctx.fill(Path(roundedRect: CGRect(x: x - bw - 1, y: height - h, width: bw, height: h), cornerRadius: 2), with: .color(.secondary.opacity(0.5)))
                        }
                        if let value = values[i] {
                            let h = max(2, height * CGFloat(value) / CGFloat(scale))
                            if compact {
                                let point = CGPoint(x: x, y: max(2, height - h))
                                if let previous {
                                    var path = Path()
                                    path.move(to: previous)
                                    path.addLine(to: point)
                                    ctx.stroke(path, with: .color(ink), lineWidth: 1.4)
                                }
                                ctx.fill(Path(ellipseIn: CGRect(x: x - 2, y: point.y - 2, width: 4, height: 4)), with: .color(ink))
                                previous = point
                            } else {
                                let left = showPrevious ? x + 1 : x - bw / 2
                                ctx.fill(Path(roundedRect: CGRect(x: left, y: height - h, width: bw, height: h), cornerRadius: 2), with: .color(ink))
                                if metric == .airtime, let split = series.current[i].sample.equalShare {
                                    ctx.fill(Path(CGRect(x: left - 1, y: height * (1 - CGFloat(split) / 100), width: bw + 2, height: 1.5)), with: .color(.primary))
                                }
                            }
                        } else {
                            previous = nil
                            ctx.fill(Path(CGRect(x: x - 2, y: height - 1, width: 4, height: 1)), with: .color(.secondary.opacity(0.55)))
                        }
                        if showDates && !compact {
                            let d = series.current[i].id
                            let label = span == .months ? d.formatted(.dateTime.month(.abbreviated)) :
                                (span == .weeks ? d.formatted(.dateTime.month(.abbreviated).day()) : d.formatted(.dateTime.day()))
                            ctx.draw(Text(label).font(.system(size: 10)).foregroundStyle(.secondary), at: CGPoint(x: x, y: height + 12))
                        }
                    }
                }
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    if case .active(let p) = phase { hover = index(p.x) } else { hover = nil }
                }
                .overlay(alignment: .top) {
                    if !compact, let i = hover, values.indices.contains(i) {
                        Text(series.current[i].range.vibeLabel + " · " + (values[i] == nil ? "No sample" : metric.display(values[i])))
                            .font(.caption.weight(.medium)).padding(.horizontal, 7).padding(.vertical, 3)
                            .background(.regularMaterial, in: Capsule()).allowsHitTesting(false)
                    }
                }
                .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                    focused = true
                    anchor = index(value.startLocation.x)
                    cursor = index(value.location.x)
                    if !large { choose(index(value.startLocation.x), index(value.location.x)) }
                }.onEnded { value in choose(index(value.startLocation.x), index(value.location.x)) })
                .focusable(!compact).focused($focused)
                .onKeyPress(keys: [.leftArrow, .rightArrow]) { press in
                    key(press.key == .leftArrow ? -1 : 1, extend: press.modifiers.contains(.shift))
                    return .handled
                }
                .onChange(of: selection) { _, range in
                    if range == nil || cursor.map({ range?.contains($0) != true }) == true {
                        anchor = nil
                        cursor = nil
                    }
                }
                .accessibilityLabel(metric.rawValue + " by date")
                .accessibilityValue(selection.map { r in
                    let range = series.current[r.lowerBound].id..<series.current[r.upperBound].range.upperBound
                    return range.vibeLabel + ", " + metric.formatted(.sum(series.current[r].map(\.sample)))
                } ?? "Select a date")
                .accessibilityAdjustableAction { key($0 == .increment ? 1 : -1, extend: false) }
            }
        }
        .frame(height: height + (showDates && !compact ? 20 : 0))
    }
}
