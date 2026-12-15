import SwiftUI

struct VibeBriefView: View {
    typealias Metric = VibeStats.Metric
    typealias Sample = VibeStats.Sample
    typealias Record = VibeStats.Record
    enum Mode: String, CaseIterable { case brief = "Brief", rhythm = "Rhythm", people = "People" }

    let trends: VibeStats
    var initialPeer: String? = nil
    var showCards: (() -> Void)? = nil
    var open: (Record) -> Void = { _ in }
    @Environment(\.colorScheme) private var scheme
    @AppStorage("yap.vibes.pins.conversations") private var conversationPins = ""
    @AppStorage("yap.vibes.pins.dictation") private var dictationPins = ""
    @State var mode: Mode = .brief
    @State var speaker = "__you__"
    @State var dictation = false
    @State var span = VibeStats.Span.fortnight
    @State var offset = 0
    @State var feature: Metric?
    @State var selection: ClosedRange<Int>?
    @State var peer: String?
    @State var filter = VibeStats.Group.all
    @State private var preset: VibeStats.Focus?
    @State private var page = 0
    @State private var edit = false
    @State private var breakdown = false
    @State private var previous = true
    @State private var today = Calendar.current.startOfDay(for: Date())

    private var ids: [String] {
        trends.names.keys.sorted { a, b in
            if a == "__you__" || b == "__you__" { return a == "__you__" && a != b }
            return (trends.names[a] ?? a).localizedStandardCompare(trends.names[b] ?? b) == .orderedAscending
        }
    }
    private var person: String { trends.names[speaker] != nil ? speaker : ids.first ?? "__you__" }
    private var takes: Bool { mode != .people && (ids.isEmpty || (dictation && trends.days[.dictations] != nil)) }
    private var source: VibeStats.Source { takes ? .dictations : .conversations(mode == .people ? "__you__" : person) }
    private var pins: [Metric] { preset?.pins(dictation: takes) ?? VibeStats.Focus.decode(takes ? dictationPins : conversationPins, dictation: takes) }
    private var metrics: [Metric] { Metric.allCases.filter { !takes || !$0.conversationsOnly } }
    private var active: Metric { feature.flatMap { metrics.contains($0) ? $0 : nil } ?? pins[0] }
    private var focuses: [VibeStats.Focus] { VibeStats.Focus.allCases.filter { !takes || $0 != .participation } }
    private var owner: String { takes || person == "__you__" ? "You" : trends.names[person] ?? "Speaker" }
    private var hasPeers: Bool { trends.names["__you__"] != nil && ids.count > 1 }

    private func save(_ items: [Metric]) {
        let raw = items.map(\.rawValue).joined(separator: "|")
        if takes { dictationPins = raw } else { conversationPins = raw }
        preset = nil
        feature = nil
    }

    private func clearRange() {
        selection = nil
        page = 0
    }

    private func reset() {
        clearRange()
        preset = nil
        feature = nil
        filter = .all
        breakdown = false
    }

    var body: some View {
        let series = trends.series(source, span: span, now: today, offset: offset)
        VStack(spacing: 0) {
            navigation
                .padding(.horizontal, 20).padding(.vertical, 10)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 13) {
                    periodBar(series)
                    if span == .months && offset == 0 {
                        Text("The last month is still in progress.").font(.caption).foregroundStyle(.secondary)
                    }
                    if mode == .people {
                        people(series)
                    } else if series.total.records == 0 {
                        empty("No saved " + (takes ? "dictations" : "conversations") + " in this period.")
                    } else {
                        if series.priorTruncated {
                            Text("Only the newest 1,000 entries are available. Changes are hidden because the history is incomplete.")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        if mode == .brief { brief(series) } else { rhythm(series) }
                    }
                }
                .padding(.horizontal, 24).padding(.top, 12).padding(.bottom, 24)
            }
            .id("\(mode.rawValue)-\(offset)-\(span.rawValue)-\(speaker)-\(takes)")
        }
        .buttonStyle(.plain)
        .foregroundStyle(VibePalette.ink(scheme))
        .onChange(of: span) { _, _ in offset = 0; clearRange() }
        .onChange(of: trends) { _, _ in
            clearRange()
            if trends.names[speaker] == nil { speaker = "__you__" }
            if let peer, trends.names[peer] == nil { self.peer = nil }
            if !hasPeers && mode == .people { mode = .brief }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            today = Calendar.current.startOfDay(for: Date())
            clearRange()
        }
        .onAppear {
            today = Calendar.current.startOfDay(for: Date())
            if let initialPeer, hasPeers {
                peer = initialPeer
                mode = .people
            }
        }
    }

    private var navigation: some View {
        HStack(spacing: 10) {
            if mode != .people {
                Menu {
                    ForEach(ids, id: \.self) { id in
                        Button(trends.names[id] ?? id) { speaker = id; dictation = false; reset() }
                    }
                } label: {
                    Label(owner, systemImage: "person").lineLimit(1).truncationMode(.tail)
                }
                .menuStyle(.borderlessButton).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 130, alignment: .leading).disabled(ids.isEmpty)
                if trends.days[.dictations] != nil && !ids.isEmpty {
                    Picker("Source", selection: Binding(get: { takes }, set: { value in
                        dictation = value
                        if value { speaker = "__you__" }
                        reset()
                    })) {
                        Text("Conversations").tag(false)
                        Text("Dictations").tag(true)
                    }.labelsHidden().pickerStyle(.segmented).fixedSize().controlSize(.small)
                } else {
                    Text(takes ? "Dictations" : "Conversations").foregroundStyle(.secondary).font(.callout)
                }
            } else {
                Label("Shared conversations", systemImage: "person.2").font(.callout.weight(.medium))
            }
            Spacer(minLength: 0)
            Picker("View", selection: Binding(get: { mode }, set: { value in
                if value == .people { peer = person == "__you__" ? nil : person }
                mode = value
                reset()
            })) {
                ForEach(Mode.allCases.filter { $0 != .people || hasPeers }, id: \.self) {
                    Text($0.rawValue).tag($0)
                }
            }.labelsHidden().pickerStyle(.segmented).controlSize(.small).fixedSize()
            if let showCards {
                Button(action: showCards) {
                    Image(systemName: "rectangle.stack.person.crop").frame(width: 23, height: 23)
                }.help("Voice cards, layouts and sharing").accessibilityLabel("Voice cards, layouts and sharing")
            }
        }
    }

    private func periodBar(_ series: VibeStats.Series) -> some View {
        HStack(spacing: 8) {
            if mode != .people {
                Menu {
                    ForEach(focuses, id: \.self) { focus in
                        Button(focus.rawValue) { preset = focus; feature = nil }
                    }
                    Divider()
                    Button("My pins") { preset = nil; feature = nil }
                    Button("Edit pins…") { edit = true }
                } label: {
                    Label(focuses.first { $0.pins(dictation: takes) == pins }?.rawValue ?? "My pins", systemImage: "slider.horizontal.3")
                }.menuStyle(.borderlessButton).fixedSize()
                Button { edit = true } label: {
                    Image(systemName: "pin").frame(width: 22, height: 22)
                }.help("Edit pins").accessibilityLabel("Edit pins")
                    .popover(isPresented: $edit) {
                        VibePinEditor(pins: pins, options: metrics, dictation: takes, save: save)
                    }
            }
            Spacer(minLength: 0)
            Button { offset += 1; clearRange() } label: { Image(systemName: "chevron.left").frame(width: 18, height: 20) }
                .disabled(!(trends.days[source]?.keys.contains(where: { $0 < series.range.lowerBound }) ?? false))
                .accessibilityLabel("Previous period")
            Button { offset = 0; clearRange() } label: {
                Text(series.range.vibeLabel + (offset > 0 ? " " + series.range.lowerBound.formatted(.dateTime.year()) : ""))
                    .lineLimit(1).minimumScaleFactor(0.75)
            }.help("Return to the latest period")
            Button { offset = max(0, offset - 1); clearRange() } label: { Image(systemName: "chevron.right").frame(width: 18, height: 20) }
                .disabled(offset == 0).accessibilityLabel("Next period")
            Picker("Period", selection: $span) {
                ForEach(VibeStats.Span.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.labelsHidden().pickerStyle(.segmented).fixedSize().controlSize(.small)
        }.font(.callout)
    }

    private func empty(_ message: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: "waveform").font(.title2).foregroundStyle(.secondary)
            Text(message).font(.headline)
            Text("Try a wider date range or another speaker. Only retained speech appears here.")
                .foregroundStyle(.secondary).font(.callout)
            if offset > 0 { Button("Latest period") { offset = 0; clearRange() }.foregroundStyle(Palette.accent) }
        }.frame(maxWidth: .infinity).padding(.vertical, 40)
    }

    private func headline(_ series: VibeStats.Series) -> (String, String) {
        let s = series.total
        let name = active.title(takes)
        let noun = takes ? "dictations" : "conversations"
        guard let change = series.change(active) else {
            let count = s.records
            let title = count == 1 ? "One saved " + (takes ? "dictation." : "conversation.") :
                "\(count) saved \(noun)."
            return (title, active.evidence(s, dictation: takes))
        }
        if active == .speakingTime, let share = series.change(.airtime), change != 0, share != 0 {
            let action = owner == "You" ? "You spoke" : "\(owner) spoke"
            let detail = "\(action) \(AmbientFormat.preciseDuration(Double(abs(change)))) \(change > 0 ? "more" : "less"). Airtime moved from \(Metric.airtime.formatted(series.baseline)) to \(Metric.airtime.formatted(s))."
            return (change > 0 ? (share < 0 ? "More time, a smaller share." : "More time, a larger share.") :
                        (share < 0 ? "Less time, a smaller share." : "Less time, a larger share."), detail)
        }
        let title = change == 0 ? "\(name) held steady." : "\(name) \(change > 0 ? "increased" : "decreased")."
        return (title, "\(active.formatted(series.baseline)) → \(active.formatted(s)) across \(s.records) \(noun). \(active.evidence(s, dictation: takes))")
    }

    private func brief(_ series: VibeStats.Series) -> some View {
        let text = headline(series)
        let s = series.total
        let color = active.tint(scheme)
        return VStack(alignment: .leading, spacing: 13) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(text.0).font(.system(size: 26, weight: .medium, design: .serif).italic())
                        .fixedSize(horizontal: false, vertical: true)
                    Text(text.1).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                VStack(alignment: .trailing, spacing: 3) {
                    Text(active.formatted(s)).font(.system(size: 38, weight: .light)).monospacedDigit()
                        .lineLimit(1).minimumScaleFactor(0.65)
                    Menu {
                        ForEach(metrics, id: \.self) { m in Button(m.title(takes)) { feature = m } }
                    } label: { Text(active.title(takes)) }
                        .menuStyle(.borderlessButton).fixedSize()
                }.frame(minWidth: 136, alignment: .trailing)
                Rectangle().fill(color).frame(width: 2, height: 58)
            }
            if active == .chill, s.moods.total > 0 {
                HStack(spacing: 12) {
                    ForEach(VibePalette.moodOrder, id: \.self) { mood in
                        Text("\(mood.label) \(s.moods.count(for: mood))").foregroundStyle(VibePalette.mood(mood, scheme))
                    }
                }.font(.caption.weight(.medium))
            }
            Divider()
            HStack {
                Text(span.scale + " " + active.title(takes).lowercased()).font(.callout.weight(.semibold))
                Spacer()
                if series.change(active) != nil {
                    Image(systemName: "square.fill").foregroundStyle(color)
                    Text(series.range.vibeLabel)
                    Toggle(series.prior.vibeLabel, isOn: $previous).toggleStyle(.checkbox).controlSize(.small)
                        .help("Compare with the preceding period")
                }
            }.font(.caption)
            VibePlot(metric: active, series: series, span: span,
                     showPrevious: previous && series.change(active) != nil,
                     large: true, choose: inspect)
                .id(span)
            HStack {
                Text(takes ? "\(s.records) takes · \(s.words) words" : "\(s.records) conversations · \(s.turns) turns")
                Spacer()
                Button(takes ? "View takes  ›" : "View conversations  ›") { mode = .rhythm; clearRange() }
                    .foregroundStyle(color)
            }.font(.callout).foregroundStyle(.secondary)
            Divider()
            HStack {
                Text("Pinned").font(.callout.weight(.semibold))
                Spacer()
                if !pins.contains(active) {
                    Button("Pin " + active.title(takes)) {
                        save(Array(([active] + pins).prefix(3)))
                    }.foregroundStyle(color)
                }
                Button("Edit pins") { edit = true }.foregroundStyle(.secondary)
            }.font(.callout)
            ForEach(pins.filter { $0 != active }, id: \.self) { m in
                Button { feature = m } label: {
                    HStack {
                        Image(systemName: m.symbol).foregroundStyle(m.tint(scheme)).frame(width: 18)
                        Text(m.title(takes)).frame(width: 108, alignment: .leading)
                        VibePlot(metric: m, series: series, span: span, compact: true)
                            .allowsHitTesting(false).accessibilityHidden(true)
                        Text(m.formatted(s)).fontWeight(.semibold).frame(width: 90, alignment: .trailing)
                        Text(m.delta(series.change(m))).foregroundStyle(.secondary).frame(width: 76, alignment: .trailing)
                        Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary)
                    }.contentShape(Rectangle()).monospacedDigit()
                }
            }
            if series.change(active) == nil {
                Text("Changes need three \(takes ? "takes" : "conversations") per period and enough evidence for the selected stat. A dash means insufficient data.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if active == .airtime {
                Text("The tick marks an equal split among the voices in each conversation, weighted by speech time.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if !takes { groups(series) }
        }
    }

    private func groups(_ series: VibeStats.Series) -> some View {
        let sizes = [0...0, 1...1, 2...2, 3...4, 5...Int.max]
        let titles = ["Untimed", "Solo", "1∶1", "3–4 voices", "5+ voices"]
        return VStack {
            Divider()
            DisclosureGroup("By group size", isExpanded: $breakdown) {
                ForEach(sizes.indices.filter { $0 != 0 || (series.records + series.priorRecords).contains { $0.voices == 0 } }, id: \.self) { i in
                    let calls = series.records.filter { sizes[i].contains($0.voices) }
                    let prior = series.priorRecords.filter { sizes[i].contains($0.voices) }.count
                    let summary = Sample.sum(calls.compactMap { $0.samples[source] })
                    HStack {
                        Text(titles[i])
                        Spacer()
                        Text("\(prior) prior").foregroundStyle(.secondary)
                        Text("\(calls.count) calls").frame(width: 70, alignment: .trailing)
                        Text(Metric.speakingTime.formatted(summary)).frame(width: 90, alignment: .trailing)
                        Text(Metric.airtime.formatted(summary)).frame(width: 60, alignment: .trailing)
                    }.monospacedDigit().foregroundStyle(.secondary).padding(.vertical, 3)
                }
            }.font(.callout)
        }
    }

    private func inspect(_ start: Int, _ end: Int) {
        selection = min(start, end)...max(start, end)
        mode = .rhythm
        page = 0
    }

    private func rhythm(_ series: VibeStats.Series) -> some View {
        let lanes = Array(([active] + pins.filter { $0 != active }).prefix(3))
        let chosen = selection.flatMap { $0.upperBound < series.current.count ? $0 : nil }
        let range = chosen.map { series.current[$0.lowerBound].id..<series.current[$0.upperBound].range.upperBound } ?? series.range
        let rows = series.records.filter { range.contains($0.date) }
        let total = Sample.sum(rows.compactMap { $0.samples[source] })
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(range.vibeLabel).font(.system(size: 21, design: .serif).italic())
                Spacer()
                if chosen != nil {
                    Button("Clear dates") {
                        clearRange()
                        if !pins.contains(active) { feature = nil }
                    }.keyboardShortcut(.cancelAction).foregroundStyle(Palette.accent)
                } else {
                    Text("Drag or use Shift and the arrow keys to select dates.").font(.caption).foregroundStyle(.secondary)
                }
            }
            ForEach(lanes, id: \.self) { metric in
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(metric.title(takes)).font(.callout).foregroundStyle(.secondary)
                        Text(metric.formatted(total)).font(.title3.weight(.medium)).monospacedDigit()
                            .foregroundStyle(metric.tint(scheme))
                    }.frame(width: 120, alignment: .leading)
                    VibePlot(metric: metric, series: series, span: span, showDates: metric == lanes.last,
                             selection: chosen, choose: inspect)
                }
            }
            Divider()
            records(rows)
        }
    }

    private func people(_ series: VibeStats.Series) -> some View {
        let others = ids.filter { $0 != "__you__" }
        let id = peer ?? others.first { !series.shared(with: $0, group: .all).isEmpty } ?? others.first ?? ""
        let name = trends.names[id] ?? "Speaker"
        let shared = series.shared(with: id, group: .all)
        let rows = shared.filter { filter.matches($0.voices) }
        let mine = Sample.sum(rows.compactMap { $0.samples[.conversations("__you__")] })
        let theirs = Sample.sum(rows.compactMap { $0.samples[.conversations(id)] })
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("You and").font(.system(size: 21, design: .serif).italic())
                Menu {
                    ForEach(others, id: \.self) { key in
                        Button(trends.names[key] ?? key) { peer = key; filter = .all; page = 0 }
                    }
                } label: { Text(name).lineLimit(1) }.menuStyle(.borderlessButton).frame(maxWidth: 160)
                Spacer()
                Picker("Group size", selection: $filter) {
                    ForEach(VibeStats.Group.allCases, id: \.self) { group in
                        Text(group.rawValue + " · \(shared.filter { group.matches($0.voices) }.count)").tag(group)
                    }
                }.labelsHidden().pickerStyle(.segmented).fixedSize().controlSize(.small)
                    .onChange(of: filter) { _, _ in page = 0 }
            }
            if rows.isEmpty {
                empty("No shared conversations in this selection.")
            } else {
                Text("Only conversations where both spoke, with at least 15 seconds of speech in total.")
                    .font(.callout).foregroundStyle(.secondary)
                split(mine, theirs, name: name)
                Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 7) {
                    GridRow {
                        Text("Shared calls · \(rows.count)").foregroundStyle(.secondary)
                        Text("You").gridColumnAlignment(.trailing)
                        Text(name).lineLimit(1).gridColumnAlignment(.trailing)
                    }.font(.callout.weight(.medium))
                    ForEach([Metric.speakingTime, .airtime, .pace, .length, .questions, .chill], id: \.self) { m in
                        let show = m == .speakingTime || (mine.enough(m) && theirs.enough(m))
                        GridRow {
                            Label(m.title(false), systemImage: m.symbol).frame(maxWidth: .infinity, alignment: .leading)
                            Text(show ? m.formatted(mine) : "—")
                            Text(show ? m.formatted(theirs) : "—")
                        }.monospacedDigit()
                    }
                }
                Text("A dash means fewer than three shared calls or too few samples for that measure. Quiet voices still count.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Button("View \(name)’s full trends  ›") {
                speaker = id; dictation = false; mode = .brief; reset()
            }.foregroundStyle(Palette.accent)
            if !rows.isEmpty {
                Divider()
                records(rows, comparing: id)
            }
        }
    }

    private func split(_ mine: Sample, _ theirs: Sample, name: String) -> some View {
        let other = max(0, mine.totalSeconds - mine.seconds - theirs.seconds)
        let a = Metric.speakingTime.tint(scheme)
        let b = Metric.questions.tint(scheme)
        return VStack(spacing: 6) {
            GeometryReader { geo in
                let unit = geo.size.width / max(1, mine.totalSeconds)
                HStack(spacing: 0) {
                    a.frame(width: unit * mine.seconds)
                    b.frame(width: unit * theirs.seconds)
                    Color.secondary.opacity(0.35)
                }.clipShape(Capsule())
            }.frame(height: 10).accessibilityHidden(true)
            HStack {
                Text("You · \(Metric.speakingTime.formatted(mine))").foregroundStyle(a)
                Spacer()
                Text("\(name) · \(Metric.speakingTime.formatted(theirs))").lineLimit(1).foregroundStyle(b)
                if other > 0.01 {
                    Spacer()
                    Text("Others · \(AmbientFormat.preciseDuration(other))").foregroundStyle(.secondary)
                }
            }.font(.callout.weight(.medium))
        }
    }

    private func records(_ rows: [Record], comparing id: String? = nil) -> some View {
        let last = max(0, (rows.count - 1) / 10)
        let index = min(last, page)
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text((takes ? "Dictations" : "Conversations") + " · \(rows.count)").fontWeight(.medium)
                Spacer()
                if last > 0 {
                    Button { page = index - 1 } label: { Image(systemName: "chevron.left") }
                        .disabled(index == 0).accessibilityLabel("Previous page")
                    Text("\(index + 1) / \(last + 1)").foregroundStyle(.secondary).monospacedDigit()
                    Button { page = index + 1 } label: { Image(systemName: "chevron.right") }
                        .disabled(index == last).accessibilityLabel("Next page")
                }
            }
            if rows.isEmpty { Text("No saved samples on these dates.").foregroundStyle(.secondary) }
            ForEach(rows.dropFirst(index * 10).prefix(10)) { row in
                let sample = row.samples[source] ?? .init()
                Button { open(row) } label: {
                    HStack {
                        Text(row.date.formatted(.dateTime.month(.abbreviated).day().hour().minute()))
                            .foregroundStyle(.secondary).frame(width: 128, alignment: .leading)
                        Text(takes ? "\(sample.words) words" : row.title).lineLimit(1)
                        Spacer()
                        if let id {
                            Text(Metric.speakingTime.formatted(sample) + " / " + Metric.speakingTime.formatted(row.samples[.conversations(id)] ?? .init()))
                        } else if takes {
                            Text(Metric.pace.formatted(sample))
                        } else {
                            Text(row.voices == 0 ? "Untimed" : "\(row.voices) " + (row.voices == 1 ? "voice" : "voices")).foregroundStyle(.secondary)
                            Text(Metric.speakingTime.formatted(sample)).frame(minWidth: 64, alignment: .trailing)
                        }
                        if !takes { Image(systemName: "chevron.right").foregroundStyle(.secondary).font(.caption) }
                    }.monospacedDigit().contentShape(Rectangle()).padding(.vertical, 3)
                }.disabled(takes)
            }
        }.font(.callout)
    }
}

struct VibePinEditor: View {
    typealias Metric = VibeStats.Metric
    @Environment(\.dismiss) private var dismiss
    @State var pins: [Metric]
    let options: [Metric]
    let dictation: Bool
    let save: ([Metric]) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(dictation ? "Dictation pins" : "Conversation pins").font(.headline)
            Text("Choose up to three. The first leads your Brief.").foregroundStyle(.secondary).font(.callout)
            ForEach(pins, id: \.self) { m in
                let i = pins.firstIndex(of: m) ?? 0
                HStack {
                    Label(m.title(dictation), systemImage: m.symbol)
                    Spacer()
                    Button { pins.swapAt(i, i - 1) } label: { Image(systemName: "chevron.up") }
                        .disabled(i == 0).accessibilityLabel("Move \(m.title(dictation)) up")
                    Button { pins.swapAt(i, i + 1) } label: { Image(systemName: "chevron.down") }
                        .disabled(i + 1 >= pins.count).accessibilityLabel("Move \(m.title(dictation)) down")
                    Button { pins.removeAll { $0 == m } } label: { Image(systemName: "minus.circle") }
                        .disabled(pins.count <= 1).accessibilityLabel("Unpin \(m.title(dictation))")
                }
            }
            Divider()
            ForEach(options.filter { !pins.contains($0) }, id: \.self) { m in
                Button { pins.append(m) } label: { Label(m.title(dictation), systemImage: "plus.circle") }
                    .disabled(pins.count >= 3)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") { save(pins); dismiss() }.keyboardShortcut(.defaultAction)
            }.buttonStyle(.bordered)
        }.padding(18).frame(width: 320)
    }
}
