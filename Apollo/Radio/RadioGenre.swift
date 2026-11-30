import Foundation

/// Per-song genre rules. Genres come from Apple's per-track catalogue data,
/// so two songs of one artist (or one album) can differ: salsa next to
/// reggaeton is exactly the case this handles.
enum RadioGenrePolicy {
    static let matchBonus = 0.05
    /// Strong enough that another known genre rarely beats the seed's while
    /// songs of the seed's genre remain, but still not a ban.
    static let mismatchPenalty = 0.3

    static func normalize(_ genre: String?) -> String? {
        guard let genre else { return nil }
        let folded = genre
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return folded.isEmpty ? nil : folded
    }

    /// nil when either genre is unknown.
    static func matches(_ genre: String?, _ target: String?) -> Bool? {
        guard let genre = normalize(genre), let target = normalize(target) else { return nil }
        return genre == target
    }

    /// When the seed's own genre is unknown, its artist's songs stand in:
    /// the genre at least two of them share, if it is clearly the majority
    /// (60 % of the known ones). Nil otherwise.
    static func consensus(_ genres: [String?]) -> String? {
        let known = genres.compactMap(normalize)
        guard known.count >= 2 else { return nil }
        var counts: [String: Int] = [:]
        for genre in known {
            counts[genre, default: 0] += 1
        }
        guard let top = counts.max(by: { $0.value < $1.value || ($0.value == $1.value && $0.key > $1.key) }),
              top.value >= 2,
              Double(top.value) >= Double(known.count) * 0.6 else { return nil }
        return top.key
    }

    /// Score nudge: same genre as the seed helps a little, a different one
    /// hurts a lot, unknown is neutral.
    static func adjustment(genre: String?, target: String?) -> Double {
        switch matches(genre, target) {
        case true?: return matchBonus
        case false?: return -mismatchPenalty
        case nil: return 0
        }
    }
}
