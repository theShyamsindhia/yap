import Foundation

// What a voice sounds like, measured with no model: how high it is, and the shape of its
// spectrum averaged over everything voiced in one utterance. It is what tells the speakers
// of a meeting apart on an iPhone that does not have the Speaker Separation pack.
//
// It is arithmetic on 16 kHz samples and nothing else. It needs no download, loads
// nothing, and what it returns is twenty numbers from which no word can be recovered.
//
// How far it goes: a low voice and a high one, or two voices with clearly different
// timbre, come out as two speakers. Two people who sound alike come out as one. The
// speaker model does better, and is used instead whenever it is on this iPhone.

public enum YapVoiceFingerprint {
    public static let sampleRate = 16_000.0
    /// 40 ms: two periods of the lowest voice it looks for.
    static let frameLength = 640
    static let fftLength = 1024
    static let melBands = 26
    static let cepstra = 12
    /// No more frames than this are measured, however long the utterance: the hop
    /// between them grows instead, so a long sentence costs what a short one does.
    static let maxFrames = 300
    static let minPitch = 70.0
    static let maxPitch = 420.0
    /// Fewer voiced frames than this is not enough to say anything about a voice.
    static let minVoicedFrames = 10

    /// One value per dimension: how far that measurement moves between two sentences of
    /// the same voice. Each dimension is divided by it, so a distance of 1 means "as far
    /// apart as one voice is from itself".
    ///
    /// Measured over nine of macOS's built-in voices, each reading the same seven
    /// sentences, then widened by half: a person across a table varies more than a
    /// synthesized voice does. Over those voices the pitch moved 0.05 of an octave within
    /// a voice and 0.59 between voices, and each cepstral coefficient three to six times
    /// as far between voices as within. It has not been measured on recordings of people.
    ///
    /// The pitch says more than any one cepstral coefficient, so it is counted
    /// `pitchWeight` times.
    static let pitchScale = 0.085
    static let pitchWeight = 4
    static let pitchSpreadScale = 0.15
    static let cepstralScales: [Double] = [
        6.5, 4.6, 3.4, 1.9, 1.7, 1.35, 1.5, 1.8, 1.8, 1.5, 1.25, 0.9,
    ]

    public static var dimensions: Int { pitchWeight + 1 + cepstra }

    /// What was measured, before it is scaled.
    public struct Measurement: Equatable, Sendable {
        /// The median pitch of the voiced frames, in Hz.
        public var pitch: Double
        /// How far the pitch ranges, in octaves (the middle half of it).
        public var pitchSpread: Double
        /// The average of cepstral coefficients 1 to 12 over the voiced frames.
        public var cepstrum: [Double]
        public var voicedSeconds: Double
    }

    /// The voiceprint of one utterance, or `nil` when there is too little voiced sound in
    /// it to measure: a cough, a whisper, a word.
    public static func voiceprint(samples: [Float], sampleRate: Double = sampleRate) -> YapVoiceprint? {
        guard let measured = measure(samples: samples, sampleRate: sampleRate) else { return nil }
        return YapVoiceprint(engine: .acoustic, vector: vector(measured), speechSeconds: measured.voicedSeconds)
    }

    /// A voiceprint as one of a few made-up voices would give, a little different on
    /// every take: for the Simulator's scripted meeting, which has no microphone, and
    /// for tests. Voice 0 is high, voice 1 low, and so on round six.
    public static func scripted(voice: Int, take: Int, speechSeconds: Double = 3) -> YapVoiceprint {
        let pitches: [Double] = [208, 112, 164, 96, 236, 138]
        let index = ((voice % pitches.count) + pitches.count) % pitches.count
        var random = YapCoverRandom(seed: YapSpeakerPalette.hash("voice-\(index)"))
        let timbre = (0..<cepstra).map { cepstralScales[$0] * random.range(-4, 4) }
        var wobble = YapCoverRandom(seed: YapSpeakerPalette.hash("voice-\(index)-take-\(take)"))
        let measured = Measurement(
            pitch: pitches[index] * pow(2, wobble.range(-0.04, 0.04)),
            pitchSpread: 0.2 + wobble.range(-0.04, 0.04),
            cepstrum: timbre.enumerated().map { $0.element + cepstralScales[$0.offset] * wobble.range(-0.45, 0.45) },
            voicedSeconds: speechSeconds
        )
        return YapVoiceprint(engine: .acoustic, vector: vector(measured), speechSeconds: speechSeconds)
    }

    static func vector(_ measured: Measurement) -> [Float] {
        var vector: [Float] = []
        vector.reserveCapacity(dimensions)
        let pitch = Float(log2(measured.pitch) / pitchScale)
        for _ in 0..<pitchWeight { vector.append(pitch) }
        vector.append(Float(measured.pitchSpread / pitchSpreadScale))
        for (index, value) in measured.cepstrum.enumerated() {
            vector.append(Float(value / cepstralScales[index]))
        }
        return vector
    }

    public static func measure(samples: [Float], sampleRate: Double = sampleRate) -> Measurement? {
        // Only what the microphone path hands over: 16 kHz. Anything else is not guessed at.
        guard abs(sampleRate - Self.sampleRate) < 1, samples.count >= frameLength * 4 else { return nil }
        let hop = max(160, (samples.count - frameLength) / maxFrames)
        let frameCount = (samples.count - frameLength) / hop + 1
        guard frameCount >= minVoicedFrames else { return nil }

        // How loud each frame is, to leave the quiet between words out.
        var levels = [Float](repeating: 0, count: frameCount)
        samples.withUnsafeBufferPointer { buffer in
            for frame in 0..<frameCount {
                var sum: Float = 0
                let start = frame * hop
                for index in start..<(start + frameLength) { sum += buffer[index] * buffer[index] }
                levels[frame] = (sum / Float(frameLength)).squareRoot()
            }
        }
        let sorted = levels.sorted()
        let loud = sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.9))]
        let gate = max(0.003, loud * 0.2)

        let tables = Tables.shared
        var real = [Float](repeating: 0, count: fftLength)
        var imaginary = [Float](repeating: 0, count: fftLength)
        var power = [Float](repeating: 0, count: fftLength)
        var pitches: [Double] = []
        var cepstrum = [Double](repeating: 0, count: cepstra)
        var melEnergies = [Double](repeating: 0, count: melBands)
        var correlation = [Float](repeating: 0, count: fftLength)
        var voiced = 0

        let minLag = Int(Self.sampleRate / maxPitch)
        let maxLag = Int(Self.sampleRate / minPitch)

        for frame in 0..<frameCount where levels[frame] >= gate {
            let start = frame * hop
            // The frame, with its average taken off and a Hann window over it.
            var mean: Float = 0
            for index in 0..<frameLength { mean += samples[start + index] }
            mean /= Float(frameLength)
            for index in 0..<frameLength {
                real[index] = (samples[start + index] - mean) * tables.window[index]
                imaginary[index] = 0
            }
            for index in frameLength..<fftLength {
                real[index] = 0
                imaginary[index] = 0
            }
            tables.transform(&real, &imaginary)
            for index in 0..<fftLength {
                power[index] = real[index] * real[index] + imaginary[index] * imaginary[index]
            }

            // The autocorrelation is the transform of the power spectrum. Where it peaks
            // is how long one period of the voice lasts.
            for index in 0..<fftLength {
                real[index] = power[index]
                imaginary[index] = 0
            }
            tables.transform(&real, &imaginary)
            let zero = real[0]
            guard zero > 0 else { continue }
            for lag in (minLag - 1)...(maxLag + 1) {
                correlation[lag] = real[lag] / (zero * tables.windowCorrelation[lag])
            }
            var best: Float = 0
            for lag in minLag...maxLag where correlation[lag] > best { best = correlation[lag] }
            // Not periodic enough to be a voice: a hiss, a tap, a breath.
            guard best >= 0.5 else { continue }
            // The first peak nearly as strong as the strongest: the strongest may be two
            // periods long, which would read a voice an octave too low.
            var period: Double?
            for lag in minLag...maxLag {
                let value = correlation[lag]
                let before = correlation[lag - 1]
                let after = correlation[lag + 1]
                guard value >= best * 0.88, value >= before, value >= after else { continue }
                // Between samples: the top of the parabola through the three.
                let curve = before - 2 * value + after
                let shift = curve < 0 ? Double(0.5 * (before - after) / curve) : 0
                period = Double(lag) + max(-0.5, min(0.5, shift))
                break
            }
            guard let period else { continue }
            pitches.append(Self.sampleRate / period)
            voiced += 1

            // The shape of the spectrum: 26 bands, their logarithms, and the cosine
            // transform of those. The first coefficient is the level and is left out,
            // so a voice is the same close to the iPhone and across the table.
            for band in 0..<melBands {
                var energy: Float = 0
                let filter = tables.filters[band]
                for (offset, weight) in filter.weights.enumerated() {
                    energy += power[filter.start + offset] * weight
                }
                melEnergies[band] = log(Double(energy) + 1e-10)
            }
            for coefficient in 0..<cepstra {
                var sum = 0.0
                let row = tables.cosines[coefficient]
                for band in 0..<melBands { sum += melEnergies[band] * row[band] }
                cepstrum[coefficient] += sum
            }
        }

        guard voiced >= minVoicedFrames else { return nil }
        pitches.sort()
        let median = pitches[pitches.count / 2]
        let low = pitches[pitches.count / 4]
        let high = pitches[(pitches.count * 3) / 4]
        return Measurement(
            pitch: median,
            pitchSpread: log2(max(high, 1) / max(low, 1)),
            cepstrum: cepstrum.map { $0 / Double(voiced) },
            voicedSeconds: Double(voiced) * Double(hop) / Self.sampleRate
        )
    }

    // MARK: Tables

    /// The window, the mel filters and the transform's own tables: worked out once.
    final class Tables: Sendable {
        struct Filter: Sendable {
            var start: Int
            var weights: [Float]
        }

        static let shared = Tables()

        let window: [Float]
        /// The autocorrelation of the window itself, by lag, relative to lag 0: what a
        /// perfectly periodic sound would measure, so a long period is not marked down
        /// for the window having tapered.
        let windowCorrelation: [Float]
        let filters: [Filter]
        let cosines: [[Double]]
        private let reversed: [Int]
        private let twiddleReal: [Float]
        private let twiddleImaginary: [Float]

        init() {
            let length = YapVoiceFingerprint.frameLength
            let size = YapVoiceFingerprint.fftLength
            let window = (0..<length).map { index in
                Float(0.5 - 0.5 * cos(2 * Double.pi * Double(index) / Double(length - 1)))
            }
            self.window = window

            // What a windowed periodic signal measures at lag k falls with how much the
            // window overlaps itself moved by k.
            var correlation = [Float](repeating: 1, count: size)
            for lag in 0..<length {
                var sum: Float = 0
                for index in 0..<(length - lag) {
                    sum += window[index] * window[index + lag]
                }
                correlation[lag] = max(0.05, sum)
            }
            let base = correlation[0]
            for lag in 0..<size { correlation[lag] = lag < length ? correlation[lag] / base : 0.05 }
            self.windowCorrelation = correlation

            // Bit reversal and twiddles for a radix-2 transform.
            let bits = Int(log2(Double(size)).rounded())
            self.reversed = (0..<size).map { value in
                var result = 0
                for bit in 0..<bits where value & (1 << bit) != 0 { result |= 1 << (bits - 1 - bit) }
                return result
            }
            self.twiddleReal = (0..<(size / 2)).map { Float(cos(-2 * Double.pi * Double($0) / Double(size))) }
            self.twiddleImaginary = (0..<(size / 2)).map { Float(sin(-2 * Double.pi * Double($0) / Double(size))) }

            // Triangular filters, evenly spaced in mel from 100 Hz to 6 kHz.
            func mel(_ hertz: Double) -> Double { 2595 * log10(1 + hertz / 700) }
            func hertz(_ mel: Double) -> Double { 700 * (pow(10, mel / 2595) - 1) }
            let bands = YapVoiceFingerprint.melBands
            let lowMel = mel(100)
            let highMel = mel(6000)
            let edges = (0..<(bands + 2)).map { index -> Double in
                hertz(lowMel + (highMel - lowMel) * Double(index) / Double(bands + 1))
                    / YapVoiceFingerprint.sampleRate * Double(size)
            }
            self.filters = (0..<bands).map { band in
                let left = edges[band]
                let center = edges[band + 1]
                let right = edges[band + 2]
                let start = Int(left.rounded(.up))
                let end = Int(right.rounded(.down))
                var weights: [Float] = []
                if end >= start {
                    for bin in start...end {
                        let position = Double(bin)
                        let weight = position <= center
                            ? (position - left) / max(center - left, 1e-9)
                            : (right - position) / max(right - center, 1e-9)
                        weights.append(Float(max(0, weight)))
                    }
                }
                return Filter(start: start, weights: weights)
            }
            self.cosines = (1...YapVoiceFingerprint.cepstra).map { coefficient in
                (0..<bands).map { band in
                    cos(Double.pi * Double(coefficient) * (Double(band) + 0.5) / Double(bands))
                }
            }
        }

        /// A forward transform in place. Run on a real, even input (a power spectrum) it
        /// is its own inverse but for a constant, which is all the autocorrelation needs.
        func transform(_ real: inout [Float], _ imaginary: inout [Float]) {
            let size = reversed.count
            real.withUnsafeMutableBufferPointer { re in
                imaginary.withUnsafeMutableBufferPointer { im in
                    for index in 0..<size {
                        let other = reversed[index]
                        if other > index {
                            re.swapAt(index, other)
                            im.swapAt(index, other)
                        }
                    }
                    twiddleReal.withUnsafeBufferPointer { wr in
                        twiddleImaginary.withUnsafeBufferPointer { wi in
                            var half = 1
                            while half < size {
                                let step = size / (half * 2)
                                var block = 0
                                while block < size {
                                    for offset in 0..<half {
                                        let cosine = wr[offset * step]
                                        let sine = wi[offset * step]
                                        let low = block + offset
                                        let high = low + half
                                        let tr = re[high] * cosine - im[high] * sine
                                        let ti = re[high] * sine + im[high] * cosine
                                        re[high] = re[low] - tr
                                        im[high] = im[low] - ti
                                        re[low] += tr
                                        im[low] += ti
                                    }
                                    block += half * 2
                                }
                                half *= 2
                            }
                        }
                    }
                }
            }
        }
    }
}
