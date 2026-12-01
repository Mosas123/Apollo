import Foundation

/// An artist the pool could fetch next: met in the related lists of artists
/// already fetched, `weight` times.
struct RadioFrontierEntry: Equatable, Sendable {
    let id: String
    let weight: Int
    /// A source (Spotify related, Deezer, ListenBrainz, YouTube) already
    /// links this artist to the seed's artist, so its songs would be "near".
    let linked: Bool
}

/// Which frontier artists to fetch next. Pure.
enum RadioFrontierPolicy {
    /// The `count` most-referenced entries (ties by id, so it's stable).
    /// With `preferUnlinked`, artists no source links to the seed come first:
    /// they are the true second-degree artists that fill the discovery ring.
    /// Linked ones only fill in when there aren't enough.
    static func pick(_ entries: [RadioFrontierEntry], count: Int, preferUnlinked: Bool) -> [String] {
        guard count > 0 else { return [] }
        let ranked = entries.sorted { lhs, rhs in
            lhs.weight == rhs.weight ? lhs.id < rhs.id : lhs.weight > rhs.weight
        }
        guard preferUnlinked else { return ranked.prefix(count).map(\.id) }
        let unlinked = ranked.filter { !$0.linked }
        let linked = ranked.filter(\.linked)
        return (unlinked + linked).prefix(count).map(\.id)
    }
}
