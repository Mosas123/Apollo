import Foundation

/// Per-song genre rules. Genres are families of one shared vocabulary
/// (`RadioGenreFamilies`), voted by Apple per track, Deezer per album and
/// MusicBrainz per artist. Two songs of one artist (or one album) can still
/// differ: salsa next to reggaeton is exactly the case this handles.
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

    /// The family of a genre name from any source, or of a stored family id.
    static func family(_ genre: String?) -> RadioGenreFamily? {
        RadioGenreFamilies.classify(genre)
    }

    /// True for the same family, false when the families clash, nil when
    /// either is unknown, one is too coarse to tell ("latin" next to
    /// "tropical") or both blend (rock next to metal).
    static func matches(_ genre: String?, _ target: String?) -> Bool? {
        guard let genre = family(genre), let target = family(target) else { return nil }
        return RadioGenreFamilies.relation(genre, target)
    }

    /// When the seed's own genre is unknown, its artist's songs stand in:
    /// the group at least two of them share, if it is clearly the majority
    /// (60 % of the known ones), narrowed to one family when the songs agree
    /// on it the same way. Returns a family id, or nil.
    static func consensus(_ genres: [String?]) -> String? {
        let known = genres.compactMap(family)
        guard let group = majority(known.map(\.group)) else { return nil }
        let members = known.filter { $0.group == group }
        let precise = members.filter { !$0.isCoarse }.map(\.id)
        if let id = majority(precise) { return id }
        return RadioGenreFamilies.byID[group]?.id ?? members.first?.id
    }

    /// A better target from the seed artist's songs: one when there is none,
    /// or a precise family when the current one is the umbrella of the same
    /// group ("latin" becomes "tropical"). Nil when nothing changes.
    static func adoptedTarget(current: String?, neighbours: String?) -> String? {
        guard let proposed = family(neighbours) else { return nil }
        guard let current = family(current) else { return proposed.id }
        guard current.isCoarse, !proposed.isCoarse, proposed.group == current.group else { return nil }
        return proposed.id
    }

    /// The value at least two entries share, if it is 60 % of them or more.
    private static func majority(_ values: [String]) -> String? {
        guard values.count >= 2 else { return nil }
        var counts: [String: Int] = [:]
        for value in values {
            counts[value, default: 0] += 1
        }
        guard let top = counts.max(by: { $0.value < $1.value || ($0.value == $1.value && $0.key > $1.key) }),
              top.value >= 2,
              Double(top.value) >= Double(values.count) * 0.6 else { return nil }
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
