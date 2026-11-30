import Foundation

/// How far a candidate sits from the seed song.
enum RadioRing: Int, CaseIterable, Sendable {
    /// The seed artist, its album and its hits.
    case anchor = 0
    /// Related artists of the same sound.
    case near = 1
    /// Neighbours of neighbours and co-listening discoveries.
    case discovery = 2
}

/// A pool entry. Pure data: the playable `SongItem` lives in the session,
/// keyed by `key`, so the picker can be tested without the app.
struct RadioCandidate: Equatable, Sendable {
    /// `catalogID ?? videoId` of the song.
    let key: String
    /// Normalised primary artist; empty means unknown.
    let artistKey: String
    let ring: RadioRing
    /// 0…1 closeness to the seed's vibe.
    var vibe: Double
    /// 0…1 inside its source (1 = the artist's biggest hit).
    var popularity: Double
    /// Session multiplier from likes and skips. 1 = neutral.
    var weight: Double = 1
    /// 0…1 when known (measured, or estimated from the artist's other songs).
    var energy: Double?
    /// The song's own genre when known (never the artist's or the album's).
    var genre: String?
    /// Listeners of the seed song also play this one (YouTube Music's song
    /// radio, names only).
    var coListened = false
}

/// Vibe score of a candidate: ring base, a small decay by rank inside its
/// source, and a bonus when several independent sources link its artist to
/// the seed (Spotify, Deezer, ListenBrainz…).
enum RadioVibePolicy {
    static let consensusStep = 0.07
    static let consensusCap = 0.21

    static func base(for ring: RadioRing) -> Double {
        switch ring {
        case .anchor: return 0.9
        case .near: return 0.75
        case .discovery: return 0.6
        }
    }

    static func score(ring: RadioRing, rank: Int, sourceCount: Int, hops: Int = 0) -> Double {
        let decay = min(Double(max(rank, 0)) * 0.01, 0.1)
        let consensus = min(Double(max(sourceCount - 1, 0)) * consensusStep, consensusCap)
        let distance = Double(max(hops, 0)) * 0.05
        return min(max(base(for: ring) - decay + consensus - distance, 0), 1)
    }
}
