import Foundation

enum SnapshotLabError: Error { case assertion }
@main struct LibrarySnapshotLab {
    static let now = Date(timeIntervalSince1970:1000)
    static func song(_ id:String = "deezer:track:9") -> SongEntity {
        var row = SongEntity.merging(existing:nil,id:id,title:"GANG GANG",artistName:"JACKBOYS, Sheck Wes",
            albumName:"JACKBOYS",duration:240,thumbnailUrl:"https://example.invalid/private?token=secret",
            liked:true,libraryAddToken:"remote-secret",libraryRemoveToken:"remove-secret",isExplicit:true)
        row.inLibrary = now; row.totalPlayTime = 300
        return row
    }
    static func playlist(_ id:String = "local-list", remote:Bool = false) -> PlaylistEntity {
        .init(id:id,browseId:remote ? "remote" : nil,name:"Mix",thumbnailUrl:nil,isEditable:true,
              bookmarkedAt:now,remoteSongCount:nil)
    }
    static func map(_ song:String = "deezer:track:9", list:String = "local-list", pos:Int = 0, token:String? = nil) -> PlaylistSongMap {
        .init(id:1,playlistId:list,songId:song,position:pos,setVideoId:token)
    }
    static func snapshot() throws -> DeezerLibrarySnapshot {
        try DeezerLibrarySnapshotPolicy.make(songs:[song(),song("deezer:track:10")],
            playlists:[playlist()],memberships:[map(),map("deezer:track:10",pos:1)])
    }
    static func check(_ ok:Bool) throws { guard ok else { throw SnapshotLabError.assertion } }
    static func test(_ name:String,_ body:() throws -> Void) throws {
        do { try body(); print("PASS \(name)") }
        catch { print("FAIL \(name): \(error)"); throw error }
    }
    static func rejects(_ error:DeezerLibrarySnapshotError,_ body:() throws -> Void) throws {
        do { try body(); throw SnapshotLabError.assertion }
        catch let e as DeezerLibrarySnapshotError { try check(e == error) }
    }
    static func main() {
        typealias P = DeezerLibrarySnapshotPolicy
        do {
            try test("canonical metadata roundtrip and ordered memberships") {
                let s = try snapshot(), d = try P.encode(s)
                let restored = try P.decode(d)
                try check(s == restored && restored.memberships.map(\.songID) == ["deezer:track:9","deezer:track:10"])
                try check(restored.songs.allSatisfy { $0.liked && $0.totalPlayTime == 300 && $0.inLibrary == now })
            }
            try test("no remote token artwork URL or carrier exported") {
                let d = try P.encode(snapshot())
                let text = String(decoding:d,as:UTF8.self)
                try check(!text.contains("secret") && !text.contains("https:") && !text.contains("addon:"))
            }
            try test("fresh preview references canonical IDs only") {
                let s = try snapshot(), plan = try P.preview(s,existingCanonicalSongIDs:[],existingPlaylistIDs:[])
                try check(plan.songsToInsert.count == 2 && plan.playlistsToInsert.count == 1 && plan.membershipsToInsert.count == 2)
            }
            try test("existing user rows and playlist contents never overwritten") {
                let s = try snapshot(), plan = try P.preview(s,existingCanonicalSongIDs:["deezer:track:9"],existingPlaylistIDs:["local-list"])
                try check(plan.songsToInsert.map(\.id) == ["deezer:track:10"] &&
                    plan.existingSongIDs == ["deezer:track:9"] && plan.existingPlaylistIDs == ["local-list"] &&
                    plan.playlistsToInsert.isEmpty && plan.membershipsToInsert.isEmpty)
            }
            try test("repeated restore becomes no-op preview") {
                let s = try snapshot(), plan = try P.preview(s,existingCanonicalSongIDs:Set(s.songs.map(\.id)),existingPlaylistIDs:Set(s.playlists.map(\.id)))
                try check(plan.songsToInsert.isEmpty && plan.playlistsToInsert.isEmpty && plan.membershipsToInsert.isEmpty)
            }
            try test("missing references rejected") {
                try rejects(.missingReference) { _ = try P.make(songs:[song()],playlists:[playlist()],memberships:[map("deezer:track:10")]) }
                try rejects(.missingReference) { _ = try P.make(songs:[song()],playlists:[],memberships:[map()]) }
            }
            try test("duplicate IDs and positions rejected") {
                try rejects(.duplicateKey) { _ = try P.make(songs:[song(),song()],playlists:[],memberships:[]) }
                try rejects(.duplicateKey) { _ = try P.make(songs:[song(),song("deezer:track:10")],playlists:[playlist()],memberships:[map(),map("deezer:track:10")]) }
                try rejects(.duplicateKey) { _ = try P.make(songs:[song()],playlists:[playlist()],memberships:[map(),map(pos:1)]) }
            }
            try test("remote collection and remote mutation token rejected") {
                try rejects(.invalidRow) { _ = try P.make(songs:[song()],playlists:[playlist(remote:true)],memberships:[]) }
                try rejects(.invalidRow) { _ = try P.make(songs:[song()],playlists:[playlist()],memberships:[map(token:"remote")]) }
            }
            try test("unsupported format and oversize rejected") {
                let s = try snapshot()
                try rejects(.unsupportedVersion) { _ = try P.encode(.init(version:2,songs:s.songs,playlists:s.playlists,memberships:s.memberships)) }
                try rejects(.oversized) { _ = try P.decode(Data(repeating:0,count:P.maxBytes+1)) }
            }
            try test("legacy tracks never silently migrate or alias") {
                do { _ = try P.make(songs:[song("spotify:track:abc")],playlists:[],memberships:[]); throw SnapshotLabError.assertion }
                catch DeezerLibraryIdentityError.invalidIdentity {}
                try rejects(.invalidRow) { _ = try P.preview(snapshot(),existingCanonicalSongIDs:["addon:opaque"],existingPlaylistIDs:[]) }
            }
            print("D4.3 PASS: 10/10 cases")
        } catch { print("D4.3 FAIL \(error)"); exit(1) }
    }
}
