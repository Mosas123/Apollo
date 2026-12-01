import Accelerate
import Foundation

/// The input Essentia's Discogs-EffNet model expects: log mel spectrogram
/// patches of a 16 kHz mono signal. A port of `tools/style-model/frontend.py`,
/// which CI checks against Essentia itself; `RadioStyleFixture` holds that
/// file's numbers. Pure, no I/O.
///
/// - Frames of 512 samples every 256, the first centred on sample 0
///   (zero-padded), the last the first whose centre reaches the end.
/// - Symmetric Hann window, FFT magnitude (257 bins), squared.
/// - 96 Slaney mel triangles from 0 to 8 kHz, each divided by its half width.
/// - log10(1 + 10000 x).
/// - Patches of 128 frames every 62 frames (an incomplete last one is dropped).
enum RadioStyleFrontEnd {
    static let sampleRate = 16000
    static let frameSize = 512
    static let hopSize = 256
    static let bands = 96
    static let patchFrames = 128
    static let patchHop = 62
    /// The shortest audio worth asking the model about.
    static let minimumSeconds = 15
    static let bins = frameSize / 2 + 1

    // MARK: - Mel scale (Slaney)

    static func hzToMel(_ hz: Double) -> Double {
        let minLogHz: Double = 1000
        let linearSlope: Double = 3 / 200
        guard hz >= minLogHz else { return hz * linearSlope }
        let minLogMel = minLogHz * linearSlope
        let logStep = log(6.4) / 27
        return minLogMel + log(hz / minLogHz) / logStep
    }

    static func melToHz(_ mel: Double) -> Double {
        let minLogHz: Double = 1000
        let linearSlope: Double = 3 / 200
        let minLogMel = minLogHz * linearSlope
        guard mel >= minLogMel else { return mel / linearSlope }
        let logStep = log(6.4) / 27
        return minLogHz * exp((mel - minLogMel) * logStep)
    }

    /// `bands + 2` edges in Hz, evenly spaced in mel from 0 to Nyquist.
    static func bandEdges() -> [Double] {
        let low = hzToMel(0)
        let high = hzToMel(Double(sampleRate) / 2)
        let step = (high - low) / Double(bands + 1)
        var edges: [Double] = []
        var mel = low
        for _ in 0..<(bands + 2) {
            edges.append(melToHz(mel))
            mel += step
        }
        return edges
    }

    // MARK: - Constant tables

    /// Mel weights, `bins` rows × `bands` columns (row-major), ready for
    /// `power × bank`.
    static let filterBank: [Float] = {
        let edges = bandEdges()
        let scale = (Double(sampleRate) / 2) / Double(bins - 1)
        var bank = [Float](repeating: 0, count: bins * bands)
        for band in 0..<bands {
            let lower = edges[band]
            let centre = edges[band + 1]
            let upper = edges[band + 2]
            let stepUp = centre - lower
            let stepDown = upper - centre
            let halfWidth = (stepUp + stepDown) / 2
            let first = Int(ceil(lower / scale))
            let last = min(Int(floor(upper / scale)), bins - 1)
            guard first <= last else { continue }
            for bin in first...last {
                let frequency = Double(bin) * scale
                let weight = frequency < centre ? (frequency - lower) / stepUp : (upper - frequency) / stepDown
                bank[bin * bands + band] = Float(weight / halfWidth)
            }
        }
        return bank
    }()

    static let window: [Float] = (0..<frameSize).map { (index: Int) -> Float in
        let phase: Double = 2 * Double.pi * Double(index) / Double(frameSize - 1)
        return Float(0.5 - 0.5 * cos(phase))
    }

    /// DFT basis, `frameSize` rows × `2 * bins` columns: cosines, then minus
    /// sines. A matrix product keeps the scaling exact (no packed FFT).
    static let basis: [Float] = {
        let columns = 2 * bins
        var values = [Float](repeating: 0, count: frameSize * columns)
        for sample in 0..<frameSize {
            for bin in 0..<bins {
                let turns = Double((bin * sample) % frameSize) / Double(frameSize)
                let angle: Double = 2 * Double.pi * turns
                values[sample * columns + bin] = Float(cos(angle))
                values[sample * columns + bins + bin] = Float(-sin(angle))
            }
        }
        return values
    }()

    // MARK: - Analysis

    static func frameCount(samples: Int) -> Int {
        guard samples > 0 else { return 0 }
        return (samples + hopSize - 1) / hopSize + 1
    }

    /// Frames analysed at a time, so a long signal (95 s, about 5 900
    /// frames) never holds its whole spectrum in memory.
    static let blockFrames = 256

    /// Log mel bands, `frames` rows × `bands` columns (row-major).
    static func melFrames(_ signal: [Float]) -> [Float] {
        let frames = frameCount(samples: signal.count)
        guard frames > 0 else { return [] }

        let columns = 2 * bins
        var mel = [Float](repeating: 0, count: frames * bands)
        var windowed = [Float](repeating: 0, count: blockFrames * frameSize)
        var spectrum = [Float](repeating: 0, count: blockFrames * columns)
        var power = [Float](repeating: 0, count: blockFrames * bins)
        var block = [Float](repeating: 0, count: blockFrames * bands)
        let firstStart = -((frameSize + 1) / 2)
        var first = 0
        while first < frames {
            let count = min(blockFrames, frames - first)
            for local in 0..<count {
                let start = firstStart + (first + local) * hopSize
                let row = local * frameSize
                for index in 0..<frameSize {
                    let position = start + index
                    let inside = position >= 0 && position < signal.count
                    windowed[row + index] = inside ? signal[position] * window[index] : 0
                }
            }
            vDSP_mmul(windowed, 1, basis, 1, &spectrum, 1,
                      vDSP_Length(count), vDSP_Length(columns), vDSP_Length(frameSize))
            for local in 0..<count {
                let row = local * columns
                for bin in 0..<bins {
                    let real = spectrum[row + bin]
                    let imaginary = spectrum[row + bins + bin]
                    power[local * bins + bin] = real * real + imaginary * imaginary
                }
            }
            vDSP_mmul(power, 1, filterBank, 1, &block, 1,
                      vDSP_Length(count), vDSP_Length(bands), vDSP_Length(bins))
            let offset = first * bands
            for index in 0..<(count * bands) {
                mel[offset + index] = log10(1 + 10000 * block[index])
            }
            first += count
        }
        return mel
    }

    /// Patches of `patchFrames` × `bands`, flattened time-major.
    static func patches(_ mel: [Float]) -> [[Float]] {
        let frames = mel.count / bands
        var result: [[Float]] = []
        var start = 0
        while start + patchFrames <= frames {
            result.append(Array(mel[(start * bands)..<((start + patchFrames) * bands)]))
            start += patchHop
        }
        return result
    }

    // MARK: - Resampling

    /// Mixes the channels down and resamples linearly to 16 kHz, like
    /// Essentia's `MonoLoader(sampleRate=16000, resampleQuality=4)`.
    static func monoSignal(channels: [[Float]], sampleRate source: Double) -> [Float] {
        guard let first = channels.first, !first.isEmpty, source > 0 else { return [] }
        var mono = first
        if channels.count > 1 {
            for channel in channels.dropFirst() {
                for index in 0..<min(channel.count, mono.count) {
                    mono[index] += channel[index]
                }
            }
            let scale = 1 / Float(channels.count)
            for index in mono.indices {
                mono[index] *= scale
            }
        }
        let target = Double(sampleRate)
        guard abs(source - target) > 0.5 else { return mono }
        let count = Int(Double(mono.count) * target / source)
        var output = [Float](repeating: 0, count: count)
        let step = source / target
        for index in 0..<count {
            let position = Double(index) * step
            let lower = Int(position)
            let fraction = Float(position - Double(lower))
            let next = min(lower + 1, mono.count - 1)
            output[index] = mono[lower] * (1 - fraction) + mono[next] * fraction
        }
        return output
    }

    /// The deterministic test signal of `tools/style-model/frontend.py`.
    static func syntheticSignal(seconds: Int = 3) -> [Float] {
        let count = sampleRate * seconds
        var values = [Float](repeating: 0, count: count)
        var seed: Int64 = 12345
        let rate = Double(sampleRate)
        for sample in 0..<count {
            seed = (seed * 1_103_515_245 + 12345) % 2_147_483_648
            let noise = Double(seed) / 2_147_483_648 * 2 - 1
            let gate: Double = sample % 4000 < 2000 ? 1 : 0.2
            let time = Double(sample)
            let first = 0.4 * sin(2 * Double.pi * 220 * time / rate)
            let second = 0.25 * sin(2 * Double.pi * 1250 * time / rate + 0.3)
            let third = 0.1 * gate * sin(2 * Double.pi * 3700 * time / rate)
            let value = first + second + third + 0.05 * noise
            values[sample] = Float(value)
        }
        return values
    }
}
