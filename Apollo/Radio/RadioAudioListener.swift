import ApoloEngine
import Foundation

/// Collects what ApoloEngine plays of one song (the radio's seed) as 16 kHz
/// mono for the style model: the song as it really plays, any format, no
/// extra download.
///
/// The engine calls `receive` on its decoder queue or audio thread, so it
/// only mixes and resamples into a buffer allocated beforehand: no
/// allocation, one short lock. The radio polls `progress` and copies the
/// samples with `snapshot` on the main actor; `listen`, `snapshot` and
/// `stop` must all be called there, so the buffer is never freed while it
/// is copied.
final class RadioAudioListener: @unchecked Sendable {
    static let shared = RadioAudioListener()

    /// The most audio kept for one song (about 6 MB).
    static let maximumSeconds = 95

    struct Progress: Sendable, Equatable {
        /// Seconds collected so far.
        let seconds: Int
        /// Another song started: nothing more will come.
        let ended: Bool
        /// The buffer is full.
        let full: Bool
    }

    private let lock = NSLock()
    private var buffer: UnsafeMutablePointer<Float>?
    private var capacity = 0
    private var count = 0
    private var resampler: RadioStreamResampler?
    /// The URL of the song being heard: the first one that plays after
    /// `listen`. Any other one afterwards means it ended.
    private var source: URL?
    private var ended = false

    /// Starts collecting the song that plays now (the seed, already
    /// current), replacing any earlier request.
    func listen() {
        let newCapacity = Self.maximumSeconds * RadioStyleFrontEnd.sampleRate
        let newBuffer = UnsafeMutablePointer<Float>.allocate(capacity: newCapacity)
        lock.lock()
        let old = buffer
        buffer = newBuffer
        capacity = newCapacity
        reset()
        lock.unlock()
        old?.deallocate()
    }

    func stop() {
        lock.lock()
        let old = buffer
        buffer = nil
        capacity = 0
        reset()
        lock.unlock()
        old?.deallocate()
    }

    var progress: Progress {
        lock.lock()
        defer { lock.unlock() }
        return Progress(
            seconds: count / RadioStyleFrontEnd.sampleRate,
            ended: ended,
            full: capacity > 0 && count >= capacity
        )
    }

    /// A copy of the samples collected so far. The engine only writes past
    /// them, so they are copied outside the lock.
    func snapshot() -> [Float] {
        lock.lock()
        let start = buffer
        let length = count
        lock.unlock()
        guard let start, length > 0 else { return [] }
        return Array(UnsafeBufferPointer(start: start, count: length))
    }

    /// The engine's PCM handler.
    func receive(_ samples: UnsafeBufferPointer<Float>, format: ApoloPCMFormat, source playing: URL?) {
        lock.lock()
        defer { lock.unlock() }
        guard let buffer, !ended, count < capacity, let playing else { return }
        if let heard = source {
            guard heard == playing else {
                ended = true
                return
            }
        } else {
            source = playing
        }
        if resampler?.sourceRate != format.sampleRate {
            resampler = RadioStreamResampler(sourceRate: format.sampleRate)
        }
        guard var converter = resampler else { return }
        count += converter.append(samples, channels: format.channels, into: buffer + count, capacity: capacity - count)
        resampler = converter
    }

    /// Callers hold `lock`.
    private func reset() {
        count = 0
        resampler = nil
        source = nil
        ended = false
    }
}
