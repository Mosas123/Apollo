import Foundation

// Minimal provider fixtures for the extracted registry method.
struct SongItem: Sendable {
    struct Artist: Sendable { let name: String }
    let title: String
    let artists: [Artist]
    let duration: Int
    let isExplicit: Bool
    let isVideo: Bool?
}
enum MusicCatalogSource: Sendable { case jiosaavn, audius, qobuz, addon }
struct AudioCandidate: Sendable {
    let song: SongItem
    let source: MusicCatalogSource
    let isrc: String?
    let score: Double
}
@MainActor
protocol AudioProvider {
    func search(_ query: AudioQuery) async -> [AudioCandidate]
}
struct FixtureProvider: AudioProvider {
    let candidates: [AudioCandidate]
    func search(_ query: AudioQuery) async -> [AudioCandidate] { candidates }
}

@main
struct SpotifyFallbackChecks {
    @MainActor static func main() async {
        func song(_ artists: [String], title: String = "Track", duration: Int = 200, explicit: Bool = false) -> SongItem {
            SongItem(title: title, artists: artists.map { .init(name: $0) }, duration: duration, isExplicit: explicit, isVideo: false)
        }
        let group = song(["Earth, Wind & Fire"])
        let solo = song(["Artist"])
        let rows: [(String, SongItem, SongItem, String?, String?, Bool, Bool)] = [
            ("whole group", group, group, nil, nil, true, true),
            ("fragment strict", group, song(["Fire"]), nil, nil, true, false),
            ("fragment legacy", group, song(["Fire"]), nil, nil, false, true),
            ("matching ISRC wrong artist", group, song(["Fire"]), "ABC", "ABC", true, false),
            ("different ISRC", solo, solo, "ABC", "DEF", true, false),
            ("same ISRC case insensitive", solo, solo, "ABC", "abc", true, true),
            ("missing candidate ISRC", solo, solo, "ABC", nil, true, true),
            ("secondary credit", song([" ", "Artist"]), solo, nil, nil, true, true),
            ("missing performer", song([]), solo, nil, nil, true, false),
            ("wrong duration", solo, song(["Artist"], duration: 300), nil, nil, true, false),
            ("wrong recording", solo, song(["Artist"], title: "Track (Live)"), nil, nil, true, false),
            ("wrong explicit", song(["Artist"], explicit: true), song(["Artist"], title: "Track (Clean)"), nil, nil, true, false),
            ("unknown aggregate", song(["Artist FEAT. Second"]), song(["Second"]), nil, nil, true, false),
            ("third collaborator", song(["First","Second","Artist"]), solo, nil, nil, true, true)
        ]
        for (name, wanted, carrier, isrc, candidateISRC, strict, expected) in rows {
            let registry = RegistryExtract(providers: [FixtureProvider(candidates: [
                AudioCandidate(song: carrier, source: .qobuz, isrc: candidateISRC, score: 0)
            ])])
            let result = await registry.bestCandidate(for: wanted, isrc: isrc, strictSpotifyCredits: strict)
            precondition((result != nil) == expected, "Fallback mismatch: \(name)")
        }
        precondition(AudioQuery(song: song([" ", "Artist"]), isrc: nil).artist == "Artist")
        precondition(AudioQuery(song: song(["Earth, Wind & Fire"]), isrc: nil).artist == "Earth, Wind & Fire")
        let empty = await RegistryExtract(providers: []).bestCandidate(for: solo, isrc: nil, strictSpotifyCredits: true)
        precondition(empty == nil)
        print("SPOTIFY_FALLBACK_PRODUCTION_PASS cases=\(rows.count + 3)")
    }
}
