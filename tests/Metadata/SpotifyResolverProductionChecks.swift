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
    }
}
