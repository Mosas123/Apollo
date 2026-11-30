import Foundation

/// Choosing the seeds of a radio started from several songs (a playlist).
enum RadioSeedSelection {
    static let maximumSeeds = 5

    /// Up to five songs spread across the list, preferring different
    /// artists, so the station reflects the whole playlist and not its first
    /// album. `artists` is one normalised artist key per song, in order.
    /// Returns indices into the list, in list order.
    static func pick(artists: [String], maximum: Int = maximumSeeds) -> [Int] {
        guard !artists.isEmpty, maximum > 0 else { return [] }
        let count = min(maximum, artists.count)
        var chosen: [Int] = []
        var usedArtists = Set<String>()
        // Evenly spaced positions first, each nudged to the nearest song by
        // an artist not chosen yet.
        for slot in 0..<count {
            let target = slot * artists.count / count
            let order = (0..<artists.count).sorted { abs($0 - target) < abs($1 - target) }
            if let index = order.first(where: { !chosen.contains($0) && !usedArtists.contains(artists[$0]) }) {
                chosen.append(index)
                usedArtists.insert(artists[index])
            }
        }
        // A playlist of very few artists may need repeats to reach the count.
        for index in artists.indices where chosen.count < count && !chosen.contains(index) {
            chosen.append(index)
        }
        return chosen.sorted()
    }

    /// The value most seeds share (genre or language), compared through
    /// `normalize`. Ties go to the earliest seed, so the first song wins.
    static func consensus(_ values: [String?], normalize: (String?) -> String?) -> String? {
        var counts: [String: Int] = [:]
        var firstValue: [String: String] = [:]
        var order: [String] = []
        for value in values {
            guard let value, let key = normalize(value) else { continue }
            if counts[key] == nil {
                order.append(key)
                firstValue[key] = value
            }
            counts[key, default: 0] += 1
        }
        let best = order.max { lhs, rhs in
            let left = counts[lhs] ?? 0
            let right = counts[rhs] ?? 0
            if left == right {
                return (order.firstIndex(of: lhs) ?? 0) > (order.firstIndex(of: rhs) ?? 0)
            }
            return left < right
        }
        return best.flatMap { firstValue[$0] }
    }
}
