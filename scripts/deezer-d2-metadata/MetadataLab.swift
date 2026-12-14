import Foundation

enum MetadataLabError: Error { case assertion(String) }
func check(_ condition: Bool, _ message: String) throws {
    guard condition else { throw MetadataLabError.assertion(message) }
}
func parseTrack(_ json: String) throws -> DeezerTrackDetail {
    try DeezerDetailParser.parse(DeezerTrackDetail.self, data: Data(json.utf8), expectedID: 9)
}
func parseAlbum(_ json: String) throws -> DeezerCatalogueAlbumDetail {
    try DeezerDetailParser.parse(DeezerCatalogueAlbumDetail.self, data: Data(json.utf8), expectedID: 7)
}
let track = #"{"id":9,"title":"Song (Live)","title_short":"Song","title_version":"Live","isrc":"USSM12503074","duration":240,"readable":false,"rank":45,"release_date":"2025-01-01","bpm":123.5,"gain":-8.25,"available_countries":["US","CO"],"alternative":{"id":10,"title":"Song","isrc":"USSM12503075","readable":true},"explicit_lyrics":true,"explicit_content_lyrics":1,"explicit_content_cover":2,"md5_image":"imagehash","unseen":false,"artist":{"id":2,"name":"Artist"},"contributors":[{"id":2,"name":"Artist","role":"Main"}],"preview":"https://example.invalid/preview.mp3"}"#
let album = #"{"id":7,"title":"Album","upc":"0602445790098","label":"Label","release_date":"2025-01-01","record_type":"album","genre_id":132,"nb_tracks":12,"duration":2500,"fans":100,"available":false,"alternative":{"id":8,"title":"Other edition"},"explicit_lyrics":false,"explicit_content_lyrics":0,"explicit_content_cover":2,"cover":"https://example.invalid/c.jpg","cover_small":"https://example.invalid/s.jpg","cover_medium":"https://example.invalid/m.jpg","cover_big":"https://example.invalid/b.jpg","cover_xl":"https://example.invalid/x.jpg","md5_image":"imagehash","contributors":[{"id":2,"name":"Artist","role":"Main"}]}"#
actor Recorder {
    private(set) var count = 0
    func hit() { count += 1 }
}

@main struct MetadataLab {
    @MainActor static func test(_ name: String, _ body: @MainActor () async throws -> Void) async throws {
        try await body()
        print("PASS \(name)")
    }
    static func main() async {
        do {
            try await test("track version and identity fields preserved") {
                let t = try parseTrack(track)
                try check(t.titleShort == "Song" && t.titleVersion == "Live" && t.isrc == "USSM12503074" && t.durationMS == 240000, "identity")
                try check(t.rank == 45 && t.releaseDate == "2025-01-01" && t.contributors?.first?.role == "Main" && t.md5Image == "imagehash", "metadata")
            }
            try await test("tempo and gain remain separate optional metadata") {
                let t = try parseTrack(track)
                try check(t.tempoBPM == 123.5 && t.gain == -8.25, "features")
                let zero = try parseTrack(#"{"id":9,"title":"Song","artist":{"id":2,"name":"Artist"},"bpm":0,"gain":0}"#)
                try check(zero.bpm == 0 && zero.tempoBPM == nil && zero.gain == 0, "zero")
                let absent = try parseTrack(#"{"id":9,"title":"Song","artist":{"id":2,"name":"Artist"}}"#)
                try check(absent.bpm == nil && absent.gain == nil && absent.tempoBPM == nil, "missing")
            }
            try await test("country metadata is tri-state, not audio authorization") {
                let t = try parseTrack(track)
                try check(t.reportedAvailability(country: "us") == true && t.reportedAvailability(country: "GT") == false && t.readable == false, "reported")
                try check(t.reportedAvailability(country: "USA") == nil, "invalid code")
                let absent = try parseTrack(#"{"id":9,"title":"Song","artist":{"id":2,"name":"Artist"}}"#)
                let empty = try parseTrack(#"{"id":9,"title":"Song","artist":{"id":2,"name":"Artist"},"available_countries":[]}"#)
                try check(absent.reportedAvailability(country: "US") == nil && empty.reportedAvailability(country: "US") == false, "unknown versus empty")
            }
            try await test("alternative is only a hint and never replaces original") {
                let t = try parseTrack(track)
                try check(t.id == 9 && t.alternative?.id == 10 && t.alternative?.isrc == "USSM12503075" && t.readable == false, "no substitution")
                let a = try parseAlbum(album)
                try check(a.id == 7 && a.alternative?.id == 8 && a.available == false, "album hint")
            }
            try await test("explicit fields and unknown status remain distinct") {
                let t = try parseTrack(track)
                let a = try parseAlbum(album)
                let missing = try parseTrack(#"{"id":9,"title":"Song","artist":{"id":2,"name":"Artist"}}"#)
                try check(t.explicitLyrics == true && t.explicitContentLyrics == 1 && t.explicitContentCover == 2 && t.unseen == false, "track flags")
                try check(a.explicitLyrics == false && a.explicitContentLyrics == 0 && a.explicitContentCover == 2, "album flags")
                try check(missing.explicitLyrics == nil && missing.explicitContentCover == nil && missing.readable == nil, "unknown")
            }
            try await test("album edition credits artwork and counts retained") {
                let a = try parseAlbum(album)
                try check(a.upc == "0602445790098" && a.label == "Label" && a.recordType == "album" && a.genreID == 132, "edition")
                try check(a.trackCount == 12 && a.duration == 2500 && a.fans == 100 && a.contributors?.first?.role == "Main", "counts")
                try check(a.cover != nil && a.coverSmall != nil && a.coverMedium != nil && a.coverBig != nil && a.coverXL != nil && a.md5Image == "imagehash", "art")
            }
            try await test("invalid optional metadata fails closed") {
                for field in [#""bpm":-1"#,#""rank":-1"#,#""available_countries":["USA"]"#,#""alternative":{"id":0}"#] {
                    let json = "{\"id\":9,\"title\":\"Song\",\"artist\":{\"id\":2,\"name\":\"Artist\"},\(field)}"
                    do { _ = try parseTrack(json); throw MetadataLabError.assertion("invalid accepted") }
                    catch DeezerDetailError.invalidEntity {}
                }
                do { _ = try parseAlbum(#"{"id":7,"title":"Album","nb_tracks":-1}"#); throw MetadataLabError.assertion("negative count") }
                catch DeezerDetailError.invalidEntity {}
            }
            try await test("shared detail cache never follows alternative or preview") {
                let rec = Recorder()
                let client = DeezerUnifiedCatalogue { request in
                    await rec.hit()
                    guard request.url?.path == "/track/9" else { throw MetadataLabError.assertion("unexpected route") }
                    return DeezerHTTPPayload(status: 200, mimeType: "application/json", body: Data(track.utf8))
                }
                for _ in 0..<2 {
                    guard case .track(let t) = try await client.detail(.track, id: 9) else { throw MetadataLabError.assertion("type") }
                    try check(t.id == 9 && t.tempoBPM == 123.5 && t.alternative?.id == 10, "cache")
                }
                let count = await rec.count
                try check(count == 1, "extra requests")
            }
            print("D2.6 PASS: 8/8 cases")
        } catch {
            print("D2.6 FAIL: \(error)")
            exit(1)
        }
    }
}
