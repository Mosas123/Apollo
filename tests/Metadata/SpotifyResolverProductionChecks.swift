import Foundation

// Minimal shape for the extracted, unmodified production bestCandidate method.
// This is not the full app's SongItem or logger.
struct SongItem {
    struct Artist { let name: String }
    let videoId: String
    let title: String
    let artists: [Artist]
    let duration: Int
    let isExplicit: Bool
    let isVideo: Bool?
}
enum Log {
    struct Logger { func info(_ message: String) {} }
    static let searchView = Logger()
}

@main
struct SpotifyResolverProductionChecks {
    static func main() {
        func song(_ id: String, _ artists: [String], title: String = "Track", duration: Int = 200, explicit: Bool = false, video: Bool = false) -> SongItem {
            SongItem(videoId: id, title: title, artists: artists.map { .init(name: $0) }, duration: duration, isExplicit: explicit, isVideo: video)
        }
        let primary = song("wanted", ["Artist", "Collaborator"])
        let blank = song("wanted", [" ", "Collaborator"])
        let good = song("good", ["Artist"])
        let secondary = song("secondary", ["Collaborator"])
        let wrong = song("wrong", ["Stranger"])
        let cases: [(String, SongItem, [SongItem], String?)] = [
            ("primary", primary, [good], "good"),
            ("secondary", primary, [secondary], "secondary"),
            ("blank primary valid secondary", blank, [secondary], "secondary"),
            ("blank primary wrong performer", blank, [wrong], nil),
            ("blank primary missing candidate credits", blank, [song("empty", [])], nil),
            ("blank primary mixed candidates", blank, [wrong, secondary], "secondary"),
            ("missing wanted credits", song("wanted", []), [good], nil),
            ("all blank wanted", song("wanted", [" ", ""]), [good], nil),
            ("wrong performer", primary, [wrong], nil),
            ("remix mismatch", primary, [song("remix", ["Artist"], title: "Track (Remix)")], nil),
            ("live mismatch", primary, [song("live", ["Artist"], title: "Track (Live)")], nil),
            ("clean mismatch", song("wanted", ["Artist"], explicit: true), [song("clean", ["Artist"], title: "Track (Clean)")], nil),
            ("explicit mismatch", primary, [song("explicit", ["Artist"], title: "Track (Explicit)")], nil),
            ("wrong title", primary, [song("wrongtitle", ["Artist"], title: "Other")], nil),
            ("duration mismatch", primary, [song("long", ["Artist"], duration: 300)], nil),
            ("video duration mismatch", primary, [song("video", ["Artist"], duration: 215, video: true)], nil),
            ("partial unknown duration", primary, [song("partial", ["Artist"], title: "Track extra", duration: 0)], nil),
            ("prefer primary", primary, [secondary, good], "good"),
            ("prefer closest duration", primary, [song("far", ["Artist"], duration: 215), good], "good"),
            ("empty candidates", primary, [], nil)
        ]
        for (name, wanted, candidates, expected) in cases {
            let actual = SpotifyResolverExtract().bestCandidate(for: wanted, in: candidates)?.videoId
            precondition(actual == expected, "Production resolver mismatch: \(name)")
        }
        print("SPOTIFY_RESOLVER_PRODUCTION_PASS cases=\(cases.count)")
        let identityCases: [(String, [String], [String], Bool)] = [
            ("whole group", ["Earth, Wind & Fire"], ["Earth, Wind & Fire"], true),
            ("group fragment", ["Earth, Wind & Fire"], ["Fire"], false),
            ("first fragment", ["Earth, Wind & Fire"], ["Earth"], false),
            ("third collaborator", ["Artist", "Second", "Third"], ["Third"], true),
            ("unknown aggregate", ["Artist FEAT. Second"], ["Second"], false),
            ("unknown aggregate exact", ["Artist FEAT. Second"], ["Artist feat. Second"], true),
            ("topic label", ["Artist"], ["Artist - Topic"], true),
            ("VEVO label", ["Artist"], ["ArtistVEVO"], true),
            ("official artist channel", ["Artist"], ["Artist Official Artist Channel"], true),
            ("accent folding", ["Beyoncé"], ["Beyonce"], true),
            ("substring", ["New Order"], ["New Order UK"], false),
            ("distinct article", ["The Artist"], ["Artist"], false),
            ("catalogue suffix", ["Artist Music"], ["Artist"], false),
            ("unknown candidate aggregate", ["Second"], ["Artist FEAT. Second"], false),
            ("empty credits", [" "], ["Artist"], false)
        ]
        for (name, wanted, candidate, expected) in identityCases {
            let actual = SpotifyResolverExtract().bestCandidate(
                for: song("wanted", wanted), in: [song("carrier", candidate)]
            ) != nil
            precondition(actual == expected, "Spotify identity mismatch: \(name)")
        }
        print("SPOTIFY_IDENTITY_PRODUCTION_PASS cases=\(identityCases.count)")

        let searches: [(String, [String], String?, [String])] = [
            ("whole band", ["Earth, Wind & Fire"], nil, ["Track earth wind fire"]),
            ("three collaborators", ["Artist", "Second", "Third"], "Album", ["Track artist", "Track second", "Track third"]),
            ("bounded four", ["Artist", "Second", "Third", "Fourth"], nil, ["Track artist", "Track second", "Track third"]),
            ("two plus album", ["Artist", "Second"], "Album", ["Track artist", "Track second", "Track artist Album"]),
            ("one plus album", ["Artist"], "Album", ["Track artist", "Track artist Album"]),
            ("empty primary", [" ", "Second"], nil, ["Track second"]),
            ("duplicates", ["Artist", "ARTIST"], nil, ["Track artist"]),
            ("unknown aggregate stays whole", ["Artist FEAT. Second"], nil, ["Track artist feat second"]),
            ("no artists", [], nil, ["Track"])
        ]
        for (name, artists, album, expected) in searches {
            precondition(TextMatch.spotifyCarrierSearchQueries(title: "Track", artists: artists, album: album) == expected, "Spotify search plan mismatch: \(name)")
        }
        precondition(TextMatch.spotifyCarrierSearchQueries(title: " ", artists: ["Artist"], album: nil).isEmpty)
        print("SPOTIFY_QUERY_PRODUCTION_PASS cases=\(searches.count + 1)")

    }
}
