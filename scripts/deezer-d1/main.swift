import Foundation

enum TestFailure: Error { case assertion(String) }

func parse(_ json: String) throws -> DeezerTrackPage {
    try DeezerTrackParser.parse(Data(json.utf8))
}
func check(_ condition: Bool, _ message: String) throws {
    guard condition else { throw TestFailure.assertion(message) }
}
func test(_ name: String, _ body: () throws -> Void) throws {
    try body()
    print("PASS \(name)")
}
func expectError(_ json: String, _ expected: DeezerSearchParseError) throws {
    do {
        _ = try parse(json)
        throw TestFailure.assertion("expected \(expected)")
    } catch let error as DeezerSearchParseError {
        try check(error == expected, "expected \(expected), got \(error)")
    }
}
let minimal = #"{"id":3457399831,"title":"Example","artist":{"id":4495513,"name":"Example Artist"}}"#
let observed = #"{"data":[{"id":3457399831,"title":"DUMBO","title_short":"DUMBO","title_version":"","isrc":"USSM12503074","duration":238,"readable":true,"explicit_lyrics":true,"rank":724459,"artist":{"id":4495513,"name":"Travis Scott","picture_xl":"https://example.invalid/artist.jpg"},"album":{"id":787248701,"title":"JACKBOYS 2","cover_xl":"https://example.invalid/album.jpg"},"preview":"ignored","unknown":123}],"total":1}"#
func page(_ track: String) -> String { "{\"data\":[\(track)]}" }

do {
    try test("observed field shape and 64-bit identity") {
        let result = try parse(observed)
        try check(result.tracks.count == 1 && result.total == 1, "page")
        let t = result.tracks[0]
        try check(t.id == 3457399831 && t.qualifiedID == "deezer:track:3457399831", "ID")
        try check(t.isrc == "USSM12503074" && t.durationMS == 238000, "ISRC/duration")
        try check(t.readable == true && t.explicitLyrics == true && t.rank == 724459, "flags")
        try check(t.titleShort == "DUMBO" && t.titleVersion == "", "version")
        try check(t.artist.id == 4495513 && t.artist.pictureXL != nil && t.album?.id == 787248701 && t.album?.coverXL != nil, "relations")
    }
    try test("missing optional fields stay unknown") {
        let t = try parse(page(minimal)).tracks[0]
        try check(t.isrc == nil && t.durationMS == nil && t.readable == nil && t.explicitLyrics == nil && t.album == nil, "unknown values")
    }
    try test("explicit false and unreadable remain distinct") {
        let t = try parse(page(String(minimal.dropLast()) + #","readable":false,"explicit_lyrics":false}"#)).tracks[0]
        try check(t.readable == false && t.explicitLyrics == false, "false flags")
    }
    try test("empty page") { try check(try parse(#"{"data":[],"total":0}"#).tracks.isEmpty, "empty") }
    try test("API error precedence") { try expectError(#"{"error":{"code":50},"data":"bad"}"#, .api(code: 50)) }
    try test("API error without code") { try expectError(#"{"error":{"message":"unavailable"}}"#, .api(code: nil)) }
    try test("invalid error envelope") { try expectError(#"{"error":null,"data":[]}"#, .malformed) }
    try test("invalid JSON") { try expectError("<html>", .malformed) }
    try test("missing data") { try expectError(#"{"total":0}"#, .malformed) }
    try test("wrong data type") { try expectError(#"{"data":{}}"#, .malformed) }
    try test("negative total") { try expectError(#"{"data":[],"total":-1}"#, .malformed) }
    try test("invalid track identity") { try expectError(page(minimal.replacingOccurrences(of: "3457399831", with: "0")), .invalidTrack(index: 0)) }
    try test("invalid artist identity") { try expectError(page(minimal.replacingOccurrences(of: "4495513", with: "0")), .invalidTrack(index: 0)) }
    try test("blank track title") { try expectError(page(minimal.replacingOccurrences(of: #""Example""#, with: #"" ""#)), .invalidTrack(index: 0)) }
    try test("negative duration") { try expectError(page(String(minimal.dropLast()) + #","duration":-1}"#), .invalidTrack(index: 0)) }
    try test("duration overflow") { try expectError(page(String(minimal.dropLast()) + ",\"duration\":\(Int.max)}"), .invalidTrack(index: 0)) }
    try test("wrong scalar type") { try expectError(page(minimal.replacingOccurrences(of: "3457399831", with: #""3457399831""#)), .malformed) }
    try test("oversized response") {
        do {
            _ = try DeezerTrackParser.parse(Data(repeating: 32, count: 2_000_001))
            throw TestFailure.assertion("expected size error")
        } catch let e as DeezerSearchParseError {
            try check(e == .oversized, "size error")
        }
    }
    print("D1.1 PASS: 18/18 cases")
} catch {
    print("D1.1 FAIL: \(error)")
    exit(1)
}
