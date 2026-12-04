import Foundation

/// What the session should do after a like, a skip or a finished song.
struct RadioFeedbackDecision: Equatable, Sendable {
    /// Re-pick the upcoming songs now. The very next song stays: it may
    /// already be preloaded for gapless playback.
    var rebuildUpcoming = false
    /// Grow the pool around this song: a liked song becomes a secondary seed.
    var expandAroundKey: String?
    /// Three early skips in a row: re-center the station.
    var recenter = false
    /// The song to re-center on (last liked or finished); nil means the seed.
    var recenterKey: String?
    /// A skip in a quick run of skips: browsing, a weak signal.
    var browsing = false
}

/// Session memory of likes and skips, with simple and predictable rules:
///
/// | Event | Effect |
/// |---|---|
/// | Like | artist ×1.3, the song becomes a secondary seed |
/// | Skip before 30 s | artist ×0.6 |
/// | 2 early skips of one artist | artist out of the session |
/// | Skip after 30 s | weak signal, artist ×0.85 |
/// | 3 early skips in a row | re-center on the last liked or finished song |
/// | Skip in the first 3 s within 10 s of the last skip | browsing: ×0.85, never removes |
/// | Seed artist | never below ×0.6, never removed |
struct RadioFeedbackPolicy: Equatable, Sendable {
    static let earlySkipSeconds: TimeInterval = 30
    static let likeBoost = 1.3
    static let earlySkipPenalty = 0.6
    static let lateSkipPenalty = 0.85
    static let minimumWeight = 0.2
    static let maximumWeight = 2.5
    static let earlySkipsToRemove = 2
    static let skipsToRecenter = 3
    /// A skip this early in a song, this soon after the previous skip, is
    /// someone flipping through the queue (build 1062: four skips in 24 s,
    /// three in the first second, cost Aventura, Prince Royce and Romeo
    /// Santos ×0.6 each on a bachata radio, the seed's own artist included).
    static let browseSkipSeconds: TimeInterval = 3
    static let browseWindow: TimeInterval = 10

    /// The seed's artist: the station is about them, so skips can lower
    /// them only to the first early-skip weight and never remove them.
    var protectedArtist: String?

    private(set) var artistWeights: [String: Double] = [:]
    private(set) var removedArtists: Set<String> = []
    private(set) var earlySkips: [String: Int] = [:]
    private(set) var consecutiveEarlySkips = 0
    private(set) var lastEarlySkipAt: Date?
    /// Last song the listener liked or listened to the end.
    private(set) var lastGoodKey: String?

    func weight(for artist: String) -> Double {
        artistWeights[artist] ?? 1
    }

    func isRemoved(_ artist: String) -> Bool {
        !artist.isEmpty && removedArtists.contains(artist)
    }

    mutating func liked(key: String, artist: String) -> RadioFeedbackDecision {
        scale(artist, by: Self.likeBoost)
        // A like is stronger than earlier skips of the same artist.
        removedArtists.remove(artist)
        earlySkips[artist] = nil
        consecutiveEarlySkips = 0
        lastGoodKey = key
        return RadioFeedbackDecision(rebuildUpcoming: true, expandAroundKey: key)
    }

    mutating func skipped(
        key: String,
        artist: String,
        at seconds: TimeInterval,
        now: Date = Date()
    ) -> RadioFeedbackDecision {
        guard seconds < Self.earlySkipSeconds else {
            scale(artist, by: Self.lateSkipPenalty)
            consecutiveEarlySkips = 0
            lastEarlySkipAt = nil
            return RadioFeedbackDecision()
        }
        let browsing = seconds < Self.browseSkipSeconds
            && (lastEarlySkipAt.map { now.timeIntervalSince($0) <= Self.browseWindow } ?? false)
        lastEarlySkipAt = now
        var decision = RadioFeedbackDecision(rebuildUpcoming: true, browsing: browsing)
        if browsing {
            scale(artist, by: Self.lateSkipPenalty)
        } else {
            scale(artist, by: Self.earlySkipPenalty)
            if !artist.isEmpty, artist != protectedArtist {
                let count = (earlySkips[artist] ?? 0) + 1
                earlySkips[artist] = count
                if count >= Self.earlySkipsToRemove {
                    removedArtists.insert(artist)
                }
            }
        }
        if !artist.isEmpty, artist == protectedArtist {
            artistWeights[artist] = max(weight(for: artist), Self.earlySkipPenalty)
        }
        consecutiveEarlySkips += 1
        if consecutiveEarlySkips >= Self.skipsToRecenter {
            consecutiveEarlySkips = 0
            decision.recenter = true
            decision.recenterKey = lastGoodKey
        }
        return decision
    }

    /// A song played to the end: the radio is on the right track.
    mutating func completed(key: String) {
        consecutiveEarlySkips = 0
        lastEarlySkipAt = nil
        lastGoodKey = key
    }

    private mutating func scale(_ artist: String, by factor: Double) {
        guard !artist.isEmpty else { return }
        let next = weight(for: artist) * factor
        artistWeights[artist] = min(max(next, Self.minimumWeight), Self.maximumWeight)
    }
}
