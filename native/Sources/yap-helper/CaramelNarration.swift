import Foundation
import SwiftUI

/// The voice and style travel separately from the words. Only the planner
/// can insert Caramel's special pause tokens into the text.
enum CaramelNarration {
    struct Phrase: Codable, Equatable {
        enum Tone: String, Codable { case normal, conversational, casual, plain }
        let text: String
        let tone: Tone
        let voice: String
    }

    static func plan(_ input: String, voice: String, automatic: Bool) -> [Phrase] {
        let text = input.replacingOccurrences(of: #"(?i)<p:\s*\d+>"#, with: " ", options: .regularExpression)
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !text.isEmpty else { return [] }
        var phrases: [Phrase] = []
        var group: [String] = []
        var count = 0

        func flush() {
            guard !group.isEmpty else { return }
            var spoken = group.joined(separator: " ")
            var tone = Phrase.Tone.normal
            if automatic {
                // Keep questions matter-of-fact and let punctuation handle most
                // transitions. Caramel's emotional presets tend to drag out a read.
                if spoken.range(of: #"(?i)\b(warning|danger|failed|urgent|caution|error|cannot|couldn['’]t)\b"#,
                                options: .regularExpression) != nil || count <= 5 {
                    tone = .plain
                } else {
                    tone = spoken.hasSuffix("?") ? .conversational : .casual
                }
                if group.count > 1, let last = group.last,
                   last.range(of: #"(?i)^(instead|however|finally)\b"#, options: .regularExpression) != nil {
                    spoken = group.dropLast().joined(separator: " ") + " <p:200> " + last
                }
            }
            phrases.append(Phrase(text: spoken, tone: tone, voice: voice))
            group.removeAll(keepingCapacity: true)
            count = 0
        }

        // Keep short sentences together. Prefer clause breaks on long prose.
        text.enumerateSubstrings(in: text.startIndex..., options: .bySentences) { part, _, _, _ in
            guard let part else { return }
            var words = part.split(whereSeparator: \.isWhitespace)[...]
            while !words.isEmpty {
                if count + words.count > 24 || group.count == 3 { flush() }
                var length = min(words.count, 24)
                if words.count > 24, let i = words.prefix(24).lastIndex(where: { ",;:—".contains($0.last ?? " ") }),
                   words.distance(from: words.startIndex, to: i) >= 7 {
                    length = words.distance(from: words.startIndex, to: i) + 1
                }
                group.append(words.prefix(length).joined(separator: " "))
                count += length
                words = words.dropFirst(length)
                if !words.isEmpty { flush() }
            }
        }
        flush()
        return phrases
    }

    static let root = Paths.support.appendingPathComponent("Caramel-2", isDirectory: true)
    static var python: URL { root.appendingPathComponent(".venv/bin/python") }
    static func resource(_ name: String) -> URL? {
        if let file = Bundle.main.url(forResource: name, withExtension: nil) { return file }
        #if DEBUG
        let scripts = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("scripts")
        let path = scripts.appendingPathComponent(name)
        if FileManager.default.isReadableFile(atPath: path.path) { return path }
        #endif
        return nil
    }

    static var installed: Bool {
        let fm = FileManager.default
        let revision = try? String(contentsOf: root.appendingPathComponent("ready"), encoding: .utf8)
        return revision == "c9d3330b16626cbbf49339387c67386326aed792" &&
            fm.isExecutableFile(atPath: python.path) &&
            ["caramel.py", "model.safetensors", "voices.safetensors", "vocoder.safetensors", "config.json", "tokenizer.json"]
                .allSatisfy { fm.isReadableFile(atPath: root.appendingPathComponent($0).path) }
    }

    static func worker() throws -> LylaVoice {
        guard installed, let bridge = resource("caramel-voice.py") else { throw SpeakError.caramelUnavailable }
        return LylaVoice(caramelPython: python.path, bridge: bridge.path, directory: root.path)
    }

    static func requests(_ text: String, voice: SpeakOptions) throws -> [String] {
        let phrases = plan(text, voice: voice.resolvedSpeaker ?? "female", automatic: voice.automaticDelivery)
        guard !phrases.isEmpty else { throw SpeakError.emptyText }
        let encoder = JSONEncoder()
        return try phrases.map { phrase in
            // Refuse oversized unbroken identifiers before scheduling any audio.
            guard phrase.text.utf8.count <= 1024 else { throw SpeakError.caramelUnavailable }
            return String(decoding: try encoder.encode(phrase), as: UTF8.self)
        }
    }
}

@MainActor
final class CaramelInstaller: ObservableObject {
    static let shared = CaramelInstaller()
    @Published private(set) var busy = false
    @Published private(set) var failed = false
    @Published private(set) var ready = CaramelNarration.installed
    static var uv: String? {
        ["/opt/homebrew/bin/uv", "/usr/local/bin/uv", Paths.home.appendingPathComponent(".local/bin/uv").path]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    func install() {
        guard !busy, let uv = Self.uv, let script = CaramelNarration.resource("install-caramel.sh"),
              let bridge = CaramelNarration.resource("caramel-voice.py") else { failed = true; return }
        busy = true
        failed = false
        Task {
            let success = await Task.detached(priority: .utility) {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/bin/sh")
                process.arguments = [script.path, CaramelNarration.root.path, uv, bridge.path]
                process.standardInput = FileHandle.nullDevice
                process.standardOutput = FileHandle.nullDevice
                process.standardError = FileHandle.nullDevice
                do { try process.run() } catch { return false }
                process.waitUntilExit()
                return process.terminationStatus == 0 && CaramelNarration.installed
            }.value
            ready = success
            failed = !success
            busy = false
        }
    }
}

struct CaramelVoiceRow: View {
    @ObservedObject private var installer = CaramelInstaller.shared
    var body: some View {
        LabeledContent {
            if installer.busy {
                ProgressView().controlSize(.small)
            } else if installer.ready {
                Label("Installed", systemImage: "checkmark.circle")
            } else if CaramelInstaller.uv == nil {
                Link("Get uv", destination: URL(string: "https://docs.astral.sh/uv/getting-started/installation/")!)
            } else {
                Button(installer.failed ? "Retry" : "Download") { installer.install() }
            }
        } label: {
            Text("Caramel-2 by Cloudy")
            if installer.busy {
                Text("Installing the local runtime and verifying the model…")
            } else if installer.failed {
                Text("Installation failed. Check your connection and free space, then retry.")
            } else if installer.ready {
                Text("Runs offline. The voice may take a few seconds to start after being idle.")
            } else {
                Text("Requires uv and about 4 GB free. Downloads a private Python environment and 2.4 GB of voice files. Yap uses Phonon until ready.")
            }
        }
    }
}
