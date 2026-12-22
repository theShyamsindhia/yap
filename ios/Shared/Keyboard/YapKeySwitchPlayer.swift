import AudioToolbox
import Foundation
import YapCore

/// Plays the strokes `YapKeySwitchAudioEngine` makes.
///
/// As system sounds: they start at once, mix with whatever is playing, take no audio session
/// and are silent with the ringer off, as the system's own key click is. And they need no audio
/// framework beyond this one, which the keyboard may not link: it never opens the microphone.
///
/// A system sound is a file, so each kind of stroke is written once to the keyboard's own
/// temporary folder and kept by its ID. Nothing here runs on the main thread but the asking.
final class YapKeySwitchPlayer: @unchecked Sendable {
    /// One stroke as the deck asks for it.
    struct Stroke: Hashable, Sendable {
        var zone: YapKeyZone
        var stroke: YapKeyStroke
        /// Fifths of the way across the deck, -2 to 2. Nobody hears finer.
        var pan: Int
        /// Quarters of full level, 1 to 4.
        var level: Int
        /// Twelfths of an octave over the zone's own pitch.
        var pitch: Int = 0
        /// No two presses of a key sound quite alike: which of a few it is.
        var take: Int

        init(zone: YapKeyZone, stroke: YapKeyStroke, x: Double = 0, level: Double = 1, pitchFactor: Double = 1, take: Int = 0) {
            self.zone = zone
            self.stroke = stroke
            pan = Int((min(max(x, -1), 1) * 2).rounded())
            self.level = min(max(Int((level * 4).rounded(.up)), 1), 4)
            pitch = Int((12 * log2(min(max(pitchFactor, 0.5), 2))).rounded())
            self.take = take
        }
    }

    static let takes = 3
    /// Files and IDs kept. A stroke is some 10 KB.
    private static let capacity = 72

    private let queue = DispatchQueue(label: "app.yap.keyboard.switch", qos: .userInteractive)
    private let engine = YapKeySwitchAudioEngine()
    // Everything from here on belongs to the queue.
    private var pack = YapSoundPack.default
    private var config = YapKeySwitchVoiceConfig.default
    private var sounds: [Stroke: SystemSoundID] = [:]
    private var files: [Stroke: URL] = [:]
    private var order: [Stroke] = []
    private var folder: URL?

    deinit {
        for sound in sounds.values { AudioServicesDisposeSystemSoundID(sound) }
        if let folder { try? FileManager.default.removeItem(at: folder) }
    }

    /// The pack and the mix to play from now on, with the commonest strokes made ahead of the
    /// first key. Asked again with the same it does nothing.
    func prepare(pack: YapSoundPack, config: YapKeySwitchVoiceConfig) {
        queue.async { [self] in
            guard pack != self.pack || config != self.config || sounds.isEmpty else { return }
            drop()
            self.pack = pack
            self.config = config
            guard config.isEnabled else { return }
            engine.prepare(pack: pack, config: config)
            for zone in [YapKeyZone.alphas, .space, .delete] {
                _ = sound(for: Stroke(zone: zone, stroke: .down))
            }
        }
    }

    func play(_ stroke: Stroke) {
        queue.async { [self] in
            guard config.isEnabled, let sound = sound(for: stroke) else { return }
            AudioServicesPlaySystemSound(sound)
        }
    }

    /// Memory is short, or the keyboard is going away.
    func release() {
        queue.async { [self] in
            drop()
            engine.purge()
        }
    }

    private func drop() {
        for sound in sounds.values { AudioServicesDisposeSystemSoundID(sound) }
        sounds = [:]
        files = [:]
        order = []
        if let folder { try? FileManager.default.removeItem(at: folder) }
        folder = nil
    }

    private func sound(for stroke: Stroke) -> SystemSoundID? {
        if let known = sounds[stroke] { return known }
        guard let made = engine.sound(
            zone: stroke.zone, stroke: stroke.stroke, pack: pack, config: config, x: Double(stroke.pan) / 2,
            level: Double(stroke.level) / 4, pitchFactor: pow(2, Double(stroke.pitch) / 12)
        ), let folder = soundFolder() else { return nil }
        let file = folder.appendingPathComponent(UUID().uuidString + ".wav")
        guard (try? Self.wav(made).write(to: file)) != nil else { return nil }
        var id: SystemSoundID = 0
        guard AudioServicesCreateSystemSoundID(file as CFURL, &id) == kAudioServicesNoError else {
            try? FileManager.default.removeItem(at: file)
            return nil
        }
        // Not subject to "Play User Interface Sounds" twice over: the ringer switch is enough.
        if order.count >= Self.capacity {
            let oldest = order.removeFirst()
            if let sound = sounds.removeValue(forKey: oldest) { AudioServicesDisposeSystemSoundID(sound) }
            if let oldFile = files.removeValue(forKey: oldest) { try? FileManager.default.removeItem(at: oldFile) }
        }
        sounds[stroke] = id
        files[stroke] = file
        order.append(stroke)
        return id
    }

    private func soundFolder() -> URL? {
        if let folder { return folder }
        let made = FileManager.default.temporaryDirectory
            .appendingPathComponent("yap-switch-\(UUID().uuidString)", isDirectory: true)
        guard (try? FileManager.default.createDirectory(at: made, withIntermediateDirectories: true)) != nil else { return nil }
        folder = made
        return made
    }

    /// 16-bit stereo PCM in a WAV container.
    static func wav(_ sound: YapKeySwitchSound) -> Data {
        var data = Data(capacity: 44 + sound.left.count * 4)
        func append<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        let frames = min(sound.left.count, sound.right.count)
        let rate = UInt32(YapKeySwitchSound.sampleRate), payload = UInt32(frames * 4)
        data.append(contentsOf: Array("RIFF".utf8))
        append(36 + payload)
        data.append(contentsOf: Array("WAVEfmt ".utf8))
        append(UInt32(16))
        append(UInt16(1))  // PCM
        append(UInt16(2))  // stereo
        append(rate)
        append(rate * 4)  // bytes per second
        append(UInt16(4))  // bytes per frame
        append(UInt16(16))  // bits per sample
        data.append(contentsOf: Array("data".utf8))
        append(payload)
        for frame in 0..<frames {
            for sample in [sound.left[frame], sound.right[frame]] {
                append(Int16(max(-1, min(1, sample)) * Float(Int16.max)))
            }
        }
        return data
    }
}
