import Foundation

enum DetailLabFailure: Error { case assertion(String) }
func verify(_ value: Bool, _ label: String) throws {
    guard value else { throw DetailLabFailure.assertion(label) }
}
func parse<T: DeezerDetailEntity>(_ type: T.Type, _ json: String, id: Int64 = 42) throws -> T {
    try DeezerDetailParser.parse(type, data: Data(json.utf8), expectedID: id)
}
func expect<T: DeezerDetailEntity>(_ type: T.Type, _ json: String, _ expected: DeezerDetailError, id: Int64 = 42) throws {
    do {
        _ = try parse(type, json, id: id)
        throw DetailLabFailure.assertion("missing error")
    } catch let error as DeezerDetailError {
        try verify(error == expected, "expected \(expected), got \(error)")
    }
}

@main struct DetailLab {
    @MainActor static func test(_ name: String, _ body: @MainActor () async throws -> Void) async throws {
        try await body()
        print("PASS \(name)")
    }

    static func main() async {
        do {
            try await test("track detail and contributor roles") {
                let t = try parse(DeezerTrackDetail.self, #"{"id":3457399831,"title":"DUMBO","title_version":"","isrc":"USSM12503074","duration":238,"readable":true,"explicit_lyrics":true,"artist":{"id":4495513,"name":"Travis Scott"},"album":{"id":787248701,"title":"JACKBOYS 2"},"contributors":[{"id":4495513,"name":"Travis Scott","role":"Main"},{"id":2,"name":"Example Artist","role":"Featured"}],"track_position":2,"disk_number":1}"#, id: 3457399831)
                try verify(t.durationMS == 238000 && t.isrc == "USSM12503074" && t.contributors?.count == 2 && t.contributors?.last?.role == "Featured" && t.trackPosition == 2 && t.diskNumber == 1 && t.album?.id == 787248701 && t.explicitLyrics == true && t.readable == true, "track")
            }
            try await test("album detail and sparse track rows") {
                let a = try parse(DeezerCatalogueAlbumDetail.self, #"{"id":42,"title":"Album","upc":"001234567890","release_date":"2025-01-01","label":"Label","artist":{"id":1,"name":"Artist"},"genres":{"data":[{"id":0,"name":"All"},{"id":152,"name":"Rock"}]},"tracks":{"data":[{"id":9,"title":"One","duration":120},{"id":10,"title":"Two","track_position":2,"disk_number":1}],"total":12}}"#)
                try verify(a.upc == "001234567890" && a.label == "Label" && a.genres?.data.count == 2 && a.tracks?.total == 12 && a.tracks?.data.map(\.id) == [9,10] && a.tracks?.data.first?.album == nil && a.tracks?.data.first?.artist == nil, "album")
            }
            try await test("artist detail") {
                let a = try parse(DeezerArtistDetail.self, #"{"id":42,"name":"Artist","nb_album":5,"nb_fan":100,"picture_xl":"https://example.invalid/a.jpg"}"#)
                try verify(a.albumCount == 5 && a.fanCount == 100 && a.pictureXL != nil, "artist")
            }
            try await test("playlist order and repeated tracks preserved") {
                let p = try parse(DeezerPlaylistDetail.self, #"{"id":42,"title":"Mix","public":true,"nb_tracks":3,"tracks":{"data":[{"id":9,"title":"One"},{"id":10,"title":"Two"},{"id":9,"title":"One"}]}}"#)
                try verify(p.isPublic == true && p.trackCount == 3 && p.tracks?.data.map(\.id) == [9,10,9], "playlist")
            }
            try await test("missing and empty relation lists stay distinct") {
                let a = try parse(DeezerCatalogueAlbumDetail.self, #"{"id":42,"title":"Album"}"#)
                let b = try parse(DeezerCatalogueAlbumDetail.self, #"{"id":42,"title":"Album","tracks":{"data":[]},"contributors":[]}"#)
                try verify(a.tracks == nil && a.contributors == nil && b.tracks?.data.isEmpty == true && b.contributors?.isEmpty == true, "optional")
            }
            try await test("identity mismatch rejected") {
                try expect(DeezerArtistDetail.self, #"{"id":43,"name":"Wrong"}"#, .identityMismatch)
            }
            try await test("invalid identities and names rejected") {
                try expect(DeezerArtistDetail.self, #"{"id":0,"name":"Artist"}"#, .invalidEntity)
                try expect(DeezerPlaylistDetail.self, #"{"id":42,"title":" "}"#, .invalidEntity)
            }
            try await test("invalid contributor and nested row rejected") {
                try expect(DeezerTrackDetail.self, #"{"id":42,"title":"T","artist":{"id":1,"name":"A"},"contributors":[{"id":0,"name":"B"}]}"#, .invalidEntity)
                try expect(DeezerCatalogueAlbumDetail.self, #"{"id":42,"title":"A","tracks":{"data":[{"id":9,"title":"T","duration":-1}]}}"#, .invalidEntity)
            }
            try await test("duration overflow and position rejected") {
                try expect(DeezerTrackDetail.self, "{\"id\":42,\"title\":\"T\",\"artist\":{\"id\":1,\"name\":\"A\"},\"duration\":\(Int.max)}", .invalidEntity)
                try expect(DeezerTrackDetail.self, #"{"id":42,"title":"T","artist":{"id":1,"name":"A"},"disk_number":0}"#, .invalidEntity)
            }
            try await test("invalid totals and counts") {
                try expect(DeezerArtistDetail.self, #"{"id":42,"name":"A","nb_fan":-1}"#, .invalidEntity)
                try expect(DeezerPlaylistDetail.self, #"{"id":42,"title":"A","tracks":{"data":[],"total":-1}}"#, .invalidEntity)
            }
            try await test("API errors precede entity validation") {
                try expect(DeezerTrackDetail.self, #"{"error":{"code":50},"id":"bad"}"#, .api(code: 50))
                try expect(DeezerArtistDetail.self, #"{"error":{"message":"unavailable"}}"#, .api(code: nil))
            }
            try await test("malformed JSON and types rejected") {
                try expect(DeezerCatalogueAlbumDetail.self, "<html>", .malformed)
                try expect(DeezerCatalogueAlbumDetail.self, #"{"error":null,"id":42,"title":"A"}"#, .malformed)
                try expect(DeezerPlaylistDetail.self, #"{"id":"42","title":"A"}"#, .malformed)
            }
            try await test("oversized payload rejected") {
                do {
                    _ = try DeezerDetailParser.parse(DeezerArtistDetail.self, data: Data(repeating: 32, count: 2_000_001), expectedID: 42)
                    throw DetailLabFailure.assertion("accepted")
                } catch let e as DeezerDetailError { try verify(e == .oversized, "size") }
            }
            try await test("typed detail dispatch") {
                let client = DeezerCatalogueDetails { request in
                    let body: String
                    switch request.url?.path {
                    case "/track/42": body = #"{"id":42,"title":"T","artist":{"id":1,"name":"A"}}"#
                    case "/album/42": body = #"{"id":42,"title":"A"}"#
                    case "/artist/42": body = #"{"id":42,"name":"R"}"#
                    case "/playlist/42": body = #"{"id":42,"title":"P"}"#
                    default: throw DetailLabFailure.assertion("route")
                    }
                    return DeezerHTTPPayload(status: 200, mimeType: "application/json", body: Data(body.utf8))
                }
                let t = try await client.detail(DeezerTrackDetail.self, id: 42)
                let a = try await client.detail(DeezerCatalogueAlbumDetail.self, id: 42)
                let r = try await client.detail(DeezerArtistDetail.self, id: 42)
                let p = try await client.detail(DeezerPlaylistDetail.self, id: 42)
                try verify(t.title == "T" && a.title == "A" && r.name == "R" && p.title == "P", "dispatch")
            }
            try await test("HTTP denial preserved and invalid ID not sent") {
                let denied = DeezerCatalogueDetails { _ in DeezerHTTPPayload(status: 403, mimeType: "text/html", body: Data()) }
                do { _ = try await denied.detail(DeezerArtistDetail.self, id: 42); throw DetailLabFailure.assertion("accepted") }
                catch let e as DeezerHTTPError { try verify(e == .http(403), "403") }
                let invalid = DeezerCatalogueDetails { _ in throw DetailLabFailure.assertion("exchange") }
                do { _ = try await invalid.detail(DeezerArtistDetail.self, id: 0); throw DetailLabFailure.assertion("accepted") }
                catch let e as DeezerRouteError { try verify(e == .invalidID, "id") }
            }
            print("D1.6 PASS: 15/15 cases")
        } catch {
            print("D1.6 FAIL: \(error)")
            exit(1)
        }
    }
}
