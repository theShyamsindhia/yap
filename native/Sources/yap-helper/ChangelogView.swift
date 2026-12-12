import SwiftUI

/// The packaged markdown is the same changelog maintained at the repository root.
struct ChangelogEntry: Identifiable, Sendable {
    let version: String
    let date: String?
    let lines: [String]
    var id: String { version }

    static func parse(_ markdown: String) -> [Self] {
        var entries: [Self] = []
        var version: String?
        var date: String?
        var lines: [String] = []
        func finish() {
            if let version, !lines.isEmpty {
                entries.append(Self(version: version, date: date, lines: lines))
            }
        }
        for line in markdown.split(whereSeparator: \.isNewline) {
            if line.hasPrefix("## ") {
                finish()
                let parts = line.dropFirst(3).components(separatedBy: " · ")
                version = SemVer(parts[0])?.description
                date = parts.dropFirst().first
                lines = []
            } else if version != nil, !line.trimmingCharacters(in: .whitespaces).isEmpty {
                lines.append(String(line))
            }
        }
        finish()
        return entries
    }

    static func bundled() -> [Self] {
        guard let url = Bundle.main.url(forResource: "CHANGELOG", withExtension: "md"),
              let source = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return parse(source)
    }

    func matches(_ query: String) -> Bool {
        query.isEmpty || "v\(version)".localizedStandardContains(query)
            || lines.contains { $0.localizedStandardContains(query) }
    }
}

struct ChangelogView: View {
    let installedVersion: String
    @State private var entries: [ChangelogEntry]?
    @State private var search = ""

    init(installedVersion: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
         entries: [ChangelogEntry]? = nil) {
        self.installedVersion = installedVersion
        _entries = State(initialValue: entries)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search versions and changes", text: $search)
                    .textFieldStyle(.plain)
                if !search.isEmpty {
                    Button { search = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            Divider()
            if let entries {
                let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
                let results = entries.filter { $0.matches(query) }
                if entries.isEmpty {
                    ContentUnavailableView("Changelog unavailable", systemImage: "doc.text",
                                           description: Text("You can still read release notes on GitHub."))
                } else if results.isEmpty {
                    ContentUnavailableView.search(text: query)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(results) { entry in
                                if entry.id != results.first?.id { Divider() }
                                release(entry)
                            }
                        }
                        .padding(.horizontal, 20)
                    }
                    .id(query)
                }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            HStack {
                Link(destination: Updater.releasesPageURL) {
                    Label("All releases on GitHub", systemImage: "arrow.up.right")
                }
                Spacer()
            }
            .font(.callout)
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .frame(minWidth: 360, idealWidth: 540, minHeight: 300, idealHeight: 560)
        .task {
            if entries == nil { entries = await PageLoading.run { ChangelogEntry.bundled() } }
        }
    }

    private func release(_ entry: ChangelogEntry) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                Text("Yap \(entry.version)").font(.title3.weight(.semibold))
                if entry.version == installedVersion {
                    Text("Installed").font(.caption.weight(.medium))
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(.quaternary, in: Capsule())
                }
                Spacer()
                if let date = entry.date { Text(date).font(.callout).foregroundStyle(.secondary) }
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            ForEach(entry.lines.indices, id: \.self) { index in
                let line = entry.lines[index]
                let content = line.trimmingCharacters(in: .whitespaces)
                let bullet = content.hasPrefix("- ")
                let text = bullet ? String(content.dropFirst(2)) : content
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if bullet { Text("•").foregroundStyle(.secondary).accessibilityHidden(true) }
                    Text((try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnly))) ?? AttributedString(text))
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                .padding(.leading, line.hasPrefix("  ") ? 16 : 0)
            }
        }
        .padding(.vertical, 18)
    }
}
