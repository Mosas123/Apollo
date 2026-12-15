import Foundation

enum LibraryLabError: Error { case assertion }
@main struct LibraryIdentityLab {
    static let now = Date(timeIntervalSince1970: 1000)
    static func evidence(id:Int64 = 9, explicit:Bool? = true, duration:Int? = 240, title:String = "GANG GANG") throws -> DeezerRecordingEvidence {
        var data: [String:Any] = [
            "id":id,"title":title,"isrc":"USSM12503074","artist":["id":2,"name":"JACKBOYS"],
            "album":["id":7,"title":"JACKBOYS","cover_xl":"https://example.invalid/cover.jpg"],
            "contributors":[["id":3,"name":"Sheck Wes","role":"Featured"]]
        ]
        if let explicit { data["explicit_lyrics"] = explicit }
        if let duration { data["duration"] = duration }
        let detail = try DeezerDetailParser.parse(DeezerTrackDetail.self,
            data:JSONSerialization.data(withJSONObject:data),expectedID:id)
        return try DeezerRecordingEvidence(detail:detail,expectedID:id)
    }
    static func check(_ ok:Bool) throws { guard ok else { throw LibraryLabError.assertion } }
    static func test(_ name:String,_ body:() throws -> Void) throws {
        do { try body(); print("PASS \(name)") }
        catch { print("FAIL \(name): \(error)"); throw error }
    }
    static func rejects(_ error:DeezerLibraryIdentityError,_ body:() throws -> Void) throws {
        do { try body(); throw LibraryLabError.assertion }
        catch let e as DeezerLibraryIdentityError { try check(e == error) }
    }
    static func main() {
        do {
            try test("fresh row uses canonical catalogue key and no carrier") {
                let e = try evidence()
                let row = try DeezerLibraryIdentity.songRow(from:e,now:now)
                try check(row.id == "deezer:track:9" && row.title == "GANG GANG")
                try check(row.artistName == "JACKBOYS, Sheck Wes" && row.albumName == "JACKBOYS")
                try check(row.duration == 240 && row.isExplicit && !row.liked && row.inLibrary == nil)
                try check(row.createDate == now && row.modifyDate == now)
            }
            try test("same ISRC different editions keep distinct keys") {
                let a = try evidence(), b = try evidence(id:10)
                let x = try DeezerLibraryIdentity.trackKey(a), y = try DeezerLibraryIdentity.trackKey(b)
                try check(a.isrc == b.isrc && x != y)
            }
            try test("64 bit ID survives actual row Codable roundtrip") {
                let e = try evidence(id:3457399831)
                let row = try DeezerLibraryIdentity.songRow(from:e,now:now)
                let decoded = try JSONDecoder().decode(SongEntity.self,from:JSONEncoder().encode(row))
                let seed = try DeezerLibraryIdentity.seed(from:decoded)
                try check(row == decoded && seed.trackID == 3457399831 && seed.catalogueID == row.id)
            }
            try test("existing user state survives canonical metadata refresh") {
                let e = try evidence()
                var old = try DeezerLibraryIdentity.songRow(from:e,now:now)
                old.liked = true; old.inLibrary = now; old.totalPlayTime = 1234
                old.libraryAddToken = "local-add"; old.libraryRemoveToken = "local-remove"
                old.artistName = "Old label"; old.albumName = "Old album"; old.title = "Old title"
                let next = try DeezerLibraryIdentity.songRow(from:e,existing:old,now:now.addingTimeInterval(1))
                try check(next.liked && next.inLibrary == now && next.totalPlayTime == 1234)
                try check(next.libraryAddToken == old.libraryAddToken && next.libraryRemoveToken == old.libraryRemoveToken)
                try check(next.title == e.matchingTitle && next.artistName == "JACKBOYS, Sheck Wes" && next.albumName == "JACKBOYS")
                try check(next.createDate == now && next.modifyDate == now.addingTimeInterval(1))
            }
            try test("known explicit false can correct a stored display flag") {
                let old = try DeezerLibraryIdentity.songRow(from:evidence(),now:now)
                let row = try DeezerLibraryIdentity.songRow(from:evidence(explicit:false),existing:old,now:now)
                try check(!row.isExplicit)
            }
            try test("unknown display values do not erase existing metadata") {
                let old = try DeezerLibraryIdentity.songRow(from:evidence(explicit:false),now:now)
                let e = try evidence(explicit:nil,duration:nil)
                let row = try DeezerLibraryIdentity.songRow(from:e,existing:old,now:now)
                try check(e.explicit == nil && e.durationSeconds == nil && !row.isExplicit && row.duration == old.duration)
            }
            try test("unknown explicit preserves true and defaults conservatively for new rows") {
                let e = try evidence(explicit:nil,duration:nil)
                let old = try DeezerLibraryIdentity.songRow(from:evidence(),now:now)
                let refreshed = try DeezerLibraryIdentity.songRow(from:e,existing:old,now:now)
                let fresh = try DeezerLibraryIdentity.songRow(from:e,now:now)
                try check(e.explicit == nil && refreshed.isExplicit && fresh.isExplicit)
                try check(refreshed.duration == old.duration && fresh.duration == 0)
            }
            try test("legacy or different canonical rows cannot be merged") {
                let e = try evidence()
                var old = try DeezerLibraryIdentity.songRow(from:e,now:now)
                for id in ["retired:track:abc","AAAAAAAAAAA","addon:opaque","deezer:track:10","deezer:track:09"] {
                    old.id = id
                    try rejects(.conflictingStoredRow) { _ = try DeezerLibraryIdentity.songRow(from:e,existing:old,now:now) }
                }
            }
            try test("episode upload and video rows are not overwritten") {
                let e = try evidence()
                let row = try DeezerLibraryIdentity.songRow(from:e,now:now)
                for n in 0..<3 {
                    var old = row
                    if n == 0 { old.isEpisode = true }
                    else if n == 1 { old.isUploaded = true }
                    else { old.isVideo = true }
                    try rejects(.conflictingStoredRow) { _ = try DeezerLibraryIdentity.songRow(from:e,existing:old,now:now) }
                    try rejects(.invalidIdentity) { _ = try DeezerLibraryIdentity.seed(from:old) }
                }
            }
            try test("restored artist label is not split into fake credits") {
                var row = try DeezerLibraryIdentity.songRow(from:evidence(),now:now)
                row.artistName = "Earth, Wind & Fire"
                let seed = try DeezerLibraryIdentity.seed(from:row)
                try check(seed.artistLabel == "Earth, Wind & Fire" && seed.trackID == 9)
            }
            try test("seed rejects noncanonical and negative duration") {
                var row = try DeezerLibraryIdentity.songRow(from:evidence(),now:now)
                for id in ["deezer:album:9","deezer:track:0","retired:track:abc","addon:opaque"] {
                    row.id = id
                    try rejects(.invalidIdentity) { _ = try DeezerLibraryIdentity.seed(from:row) }
                }
                row.id = "deezer:track:9"; row.duration = -1
                try rejects(.invalidIdentity) { _ = try DeezerLibraryIdentity.seed(from:row) }
            }
            print("D4.1 PASS: 11/11 cases")
        } catch { print("D4.1 FAIL \(error)"); exit(1) }
    }
}
