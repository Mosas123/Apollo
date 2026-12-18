import Foundation

enum ProjectionLabError: Error { case assertion(String) }
func check(_ value: Bool, _ label: String) throws {
    guard value else { throw ProjectionLabError.assertion(label) }
}
func test(_ name: String, _ body: () throws -> Void) throws {
    try body()
    print("PASS \(name)")
}
func track(id: String = "deezer:track:3457399831", source: CatalogSource = .deezer,
           artistID: String = "deezer:artist:4495513", albumID: String = "deezer:album:787248701",
           duration: Int = 238000) -> CatalogTrack {
    CatalogTrack(id: id, source: source, title: "DUMBO",
                 artists: [CatalogArtist(id: artistID, name: "Travis Scott", artworkURL: nil)],
                 album: CatalogAlbumRef(id: albumID, title: "JACKBOYS 2", artworkURL: nil),
                 durationMS: duration, isrc: "USSM12503074",
                 artworkURL: URL(string: "https://example.invalid/cover.jpg"), externalURL: nil, isExplicit: true)
}
func expectInvalid(_ run: () throws -> Void) throws {
    do { try run(); throw ProjectionLabError.assertion("accepted invalid input") }
    catch CatalogError.invalidResponse {}
}
@main struct ProjectionLab {
    static func main() {
        do {
            try test("song identity and audio intent retained") {
                let s = try DeezerCatalogueUIMapper.song(from: track())
                try check(s.videoId == "deezer:track:3457399831" && s.catalogID == s.videoId && s.isrc == "USSM12503074", "identity")
                try check(s.recordingPreference == .albumAudio && s.contentKind == .music && s.isVideo == false, "intent")
                try check(s.albumId == "deezer:album:787248701" && s.artists.first?.id == "deezer:artist:4495513" && s.duration == 238 && s.isExplicit, "metadata")
            }
            try test("explicit classification is separate from conservative filter") {
                for classification in [true, false, nil] as [Bool?] {
                    var native = track()
                    native.explicitClassification = classification
                    let song = try DeezerCatalogueUIMapper.song(from: native)
                    try check(song.isExplicit, "existing conservative flag preserved")
                    try check(song.explicitClassification == classification, "classification preserved")
                    try check(song.showsExplicitBadge == (classification == true), "badge only on confirmed explicit")
                    try check(song.videoId == native.id && song.catalogID == native.id, "identity unchanged")
                    let decoded = try JSONDecoder().decode(SongItem.self, from: JSONEncoder().encode(song))
                    try check(decoded.showsExplicitBadge == song.showsExplicitBadge, "queue round trip")
                    var old = try JSONSerialization.jsonObject(with: JSONEncoder().encode(song)) as! [String: Any]
                    old.removeValue(forKey: "explicitClassification")
                    let restored = try JSONDecoder().decode(SongItem.self, from: JSONSerialization.data(withJSONObject: old))
                    try check(restored.explicitClassification == nil && !restored.showsExplicitBadge, "legacy unknown")
                }
            }
            try test("all four sections preserve type and identity") {
                var r = CatalogSearchResults()
                r.tracks = [track()]
                r.albums = [CatalogAlbum(id: "deezer:album:42", source: .deezer, title: "A", artists: [], releaseDate: "2025-01-01", artworkURL: nil, externalURL: nil)]
                r.artists = [CatalogArtist(id: "deezer:artist:42", name: "R", artworkURL: nil)]
                r.playlists = [CatalogPlaylist(id: "deezer:playlist:42", source: .deezer, title: "P", owner: "Curator", artworkURL: nil, externalURL: nil)]
                let sections = try DeezerCatalogueUIMapper.searchSections(from: r)
                try check(sections.map(\.title) == ["Songs","Albums","Artists","Playlists"], "section titles")
                try check(sections.flatMap(\.items).map(\.id) == ["deezer:track:3457399831","deezer:album:42","deezer:artist:42","deezer:playlist:42"], "IDs")
                guard case .album(let a) = sections[1].items[0], case .playlist(let p) = sections[3].items[0] else { throw ProjectionLabError.assertion("type") }
                try check(a.year == 2025 && !a.isAudiobook && p.author == "Curator", "metadata")
            }
            try test("mixed or foreign source rejected") {
                try expectInvalid { _ = try DeezerCatalogueUIMapper.song(from: track(source: .apple)) }
                try expectInvalid { _ = try DeezerCatalogueUIMapper.song(from: track(id: "other:track:42")) }
            }
            try test("wrong entity types and malformed IDs rejected") {
                for id in ["deezer:album:42","deezer:track:0","deezer:track:01","deezer:track:9223372036854775808","deezer:track:42:1"] {
                    try expectInvalid { _ = try DeezerCatalogueUIMapper.song(from: track(id: id)) }
                }
                try expectInvalid { _ = try DeezerCatalogueUIMapper.song(from: track(artistID: "deezer:track:42")) }
                try expectInvalid { _ = try DeezerCatalogueUIMapper.song(from: track(albumID: "deezer:artist:42")) }
            }
            try test("missing duration remains unknown zero and negatives rejected") {
                let s = try DeezerCatalogueUIMapper.song(from: track(duration: 0))
                try check(s.duration == 0, "unknown")
                try expectInvalid { _ = try DeezerCatalogueUIMapper.song(from: track(duration: -1)) }
            }
            try test("empty sections omitted") {
                let sections = try DeezerCatalogueUIMapper.searchSections(from: CatalogSearchResults())
                try check(sections.isEmpty, "empty")
            }
            try test("nonmusic cannot be silently discarded") {
                var r = CatalogSearchResults()
                r.podcasts = [CatalogPodcast(id: "podcast:1", source: .deezer, title: "P", author: nil, artworkURL: nil, externalURL: nil)]
                do { _ = try DeezerCatalogueUIMapper.searchSections(from: r); throw ProjectionLabError.assertion("accepted") }
                catch CatalogError.unsupported {}
            }
            print("D2.0D PASS: 8/8 cases")
        } catch {
            print("D2.0D FAIL: \(error)")
            exit(1)
        }
    }
}
