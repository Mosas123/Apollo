import Foundation

// S9.3.3.2: characterize existing production helpers, including known gaps.
// Expected false positives/negatives here are observations, not acceptance policy.
@main
struct SpotifyResolverBaselineChecks {
    static func main() {
        let matches: [(String, [String], [String], Bool)] = [
            ("lowercase featured credit", ["Artist feat. Collaborator"], ["Collaborator"], true),
            ("uppercase featured credit lost", ["Artist FEAT. Collaborator"], ["Collaborator"], false),
            ("uppercase featuring lost", ["Artist FEATURING Collaborator"], ["Collaborator"], false),
            ("uppercase x lost", ["Artist X Collaborator"], ["Collaborator"], false),
            ("separate collaborator", ["Artist", "Collaborator"], ["Collaborator"], true),
            ("atomic band fragment accepted", ["Earth, Wind & Fire"], ["Fire"], true),
            ("atomic band exact", ["Earth, Wind & Fire"], ["Earth, Wind & Fire"], true),
            ("unrelated artist", ["Artist", "Collaborator"], ["Stranger"], false),
            ("missing wanted", [], ["Artist"], false),
            ("missing candidate", ["Artist"], [], false),
            ("blank primary valid secondary", [" ", "Collaborator"], ["Collaborator"], true),
            ("blank primary unrelated secondary", [" ", "Collaborator"], ["Stranger"], false),
            ("topic suffix", ["Artist"], ["Artist - Topic"], true),
            ("drake bell", ["Drake"], ["Drake Bell"], false)
        ]
        for (name, wanted, candidate, expected) in matches {
            let actual = TextMatch.sharePerformer(wanted, candidate)
            precondition(actual == expected, "Baseline changed: \(name)")
            print("SPOTIFY_B0_MATCH case=\(name) observed=\(actual)")
        }
        let queries: [(String, [String], String?, [String])] = [
            ("three acts truncated", ["Artist", "Second", "Third"], "Album", ["Track artist", "Track second", "Track artist Album"]),
            ("three acts no album", ["Artist", "Second", "Third"], nil, ["Track artist", "Track second"]),
            ("uppercase feature", ["Artist FEAT. Collaborator"], nil, ["Track artist"]),
            ("atomic band split", ["Earth, Wind & Fire"], nil, ["Track earth", "Track wind"]),
            ("empty primary", [" ", "Collaborator"], nil, ["Track collaborator"]),
            ("duplicates", ["Artist", "Artist"], nil, ["Track artist"]),
            ("no artists title only", [], nil, ["Track"])
        ]
        for (name, artists, album, expected) in queries {
            let actual = TextMatch.carrierSearchQueries(title: "Track", artists: artists, album: album)
            precondition(actual == expected, "Baseline query changed: \(name)")
            print("SPOTIFY_B0_QUERY case=\(name) count=\(actual.count)")
        }
        print("SPOTIFY_RESOLVER_B0_PASS cases=\(matches.count + queries.count)")
    }
}
