import Foundation

/// What can be measured in a song's audio without any model: tempo, how
/// many hits per second, how loud and how bright. Kept with the hearing.
struct RadioSoundReading: Codable, Equatable, Sendable {
    /// Beats per minute, folded into 70–180; nil without a clear beat.
    var bpm: Double?
    /// Onsets (drum hits, attacks) per second.
    var onsetRate: Double
    /// Typical loudness, in dB below full scale (the median second).
    var loudness: Double
    /// Share of the power above 2 kHz (cymbals, distortion, bright synths).
    var brightness: Double
    /// The four above as one 0–1 energy.
    var energy: Double
}

/// Measures on the same log mel frames the style model uses (16 kHz, 62.5
/// frames per second, 96 bands), plus the signal for loudness. Pure.
enum RadioSoundPolicy {
    static let framesPerSecond = Double(RadioStyleFrontEnd.sampleRate) / Double(RadioStyleFrontEnd.hopSize)
    static let slowestBPM: Double = 60
    static let fastestBPM: Double = 200
    /// Autocorrelation at the best lag, as a share of the lag-0 one, below
    /// which there is no clear beat (ambient, rubato piano).
    static let minimumBeatStrength = 0.1
    static let brightFrom: Double = 2000

    /// How much each band went up from one frame to the next (spectral
    /// flux), averaged over the bands. One value per frame; the first is 0.
    static func onsetEnvelope(_ mel: [Float], bands: Int = RadioStyleFrontEnd.bands) -> [Float] {
        let frames = bands > 0 ? mel.count / bands : 0
        guard frames > 1 else { return [] }
        var envelope = [Float](repeating: 0, count: frames)
        for frame in 1..<frames {
            var rise: Float = 0
            let row = frame * bands
            let previous = row - bands
            for band in 0..<bands {
                rise += max(mel[row + band] - mel[previous + band], 0)
            }
            envelope[frame] = rise / Float(bands)
        }
        return envelope
    }

    /// The tempo whose period repeats most in the envelope, nudged towards
    /// 120 BPM (one octave either side) so a half or double tempo rarely
    /// wins. Nil without a clear beat.
    static func tempo(_ envelope: [Float], framesPerSecond rate: Double = framesPerSecond) -> Double? {
        let count = envelope.count
        let shortest = Int((60 * rate / fastestBPM).rounded(.down))
        let longest = Int((60 * rate / slowestBPM).rounded(.up))
        guard shortest >= 2, count > longest * 3 else { return nil }
        let mean = envelope.reduce(0, +) / Float(count)
        let centred = envelope.map { Double($0 - mean) }
        var correlation = [Double](repeating: 0, count: longest + 2)
        for lag in 0...(longest + 1) {
            var sum: Double = 0
            for index in 0..<(count - lag) {
                sum += centred[index] * centred[index + lag]
            }
            correlation[lag] = sum / Double(count - lag)
        }
        guard correlation[0] > 0 else { return nil }
        var best = shortest
        var bestScore = -Double.infinity
        for lag in shortest...longest {
            let bpm = 60 * rate / Double(lag)
            let octaves = log2(bpm / 120)
            let score = correlation[lag] * exp(-0.5 * octaves * octaves)
            if score > bestScore {
                bestScore = score
                best = lag
            }
        }
        guard correlation[best] / correlation[0] >= minimumBeatStrength else { return nil }
        // Parabolic interpolation between neighbouring lags.
        let before = correlation[best - 1]
        let peak = correlation[best]
        let after = correlation[best + 1]
        let curve = before - 2 * peak + after
        let shift = curve < 0 ? max(min(0.5 * (before - after) / curve, 0.5), -0.5) : 0
        return folded(60 * rate / (Double(best) + shift))
    }

    /// Onsets per second: envelope peaks clearly above its average, at
    /// least 0.1 s apart.
    static func onsetRate(_ envelope: [Float], framesPerSecond rate: Double = framesPerSecond) -> Double {
        let count = envelope.count
        guard count > 2 else { return 0 }
        let mean = envelope.reduce(0, +) / Float(count)
        let variance = envelope.reduce(Float(0)) { $0 + ($1 - mean) * ($1 - mean) } / Float(count)
        let threshold = mean + variance.squareRoot()
        let spacing = max(Int(rate / 10), 1)
        var peaks = 0
        var last = -spacing
        for index in 1..<(count - 1) {
            let value = envelope[index]
            guard value > threshold, value > envelope[index - 1], value >= envelope[index + 1],
                  index - last >= spacing else { continue }
            peaks += 1
            last = index
        }
        return Double(peaks) / (Double(count) / rate)
    }

    /// The median loudness of the song's one-second stretches, in dBFS;
    /// near-silent seconds (fades, gaps) are left out.
    static func loudness(_ signal: [Float], sampleRate: Int = RadioStyleFrontEnd.sampleRate) -> Double {
        guard sampleRate > 0, signal.count >= sampleRate else { return -90 }
        var levels: [Double] = []
        var start = 0
        while start + sampleRate <= signal.count {
            var sum: Double = 0
            for index in start..<(start + sampleRate) {
                let sample = Double(signal[index])
                sum += sample * sample
            }
            let level = 20 * log10((sum / Double(sampleRate)).squareRoot() + 1e-9)
            if level > -60 { levels.append(level) }
            start += sampleRate
        }
        guard !levels.isEmpty else { return -90 }
        let sorted = levels.sorted()
        return sorted[sorted.count / 2]
    }

    /// The first mel band centred at or above `brightFrom`.
    static let brightBand: Int = {
        let edges = RadioStyleFrontEnd.bandEdges()
        return (0..<RadioStyleFrontEnd.bands).first { edges[$0 + 1] >= brightFrom } ?? RadioStyleFrontEnd.bands
    }()

    /// Share of the mel power at and above `brightBand`, undoing the
    /// front end's log10(1 + 10000 x).
    static func brightness(_ mel: [Float], bands: Int = RadioStyleFrontEnd.bands) -> Double {
        let frames = bands > 0 ? mel.count / bands : 0
        guard frames > 0 else { return 0 }
        var high: Double = 0
        var total: Double = 0
        for frame in 0..<frames {
            for band in 0..<bands {
                let power = (pow(10, Double(mel[frame * bands + band])) - 1) / 10000
                total += power
                if band >= brightBand { high += power }
            }
        }
        return total > 0 ? high / total : 0
    }

    /// A first guess, to tune with real songs: hits per second and loudness
    /// weigh the most, then brightness, then tempo (a 95 BPM reggaeton is
    /// not calm). Each term goes from 0 to 1 over a typical range;
    /// brightness on a log scale, 0.005 to 0.1 (a salsa with brass measured
    /// 0.02: most of a mix's power sits below 2 kHz).
    static func energy(bpm: Double?, onsetRate: Double, loudness: Double, brightness: Double) -> Double {
        var terms: [(weight: Double, value: Double)] = [
            (weight: 0.35, value: clamp((onsetRate - 1) / 5)),
            (weight: 0.3, value: clamp((loudness + 24) / 16)),
            (weight: 0.2, value: clamp((log10(max(brightness, 1e-6)) + 2.3) / 1.3))
        ]
        if let bpm {
            terms.append((weight: 0.15, value: clamp((bpm - 70) / 110)))
        }
        let weight = terms.reduce(0) { $0 + $1.weight }
        return clamp(terms.reduce(0) { $0 + $1.weight * $1.value } / weight)
    }

    /// Everything above from one song's mel frames and signal; nil when it
    /// is too short to tell.
    static func reading(mel: [Float], signal: [Float]) -> RadioSoundReading? {
        let envelope = onsetEnvelope(mel)
        guard Double(envelope.count) >= framesPerSecond * 5 else { return nil }
        let bpm = tempo(envelope)
        let rate = onsetRate(envelope)
        let level = loudness(signal)
        let bright = brightness(mel)
        return RadioSoundReading(
            bpm: bpm,
            onsetRate: rate,
            loudness: level,
            brightness: bright,
            energy: energy(bpm: bpm, onsetRate: rate, loudness: level, brightness: bright)
        )
    }

    /// The song's energy: mostly the moods the model heard (the feeling),
    /// partly these measures (objective, and blind to genre). Either alone
    /// when the other is missing.
    static func combined(moods: Double?, sound: Double?) -> Double? {
        switch (moods, sound) {
        case let (moods?, sound?): return clamp(0.7 * moods + 0.3 * sound)
        case let (moods?, nil): return moods
        case let (nil, sound?): return sound
        case (nil, nil): return nil
        }
    }

    /// Into the 70–180 BPM octave, like `RadioEnergyPolicy.foldedBPM` (kept
    /// here so this file stands alone in the style test).
    static func folded(_ bpm: Double) -> Double? {
        guard bpm.isFinite, bpm > 0 else { return nil }
        var value = bpm
        while value < 70 { value *= 2 }
        while value > 180 { value /= 2 }
        return value
    }

    static func clamp(_ value: Double) -> Double {
        min(max(value, 0), 1)
    }

    /// "96 BPM · 4.1 hits/s · -10 dB · bright 0.12 → 0.64".
    static func describe(_ sound: RadioSoundReading) -> String {
        var parts: [String] = []
        if let bpm = sound.bpm { parts.append("\(Int(bpm.rounded())) BPM") }
        parts.append(String(format: "%.1f hits/s", sound.onsetRate))
        parts.append(String(format: "%.0f dB", sound.loudness))
        parts.append(String(format: "bright %.2f", sound.brightness))
        return parts.joined(separator: " · ") + String(format: " → %.2f", sound.energy)
    }
}
