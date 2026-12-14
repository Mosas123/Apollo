import Foundation

enum CatalogLabFailure: Error { case assertion(String) }
func verify(_ condition: Bool, _ label: String) throws {
    guard condition else { throw CatalogLabFailure.assertion(label) }
}
func parse<T: DeezerCatalogEntity>(_ type: T.Type, _ json: String) throws -> DeezerCatalogPage<T> {
    try DeezerCatalogPageParser.parse(type, data: Data(json.utf8))
}
func test(_ name: String, _ body: () throws -> Void) throws {
    try body()
    print("PASS \(name)")
}
func expect<T: DeezerCatalogEntity>(_ type: T.Type, _ json: String, _ expected: DeezerCatalogPageError) throws {
    do {
        _ = try parse(type, json)
        throw CatalogLabFailure.assertion("missing error")
    } catch let error as DeezerCatalogPageError {
        try verify(error == expected, "expected \(expected), got \(error)")
    }
}

@main struct CatalogLab {
    static func main() {
        do {
            try test("album complete shape") {
                let p = try parse(DeezerAlbumSearchItem.self, #"{"data":[{"id":787248701,"title":"JACKBOYS 2","artist":{"id":4495513,"name":"Travis Scott"},"cover_xl":"https://example.invalid/a.jpg","nb_tracks":17,"release_date":"2025-07-13","record_type":"album"}],"total":1}"#)
                let a = p.items[0]
                try verify(p.total == 1 && a.qualifiedID == "deezer:album:787248701" && a.artist?.id == 4495513 && a.trackCount == 17 && a.coverXL != nil && a.releaseDate != nil && a.recordType == "album", "album")
            }
            try test("artist 64-bit ID and counts") {
                let a = try parse(DeezerArtistSearchItem.self, #"{"data":[{"id":3457399831,"name":"Artist","picture_xl":"https://example.invalid/a.jpg","nb_album":9,"nb_fan":100}]}"#).items[0]
                try verify(a.qualifiedID == "deezer:artist:3457399831" && a.albumCount == 9 && a.fanCount == 100 && a.pictureXL != nil, "artist")
            }
            try test("playlist shape and creator") {
                let p = try parse(DeezerPlaylistSearchItem.self, #"{"data":[{"id":42,"title":"Mix","public":true,"nb_tracks":20,"creator":{"id":2,"name":"Curator"},"picture_xl":"https://example.invalid/p.jpg"}]}"#).items[0]
                try verify(p.qualifiedID == "deezer:playlist:42" && p.isPublic == true && p.creator?.name == "Curator" && p.trackCount == 20 && p.pictureXL != nil, "playlist")
            }
            try test("optional fields and false flag") {
                let a = try parse(DeezerAlbumSearchItem.self, #"{"data":[{"id":1,"title":"Album"}]}"#).items[0]
                let r = try parse(DeezerArtistSearchItem.self, #"{"data":[{"id":1,"name":"Artist"}]}"#).items[0]
                let p = try parse(DeezerPlaylistSearchItem.self, #"{"data":[{"id":1,"title":"Mix","public":false}]}"#).items[0]
                try verify(a.artist == nil && a.trackCount == nil && r.fanCount == nil && p.creator == nil && p.isPublic == false, "unknown")
                try verify(Set([a.qualifiedID,r.qualifiedID,p.qualifiedID]).count == 3, "namespaces")
            }
            try test("unknown fields ignored and order preserved") {
                let p = try parse(DeezerArtistSearchItem.self, #"{"data":[{"id":2,"name":"B","future":123},{"id":1,"name":"A"}],"next":"https://example.invalid/ignored"}"#)
                try verify(p.items.map(\.id) == [2,1] && p.total == nil, "order")
            }
            try test("empty pages") {
                let p = try parse(DeezerPlaylistSearchItem.self, #"{"data":[],"total":0}"#)
                try verify(p.items.isEmpty && p.total == 0, "empty")
            }
            try test("API error precedes malformed data") {
                try expect(DeezerAlbumSearchItem.self, #"{"error":{"code":50},"data":false}"#, .api(code: 50))
                try expect(DeezerArtistSearchItem.self, #"{"error":{"message":"unavailable"}}"#, .api(code: nil))
            }
            try test("malformed envelopes") {
                try expect(DeezerArtistSearchItem.self, #"{"error":null,"data":[]}"#, .malformed)
                try expect(DeezerArtistSearchItem.self, #"{"total":0}"#, .malformed)
                try expect(DeezerArtistSearchItem.self, "<html>", .malformed)
                try expect(DeezerArtistSearchItem.self, #"{"data":[],"total":-1}"#, .malformed)
            }
            try test("invalid IDs and blank names") {
                try expect(DeezerAlbumSearchItem.self, #"{"data":[{"id":0,"title":"A"}]}"#, .invalidEntity(index: 0))
                try expect(DeezerArtistSearchItem.self, #"{"data":[{"id":1,"name":" "} ]}"#, .invalidEntity(index: 0))
                try expect(DeezerPlaylistSearchItem.self, #"{"data":[{"id":-1,"title":"P"}]}"#, .invalidEntity(index: 0))
            }
            try test("invalid optional metadata") {
                try expect(DeezerAlbumSearchItem.self, #"{"data":[{"id":1,"title":"A","artist":{"id":0,"name":"B"}}]}"#, .invalidEntity(index: 0))
                try expect(DeezerArtistSearchItem.self, #"{"data":[{"id":1,"name":"A","nb_fan":-1}]}"#, .invalidEntity(index: 0))
                try expect(DeezerPlaylistSearchItem.self, #"{"data":[{"id":1,"title":"P","nb_tracks":-1}]}"#, .invalidEntity(index: 0))
            }
            try test("duplicate ID rejected") {
                try expect(DeezerPlaylistSearchItem.self, #"{"data":[{"id":1,"title":"A"},{"id":1,"title":"B"}]}"#, .duplicateID(index: 1))
            }
            try test("wrong scalar types") {
                try expect(DeezerArtistSearchItem.self, #"{"data":[{"id":"1","name":"A"}]}"#, .malformed)
                try expect(DeezerPlaylistSearchItem.self, #"{"data":[{"id":1,"title":"A","public":"yes"}]}"#, .malformed)
            }
            try test("oversized data rejected") {
                do {
                    _ = try DeezerCatalogPageParser.parse(DeezerAlbumSearchItem.self, data: Data(repeating: 32, count: 2_000_001))
                    throw CatalogLabFailure.assertion("missing size error")
                } catch let e as DeezerCatalogPageError { try verify(e == .oversized, "size") }
            }
            print("D1.4 PASS: 13/13 cases")
        } catch {
            print("D1.4 FAIL: \(error)")
            exit(1)
        }
    }
}
