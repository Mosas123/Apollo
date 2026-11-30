import Foundation

/// What a screen asks the recommendation engine for (B4c). The engine
/// gathers candidates from its sources, then applies the same rules for
/// every screen: blocks are law, the memory against repetition, and the
/// radio's variety rules.
struct BrainObjective: Equatable, Sendable {
    /// The shelf for the memory against repetition. Nil when the listener
    /// asked for the list themselves ("Similar to this song").
    var shelf: BrainShelf?
    /// Songs to return when there are enough fresh ones.
    var count: Int
    /// Songs another shelf offered today only come back to reach this.
    var minimum: Int
    var tuning = RadioTuning()
    var opening = RadioOpening.normal
    /// Keys never returned (the seeds themselves).
    var excluding: Set<String> = []
    /// Artists heard just before, so the variety rule spaces them out.
    var recentArtists: [[String]] = []

    /// "Similar to this song": what the listener asked for, spread across
    /// artists, no memory against repetition.
    static func similar(limit: Int) -> BrainObjective {
        BrainObjective(
            shelf: nil,
            count: limit,
            minimum: limit,
            tuning: RadioTuning(discovery: .balanced, variety: .varied)
        )
    }

    /// Daily Discover: songs close to several liked songs, one shelf of 10.
    static let dailyDiscover = BrainObjective(
        shelf: .dailyDiscover,
        count: 10,
        minimum: 10,
        tuning: RadioTuning(discovery: .balanced, variety: .varied)
    )
}

/// The engine's pure part: merging candidates from several sources and
/// choosing what a screen shows.
enum BrainRecommendPolicy {
    /// Bonus for each extra source (or seed) that brings the same song.
    static let consensusBonus = 0.05

    /// One list from many. A song several sources agree on keeps its closest
    /// ring and rises a little; order follows first appearance.
    static func merge(_ lists: [[RadioCandidate]]) -> [RadioCandidate] {
        var order: [String] = []
        var merged: [String: RadioCandidate] = [:]
        var sources: [String: Int] = [:]
        var bestVibe: [String: Double] = [:]
        for list in lists {
            var seenInList = Set<String>()
            for candidate in list where seenInList.insert(candidate.key).inserted {
                sources[candidate.key, default: 0] += 1
                bestVibe[candidate.key] = max(bestVibe[candidate.key] ?? 0, candidate.vibe)
                guard let current = merged[candidate.key] else {
                    order.append(candidate.key)
                    merged[candidate.key] = candidate
                    continue
                }
                if candidate.ring.rawValue < current.ring.rawValue {
                    var closer = candidate
                    closer.coListened = closer.coListened || current.coListened
                    merged[candidate.key] = closer
                } else if candidate.coListened {
                    merged[candidate.key]?.coListened = true
                }
            }
        }
        return order.compactMap { key in
            guard var candidate = merged[key] else { return nil }
            let extra = Double(max((sources[key] ?? 1) - 1, 0))
            candidate.vibe = min((bestVibe[key] ?? candidate.vibe) + consensusBonus * extra, 1)
            return candidate
        }
    }

    /// The candidates a screen shows: never excluded or blocked ones; fresh
    /// ones first with the radio's variety rules; songs another shelf offered
    /// today only to reach the objective's minimum.
    static func choose<R: RandomNumberGenerator>(
        from candidates: [RadioCandidate],
        objective: BrainObjective,
        isBlocked: (RadioCandidate) -> Bool,
        isTired: (RadioCandidate) -> Bool,
        using generator: inout R
    ) -> [RadioCandidate] {
        var picker = RadioPicker(tuning: objective.tuning)
        picker.opening = objective.opening
        picker.used = objective.excluding
        picker.artistHistory = objective.recentArtists
        let allowed = candidates.filter { !objective.excluding.contains($0.key) && !isBlocked($0) }
        let fresh = allowed.filter { !isTired($0) }
        var picks = picker.pick(objective.count, from: fresh, using: &generator)
        if picks.count < objective.minimum {
            picks += picker.pick(objective.minimum - picks.count, from: allowed, using: &generator)
        }
        return picks
    }
}
