import Foundation

enum ReferenceLabError: Error { case assertion }
@main struct LibraryReferencesLab {
    static let now = Date(timeIntervalSince1970:1000)
    static func song(_ id:String = "deezer:track:9") -> SongEntity {
        var row = SongEntity.merging(existing:nil,id:id,title:"GANG GANG",artistName:"JACKBOYS, Sheck Wes",
            albumName:"JACKBOYS",duration:240,thumbnailUrl:nil,isExplicit:true)
        row.createDate = now
        row.modifyDate = now
        return row
    }
    static func playlist(id:String = "local-playlist-1", browse:String? = nil, editable:Bool = true, sync:Bool = false) -> PlaylistEntity {
        .init(id:id,browseId:browse,name:"My playlist",thumbnailUrl:nil,isEditable:editable,
              bookmarkedAt:now,remoteSongCount:nil,isAutoSync:sync)
    }
    static func download(id:String = "deezer:track:9", path:String) -> DownloadedTrackEntity {
        .init(id:id,title:"GANG GANG",artist:"JACKBOYS",duration:240,thumbnailUrl:nil,
              localPath:path,downloadedAt:now)
    }
    static func check(_ ok:Bool) throws { guard ok else { throw ReferenceLabError.assertion } }
    static func test(_ name:String,_ body:() throws -> Void) throws {
        do { try body(); print("PASS \(name)") }
        catch { print("FAIL \(name): \(error)"); throw error }
    }
    static func rejects(_ expected:DeezerLibraryReferenceError,_ body:() throws -> Void) throws {
        do { try body(); throw ReferenceLabError.assertion }
        catch let error as DeezerLibraryReferenceError { try check(error == expected) }
    }
    static func main() {
        do {
            try test("local membership keeps canonical track and playlist IDs") {
                let map = try DeezerLibraryReferences.membership(song:song(),playlist:playlist(),position:4)
                try check(map.id == nil && map.playlistId == "local-playlist-1" &&
                    map.songId == "deezer:track:9" && map.position == 4 && map.setVideoId == nil)
            }
            try test("remote and synchronized collections cannot be locally edited by this bridge") {
                let cases = [playlist(id:"deezer:playlist:9"),playlist(id:"spotify:playlist:abc"),
                    playlist(browse:"remote"),playlist(editable:false),playlist(sync:true),playlist(id:"")]
                for p in cases {
                    try rejects(.invalidPlaylist) { _ = try DeezerLibraryReferences.membership(song:song(),playlist:p,position:0) }
                }
            }
            try test("position must be nonnegative") {
                try rejects(.invalidPosition) { _ = try DeezerLibraryReferences.membership(song:song(),playlist:playlist(),position:-1) }
            }
            try test("different editions preserve separate membership keys") {
                let a = try DeezerLibraryReferences.membership(song:song(),playlist:playlist(),position:0)
                let b = try DeezerLibraryReferences.membership(song:song("deezer:track:10"),playlist:playlist(),position:1)
                try check(a.songId != b.songId && a.playlistId == b.playlistId)
            }
            try test("real filename policy roundtrips canonical 64 bit ID") {
                let row = song("deezer:track:3457399831")
                let name = try DeezerLibraryReferences.filename(song:row,fileExtension:"FLAC")
                try check(LocalAudioFilePolicy.videoId(from:name) == row.id && name.hasSuffix(".flac"))
                try DeezerLibraryReferences.validateReference(download(id:row.id,path:name),song:row)
            }
            try test("title sanitation does not change encoded key") {
                var row = song(); row.title = "a/b\\c:\ntrack"
                let name = try DeezerLibraryReferences.filename(song:row,fileExtension:"m4a")
                try check(!name.contains("/") && !name.contains("\\") && !name.contains("\n"))
                try check(LocalAudioFilePolicy.videoId(from:name) == row.id)
            }
            try test("invalid extension cannot create a path") {
                for ext in ["../flac","exe","flac/other",""] {
                    try rejects(.invalidFilename) { _ = try DeezerLibraryReferences.filename(song:song(),fileExtension:ext) }
                }
            }
            try test("no carrier aliases accepted for download rows") {
                let name = try DeezerLibraryReferences.filename(song:song(),fileExtension:"flac")
                for id in ["addon:opaque","AAAAAAAAAAA","deezer:track:10"] {
                    try rejects(.conflictingDownload) { try DeezerLibraryReferences.validateReference(download(id:id,path:name),song:song()) }
                }
            }
            try test("reject legacy carrier filenames and path traversal") {
                let name = try DeezerLibraryReferences.filename(song:song(),fileExtension:"flac")
                let carrier = LocalAudioFilePolicy.storedFilename(title:"GANG GANG",videoId:"addon:opaque",fileExtension:"flac")
                for bad in [carrier,"../"+name,"/tmp/"+name,"a\\"+name,"https://example.invalid/"+name,"unrelated.flac"] {
                    try rejects(.invalidFilename) { try DeezerLibraryReferences.validateReference(download(path:bad),song:song()) }
                }
            }
            try test("actual entities retain canonical references after Codable roundtrip") {
                let map = try DeezerLibraryReferences.membership(song:song(),playlist:playlist(),position:2)
                let name = try DeezerLibraryReferences.filename(song:song(),fileExtension:"m4a")
                let row = download(path:name)
                let decodedMap = try JSONDecoder().decode(PlaylistSongMap.self,from:JSONEncoder().encode(map))
                let decodedRow = try JSONDecoder().decode(DownloadedTrackEntity.self,from:JSONEncoder().encode(row))
                try check(decodedMap == map && decodedRow == row)
                try DeezerLibraryReferences.validateReference(decodedRow,song:song())
            }
            print("D4.2 PASS: 10/10 cases")
        } catch { print("D4.2 FAIL \(error)"); exit(1) }
    }
}
