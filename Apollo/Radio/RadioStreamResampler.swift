import Foundation

/// 16 kHz mono from audio that arrives buffer by buffer (ApoloEngine's
/// decoded audio), with the same mix-down and linear interpolation as
/// `RadioStyleFrontEnd.monoSignal`: feeding a signal in pieces gives the
/// same samples as resampling it whole (all but the very last one).
/// Allocation-free, so it can run on an audio thread. Pure.
struct RadioStreamResampler: Sendable {
    static let targetRate = Double(RadioStyleFrontEnd.sampleRate)

    let sourceRate: Double
    /// Output samples produced so far.
    private(set) var produced = 0
    /// Input frames seen before the current buffer.
    private var consumed = 0
    /// The last mono input sample of the previous buffer.
    private var previous: Float = 0

    init(sourceRate: Double) {
        self.sourceRate = sourceRate
    }

    /// Mixes `samples` (`channels` interleaved) down to mono and writes the
    /// 16 kHz samples this buffer completes into `output`, at most
    /// `capacity` of them. Returns how many were written.
    mutating func append(
        _ samples: UnsafeBufferPointer<Float>,
        channels: Int,
        into output: UnsafeMutablePointer<Float>,
        capacity: Int
    ) -> Int {
        let width = max(channels, 1)
        let frames = samples.count / width
        guard frames > 0, sourceRate > 0 else { return 0 }
        let end = consumed + frames
        let step = sourceRate / Self.targetRate
        var written = 0
        while written < capacity {
            let position = Double(produced) * step
            let lower = Int(position)
            let upper = lower + 1
            guard upper < end else { break }
            let fraction = Float(position - Double(lower))
            let first = lower >= consumed
                ? Self.mono(samples, frame: lower - consumed, channels: width)
                : previous
            let second = Self.mono(samples, frame: upper - consumed, channels: width)
            output[written] = first * (1 - fraction) + second * fraction
            written += 1
            produced += 1
        }
        previous = Self.mono(samples, frame: frames - 1, channels: width)
        consumed = end
        return written
    }

    /// The mean of one interleaved frame, summed in the same order as
    /// `RadioStyleFrontEnd.monoSignal`.
    private static func mono(_ samples: UnsafeBufferPointer<Float>, frame: Int, channels: Int) -> Float {
        let base = frame * channels
        var sum: Float = samples[base]
        guard channels > 1 else { return sum }
        for channel in 1..<channels {
            sum += samples[base + channel]
        }
        return sum * (1 / Float(channels))
    }
}
