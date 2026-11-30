import Foundation

/// One play of an artist, for the long-session cooldown.
struct RadioArtistPlay: Equatable, Sendable {
    let artist: String
    let at: Date
}

/// Pure rules that keep a radio fresh and on its vibe for hours (sleep,
/// work, a store):
///
/// - **Leash**: every ~25 songs the station re-anchors on a song that worked,
///   but never on one too many hops from the seed, and nothing whose vibe
///   fell below the leash is ever picked.
/// - **Cooldown**: after 2 hours, an artist rests 30 minutes between plays.
/// - **Passive listening**: after 20 minutes without any touch the listener
///   is in the background; discovery is capped at Mixed so nothing feels too
///   strange while nobody is looking.
enum RadioLongSessionPolicy {
    static let anchorEvery = 25
    static let maximumAnchorDepth = 3
    static let minimumVibe = 0.35
    static let cooldownAfter: TimeInterval = 2 * 60 * 60
    static let artistCooldown: TimeInterval = 30 * 60
    static let passiveAfter: TimeInterval = 20 * 60

    static func shouldReanchor(tracksSinceAnchor: Int) -> Bool {
        tracksSinceAnchor >= anchorEvery
    }

    /// The most recent good song (liked or finished) that is still close to
    /// the seed; nil means the seed itself. `goodSongs` is oldest first.
    static func nextAnchor(goodSongs: [(key: String, depth: Int)]) -> String? {
        goodSongs.last { $0.depth <= maximumAnchorDepth }?.key
    }

    static func isWithinLeash(vibe: Double) -> Bool {
        vibe >= minimumVibe
    }

    /// Artists resting right now. Nothing rests during the first two hours:
    /// the artist rule already spaces them out.
    static func restingArtists(plays: [RadioArtistPlay], sessionStart: Date, now: Date) -> Set<String> {
        guard now.timeIntervalSince(sessionStart) >= cooldownAfter else { return [] }
        var resting = Set<String>()
        for play in plays where !play.artist.isEmpty && now.timeIntervalSince(play.at) < artistCooldown {
            resting.insert(play.artist)
        }
        return resting
    }

    static func isPassive(lastInteraction: Date, now: Date) -> Bool {
        now.timeIntervalSince(lastInteraction) >= passiveAfter
    }

    static func effectiveDiscovery(_ discovery: RadioDiscovery, passive: Bool) -> RadioDiscovery {
        passive && discovery == .explore ? .balanced : discovery
    }
}
