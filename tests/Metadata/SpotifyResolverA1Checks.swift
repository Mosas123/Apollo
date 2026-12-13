import Foundation

// Experimental only: preserve structured names, split explicit feature markers
// only when the caller actually knows the field is an aggregate.
enum SpotifyCreditA1 {
    enum Origin { case structured, aggregate, unknown }
    static func keys(_ names: [String], origin: Origin) -> [String] {
        var result: [String] = []
        for name in names {
            let parts: [String]
            if origin == .aggregate {
                let separated = name.replacingOccurrences(
                    of: #"\s+(?:featuring|feat\.?|ft\.?)\s+"#,
                    with: "\u{001F}", options: [.regularExpression, .caseInsensitive])
                parts = separated.components(separatedBy: "\u{001F}")
            } else {
                parts = [name]
            }
            for part in parts {
                let key = TextMatch.normalize(TextMatch.queryArtist(part))
                // queryArtist strips feature markers even for structured names;
                // preserve the original if it contains such a marker.
                let atomic = origin != .aggregate && part.range(
                    of: #"\s+(?:featuring|feat\.?|ft\.?)\s+"#,
                    options: [.regularExpression, .caseInsensitive]) != nil
                let final = atomic ? TextMatch.normalize(part) : key
                if !final.isEmpty, !result.contains(final) { result.append(final) }
            }
        }
        return result
    }
    static func shares(_ wanted: [String], _ source: Origin, _ candidate: [String], _ target: Origin) -> Bool {
        !Set(keys(wanted, origin: source)).isDisjoint(with: keys(candidate, origin: target))
    }
    static func queries(title: String, artists: [String], origin: Origin, album: String?) -> [String] {
        let title = TextMatch.queryTitle(title)
        let acts = keys(artists, origin: origin)
        guard !title.isEmpty, !acts.isEmpty else { return [] }
        var result = acts.prefix(3).map { "\(title) \($0)" }
        if result.count < 3, let album = album?.trimmingCharacters(in: .whitespacesAndNewlines), !album.isEmpty {
            let query = "\(title) \(acts[0]) \(album)"
            if !result.contains(query) { result.append(query) }
        }
        return result
    }
}

@main
struct SpotifyResolverA1Checks {
    static func main() {
        typealias O = SpotifyCreditA1.Origin
        let cases: [(String, [String], O, [String], O, Bool)] = [
            ("uppercase feature", ["Artist FEAT. Collaborator"], .aggregate, ["Collaborator"], .structured, true),
            ("uppercase featuring", ["Artist FEATURING Collaborator"], .aggregate, ["Collaborator"], .structured, true),
            ("lowercase feature", ["Artist feat. Collaborator"], .aggregate, ["Collaborator"], .structured, true),
            ("unknown feature not split", ["Artist FEAT. Collaborator"], .unknown, ["Collaborator"], .structured, false),
            ("structured feature not split", ["Artist feat. Collaborator"], .structured, ["Artist"], .structured, false),
            ("atomic group exact", ["Earth, Wind & Fire"], .structured, ["Earth, Wind & Fire"], .structured, true),
            ("atomic group fragment", ["Earth, Wind & Fire"], .structured, ["Fire"], .structured, false),
            ("atomic group first fragment", ["Earth, Wind & Fire"], .structured, ["Earth"], .structured, false),
            ("ambiguous x", ["Artist X Collaborator"], .aggregate, ["Collaborator"], .structured, false),
            ("ambiguous ampersand", ["Artist & Collaborator"], .aggregate, ["Collaborator"], .structured, false),
            ("third collaborator", ["Artist", "Second", "Third"], .structured, ["Third"], .structured, true),
            ("blank first valid second", [" ", "Collaborator"], .structured, ["Collaborator"], .structured, true),
            ("blank first unrelated", [" ", "Collaborator"], .structured, ["Stranger"], .structured, false),
            ("missing wanted", [], .structured, ["Artist"], .structured, false),
            ("missing candidate", ["Artist"], .structured, [], .structured, false),
            ("topic channel", ["Artist"], .structured, ["Artist - Topic"], .unknown, true),
            ("VEVO", ["Artist"], .structured, ["ArtistVEVO"], .unknown, true),
            ("diacritics", ["Beyoncé"], .structured, ["Beyonce"], .structured, true),
            ("unrelated", ["Drake"], .structured, ["Drake Bell"], .structured, false),
            ("long name containment", ["New Order"], .structured, ["New Order UK"], .structured, false)
        ]
        for (name, wanted, source, candidate, target, expected) in cases {
            precondition(SpotifyCreditA1.shares(wanted, source, candidate, target) == expected, "A1 mismatch: \(name)")
        }
        let searches: [(String, [String], O, String?, [String])] = [
            ("third prioritized", ["Artist","Second","Third"], .structured, "Album", ["Track artist","Track second","Track third"]),
            ("one plus album", ["Artist"], .structured, "Album", ["Track artist","Track artist Album"]),
            ("two plus album", ["Artist","Second"], .structured, "Album", ["Track artist","Track second","Track artist Album"]),
            ("atomic group", ["Earth, Wind & Fire"], .structured, nil, ["Track earth wind fire"]),
            ("explicit aggregate", ["Artist FEAT. Collaborator"], .aggregate, nil, ["Track artist","Track collaborator"]),
            ("no artists", [], .structured, nil, []),
            ("duplicates", ["Artist","Artist"], .structured, nil, ["Track artist"]),
            ("bounded", ["A","B","C","D"], .structured, nil, ["Track a","Track b","Track c"])
        ]
        for (name, artists, origin, album, expected) in searches {
            precondition(SpotifyCreditA1.queries(title: "Track", artists: artists, origin: origin, album: album) == expected, "A1 query mismatch: \(name)")
        }
        print("SPOTIFY_RESOLVER_A1_PASS cases=\(cases.count + searches.count)")
    }
}
