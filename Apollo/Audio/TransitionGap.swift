import Foundation
import Synchronization

/// Times one automatic advance, from the real end of a song's audio to the
/// next song's first audio (docs/SONG_TRANSITIONS_PLAN.md, phase 0).
///
/// Every moment comes from events Apollo already receives: ApoloEngine's
/// diagnostics (`renderer.decoderEOF` with its buffered `remaining`,
/// `renderer.finishFired`, `renderer.firstPCM`), the advance itself, the
/// player dispatch and `PERF_FIRST_AUDIO`. Without a decoder EOF (the
/// AVPlayer route reports none) the end is Apollo's own notice, and the line
/// says `estimate=true`: the gap is then at least what it shows.
struct TransitionGapTracker: Sendable {
    struct Pending: Sendable, Equatable {
        var generation: Int
        var fromVideoId: String
        var toVideoId: String
        var audioEndAt: TimeInterval?
        var finishAt: TimeInterval?
        var noticeAt: TimeInterval
        var dispatchAt: TimeInterval?
        var source: String?
        var firstPCMAt: TimeInterval?
    }

    /// An engine end older than this belongs to an earlier song.
    static let endWindow: TimeInterval = 5
    /// A Spotify row advances twice (the row, then its playable carrier):
    /// the second selection keeps the first one's end and notice.
    static let retargetWindow: TimeInterval = 15

    private(set) var pending: Pending?
    private var lastDecoderEOF: (at: TimeInterval, remaining: TimeInterval)?
    private var lastFinishFiredAt: TimeInterval?

    /// The decoder read its last packet; `remaining` seconds are still buffered.
    mutating func decoderEOF(remaining: TimeInterval, at now: TimeInterval) {
        lastDecoderEOF = (now, max(0, remaining))
        lastFinishFiredAt = nil
    }

    mutating func finishFired(at now: TimeInterval) {
        lastFinishFiredAt = now
    }

    /// Every new selection. Only automatic advances are timed; anything else
    /// (a tap, Next, Previous) cancels a pending measurement.
    mutating func selection(
        generation: Int,
        automatic: Bool,
        from: String?,
        to: String,
        at now: TimeInterval
    ) {
        guard automatic else {
            pending = nil
            return
        }
        if var current = pending,
           current.dispatchAt == nil,
           now - current.noticeAt < Self.retargetWindow {
            current.generation = generation
            current.toVideoId = to
            pending = current
            return
        }
        var audioEnd: TimeInterval?
        if let eof = lastDecoderEOF, now - (eof.at + eof.remaining) < Self.endWindow {
            audioEnd = eof.at + eof.remaining
        }
        var finish: TimeInterval?
        if let fired = lastFinishFiredAt, now - fired < Self.endWindow {
            finish = fired
        }
        pending = Pending(
            generation: generation,
            fromVideoId: from ?? "nil",
            toVideoId: to,
            audioEndAt: audioEnd,
            finishAt: finish,
            noticeAt: now
        )
        lastDecoderEOF = nil
        lastFinishFiredAt = nil
    }

    /// The source reached the player. Only the first dispatch counts, so a
    /// retry or fallback is included in the measured start.
    mutating func dispatch(generation: Int, source: String, at now: TimeInterval) {
        guard var current = pending, current.generation == generation, current.dispatchAt == nil else { return }
        current.dispatchAt = now
        current.source = source
        pending = current
    }

    /// The renderer's first PCM after the dispatch: more exact than the
    /// player's polled `.playing`, when the route reports it.
    mutating func firstPCM(at now: TimeInterval) {
        guard var current = pending, current.dispatchAt != nil, current.firstPCMAt == nil else { return }
        current.firstPCMAt = now
        pending = current
    }

    /// The log line once the advanced song is heard; nil for any other song.
    mutating func firstAudio(generation: Int, at now: TimeInterval) -> String? {
        guard let current = pending, current.generation == generation else { return nil }
        pending = nil
        return Self.line(current, heardAt: min(current.firstPCMAt ?? now, now))
    }

    static func line(_ pending: Pending, heardAt: TimeInterval) -> String {
        let end = pending.audioEndAt ?? pending.noticeAt
        let engineEnd = pending.audioEndAt == nil ? "-" : ms(from: pending.audioEndAt, to: pending.finishAt)
        let noticeFrom = pending.finishAt ?? pending.audioEndAt
        return "TRANSITION_GAP gen=\(pending.generation) totalMs=\(ms(from: end, to: heardAt)) "
            + "engineEndMs=\(engineEnd) noticeMs=\(ms(from: noticeFrom, to: pending.noticeAt)) "
            + "dispatchMs=\(ms(from: pending.noticeAt, to: pending.dispatchAt)) "
            + "startMs=\(ms(from: pending.dispatchAt, to: heardAt)) "
            + "source=\(pending.source ?? "-") estimate=\(pending.audioEndAt == nil) "
            + "from=\(pending.fromVideoId) to=\(pending.toVideoId)"
    }

    private static func ms(from start: TimeInterval?, to end: TimeInterval?) -> String {
        guard let start, let end else { return "-" }
        return String(Int(((end - start) * 1000).rounded()))
    }

    /// `remaining=1.430` style values in an engine diagnostic line.
    static func value(of key: String, in event: String) -> Double? {
        guard let range = event.range(of: " \(key)=") else { return nil }
        let token = event[range.upperBound...].prefix { !$0.isWhitespace }
        return Double(token)
    }
}

/// The app-wide tracker. Engine diagnostics arrive on engine threads, the
/// rest on the main actor; one lock covers both.
enum TransitionGapRecorder {
    private static let tracker = Mutex(TransitionGapTracker())

    private static func now() -> TimeInterval {
        ProcessInfo.processInfo.systemUptime
    }

    static func engineDiagnostic(_ event: String) {
        let at = now()
        if event.hasPrefix("renderer.decoderEOF") {
            guard let remaining = TransitionGapTracker.value(of: "remaining", in: event) else { return }
            tracker.withLock { $0.decoderEOF(remaining: remaining, at: at) }
        } else if event.hasPrefix("renderer.finishFired") {
            tracker.withLock { $0.finishFired(at: at) }
        } else if event.hasPrefix("renderer.firstPCM") {
            tracker.withLock { $0.firstPCM(at: at) }
        }
    }

    static func selection(generation: Int, automatic: Bool, from: String?, to: String) {
        let at = now()
        tracker.withLock {
            $0.selection(generation: generation, automatic: automatic, from: from, to: to, at: at)
        }
    }

    static func dispatch(generation: Int?, source: String) {
        guard let generation else { return }
        let at = now()
        tracker.withLock { $0.dispatch(generation: generation, source: source, at: at) }
    }

    static func firstAudio(generation: Int) -> String? {
        let at = now()
        return tracker.withLock { $0.firstAudio(generation: generation, at: at) }
    }
}

/// How often the ApoloEngine monitor looks at the player. Its 300 ms poll
/// while playing noticed a song's end 17–276 ms late in builds 1057/1058;
/// in the last seconds it polls every 50 ms instead.
enum PlaybackEndPollPolicy {
    static let loadingMs = 60
    static let playingMs = 300
    static let nearEndMs = 50
    static let nearEndSeconds: TimeInterval = 2.5

    static func intervalMs(loggedPlaying: Bool, remaining: TimeInterval?) -> Int {
        guard loggedPlaying else { return loadingMs }
        if let remaining, remaining <= nearEndSeconds { return nearEndMs }
        return playingMs
    }
}

/// Whether a source resolved ahead of time (add-on, Qobuz, JioSaavn,
/// Audius) may start the song instead of resolving it again. Same ages as
/// the upgrade cache: trusted under 90 s, verified with one Range request
/// until 240 s, then resolved fresh. A changed quality setting discards it.
enum PreparedSourcePolicy {
    static let trustedAge: TimeInterval = 90
    static let maxAge: TimeInterval = 240

    enum Decision: Equatable {
        case use
        case verifyFirst
        case discard
    }

    static func decision(age: TimeInterval, samePolicy: Bool) -> Decision {
        guard samePolicy, age >= 0, age < maxAge else { return .discard }
        return age < trustedAge ? .use : .verifyFirst
    }
}
