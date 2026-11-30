import Foundation

/// Per-song genre rules. Genres come from Apple's per-track catalogue data,
/// so two songs of one artist (or one album) can differ: salsa next to
/// reggaeton is exactly the case this handles.
enum RadioGenrePolicy {
    static let matchBonus = 0.05
    static let mismatchPenalty = 0.12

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

    /// Small score nudge: same genre as the seed helps, a different one
    /// hurts, unknown is neutral.
    static func adjustment(genre: String?, target: String?) -> Double {
        switch matches(genre, target) {
        case true?: return matchBonus
        case false?: return -mismatchPenalty
        case nil: return 0
        }
    }
}
