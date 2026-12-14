import Foundation
import GRDB

// Only logging is substituted; migration and persistence code is unmodified.
enum Log {
    struct Logger: Sendable { func debug(_ message: String) {} }
    static let db = Logger()
}
enum TransactionLabError: Error { case assertion(String) }

@main struct LibraryTransactionsLab {
    static let now = Date(timeIntervalSince1970:1797206400)
    static func database() throws -> DatabaseQueue {
        let queue = try DatabaseQueue()
        var m = DatabaseMigrator()
        m.registerMigration("v1",migrate:DatabaseMigrations.v1)
        m.registerMigration("v2",migrate:DatabaseMigrations.v2)
        m.registerMigration("v3",migrate:DatabaseMigrations.v3)
        m.registerMigration("v4",migrate:DatabaseMigrations.v4)
        m.registerMigration("v5",migrate:DatabaseMigrations.v5)
        m.registerMigration("v6",migrate:DatabaseMigrations.v6)
        m.registerMigration("v7",migrate:DatabaseMigrations.v7)
        m.registerMigration("v8",migrate:DatabaseMigrations.v8)
        m.registerMigration("v9",migrate:DatabaseMigrations.v9)
        m.registerMigration("v10",migrate:DatabaseMigrations.v10)
        m.registerMigration("v11",migrate:DatabaseMigrations.v11)
        m.registerMigration("v12",migrate:DatabaseMigrations.v12)
        try m.migrate(queue)
        return queue
    }
    static func song(_ id: String = "deezer:track:9", liked: Bool = true) -> DeezerLibrarySnapshot.Song {
        .init(id:id,title:"Track",artistLabel:"Artist",albumLabel:"Album",duration:120,
            liked:liked,inLibrary:now,totalPlayTime:200,explicitDisplayFlag:false)
    }
    static func snapshot() -> DeezerLibrarySnapshot {
        .init(version:1,songs:[song(),song("deezer:track:10")],
            playlists:[.init(id:"local-list",name:"Mix")],
            memberships:[.init(playlistID:"local-list",songID:"deezer:track:9",position:0),
                         .init(playlistID:"local-list",songID:"deezer:track:10",position:1)])
    }
    static func existing(_ id: String, episode: Bool = false) -> SongEntity {
        .init(id:id,title:"User title",artistName:"Stored artist",albumName:nil,duration:99,
            thumbnailUrl:nil,liked:false,totalPlayTime:987,inLibrary:nil,libraryAddToken:"",
            libraryRemoveToken:"",isEpisode:episode,isUploaded:false,isVideo:false,
            createDate:now,modifyDate:now,isExplicit:true)
    }
    static func evidence() throws -> DeezerRecordingEvidence {
        let detail = try JSONDecoder().decode(DeezerTrackDetail.self,from:Data(
            #"{"id":9,"title":"Canonical","artist":{"id":2,"name":"Artist"},"duration":120,"explicit_lyrics":false}"#.utf8))
        return try .init(detail:detail,expectedID:9)
    }
    static func check(_ ok: Bool,_ label: String) throws {
        guard ok else { throw TransactionLabError.assertion(label) }
    }
    static func test(_ name: String,_ body: () throws -> Void) throws {
        do { try body(); print("PASS \(name)") }
        catch { print("FAIL \(name): \(error)"); throw error }
    }
    static func main() {
        do {
            try test("actual schema v1-v12 restore and ordered membership") {
                let q = try database()
                let r = try q.write { try DeezerLibraryTransactions.restore(snapshot(),in:$0,now:now) }
                try check(r.insertedSongs == 2 && r.insertedPlaylists == 1 && r.insertedMemberships == 2,"counts")
                try q.read { db in
                    let s = try SongEntity.fetchOne(db,key:"deezer:track:9")
                    let p = try PlaylistEntity.fetchOne(db,key:"local-list")
                    let ids = try String.fetchAll(db,sql:"SELECT song_id FROM playlist_song_map ORDER BY position")
                    try check(s?.liked == true && s?.totalPlayTime == 200 && s?.libraryAddToken == "" && s?.inLibrary == now,"song")
                    try check(p?.isEditable == true && p?.browseId == nil && p?.isAutoSync == false,"playlist")
                    try check(ids == ["deezer:track:9","deezer:track:10"],"order")
                }
            }
            try test("repeated restoration is a no-op") {
                let q = try database()
                _ = try q.write { try DeezerLibraryTransactions.restore(snapshot(),in:$0,now:now) }
                let r = try q.write { try DeezerLibraryTransactions.restore(snapshot(),in:$0,now:now) }
                try check(r == .init(insertedSongs:0,insertedPlaylists:0,insertedMemberships:0,existingSongs:2,existingPlaylists:1),"idempotence")
            }
            try test("existing canonical and unrelated songs unchanged") {
                let q = try database()
                let a = existing("deezer:track:9"), b = existing("spotify:track:abc")
                try q.write { db in try a.insert(db); try b.insert(db) }
                _ = try q.write { try DeezerLibraryTransactions.restore(snapshot(),in:$0,now:now) }
                try q.read { db in
                    let savedA = try SongEntity.fetchOne(db,key:a.id), savedB = try SongEntity.fetchOne(db,key:b.id)
                    try check(savedA == a && savedB == b,"preserve")
                }
            }
            try test("existing playlist and contents never overwritten") {
                let q = try database()
                try q.write { db in
                    try PlaylistEntity(id:"local-list",browseId:"remote",name:"Keep",thumbnailUrl:nil,isEditable:false,
                        bookmarkedAt:now,remoteSongCount:1,isAutoSync:true).insert(db)
                    try existing("AAAAAAAAAAA").insert(db)
                    try PlaylistSongMap(id:nil,playlistId:"local-list",songId:"AAAAAAAAAAA",position:0,setVideoId:"remote").insert(db)
                }
                let r = try q.write { try DeezerLibraryTransactions.restore(snapshot(),in:$0,now:now) }
                try check(r.insertedPlaylists == 0 && r.insertedMemberships == 0,"skip")
                try q.read { db in
                    let p = try PlaylistEntity.fetchOne(db,key:"local-list")
                    let maps = try PlaylistSongMap.fetchAll(db)
                    try check(p?.name == "Keep" && maps.count == 1 && maps[0].songId == "AAAAAAAAAAA" && maps[0].setVideoId == "remote","existing")
                }
            }
            try test("real canonical metadata save preserves user state") {
                let q = try database()
                try q.write { try existing("deezer:track:9").insert($0) }
                let e = try evidence()
                let row = try q.write { try DeezerLibraryTransactions.saveRecording(e,in:$0,now:now.addingTimeInterval(1)) }
                try check(row.title == "Canonical" && row.duration == 120 && row.totalPlayTime == 987 &&
                          !row.liked && !row.isExplicit && row.createDate == now,"merge")
                let actual = try q.read { try SongEntity.fetchOne($0,key:row.id) }
                try check(actual == row,"persisted")
            }
            try test("new canonical recording inserts by canonical key") {
                let q = try database(), e = try evidence()
                let row = try q.write { try DeezerLibraryTransactions.saveRecording(e,in:$0,now:now) }
                try check(row.id == "deezer:track:9" && row.libraryAddToken.isEmpty,"key")
                let actual = try q.read { try SongEntity.fetchOne($0,key:row.id) }
                try check(actual == row,"row")
            }
            try test("conflicting stored nonmusic identity rejected") {
                let q = try database()
                try q.write { try existing("deezer:track:9",episode:true).insert($0) }
                do { _ = try q.write { try DeezerLibraryTransactions.restore(snapshot(),in:$0,now:now) }
                    throw TransactionLabError.assertion("accepted") }
                catch DeezerLibraryIdentityError.invalidIdentity {}
                let count = try q.read { try SongEntity.fetchCount($0) }
                try check(count == 1,"no writes")
            }
            try test("orphan membership cannot silently attach to restored playlist") {
                let q = try database()
                try q.write { try PlaylistSongMap(id:nil,playlistId:"local-list",songId:"foreign",position:0,setVideoId:nil).insert($0) }
                do { _ = try q.write { try DeezerLibraryTransactions.restore(snapshot(),in:$0,now:now) }
                    throw TransactionLabError.assertion("accepted") }
                catch DeezerLibraryTransactionError.orphanMembership {}
                let count = try q.read { try SongEntity.fetchCount($0) }
                try check(count == 0,"no writes")
            }
            try test("real SQLite failure rolls back songs playlists and memberships") {
                let q = try database()
                try q.write { try $0.execute(sql:"CREATE TRIGGER fail_map BEFORE INSERT ON playlist_song_map WHEN NEW.position = 1 BEGIN SELECT RAISE(ABORT, 'fixture'); END") }
                do { _ = try q.write { try DeezerLibraryTransactions.restore(snapshot(),in:$0,now:now) }
                    throw TransactionLabError.assertion("no rollback") }
                catch is DatabaseError {}
                try q.read { db in
                    let s = try SongEntity.fetchCount(db), p = try PlaylistEntity.fetchCount(db), m = try PlaylistSongMap.fetchCount(db)
                    try check(s == 0 && p == 0 && m == 0,"rollback")
                }
            }
            try test("invalid snapshot rejected and transaction required") {
                let q = try database()
                let bad = DeezerLibrarySnapshot(version:2,songs:[],playlists:[],memberships:[])
                do { _ = try q.write { try DeezerLibraryTransactions.restore(bad,in:$0,now:now) }
                    throw TransactionLabError.assertion("invalid") }
                catch DeezerLibrarySnapshotError.unsupportedVersion {}
                do { _ = try q.writeWithoutTransaction { try DeezerLibraryTransactions.restore(snapshot(),in:$0,now:now) }
                    throw TransactionLabError.assertion("without transaction") }
                catch DeezerLibraryTransactionError.transactionRequired {}
            }
            print("D5.3A PASS: 10/10 real GRDB groups")
        } catch { print("D5.3A FAIL \(error)"); exit(1) }
    }
}
