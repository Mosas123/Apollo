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
        m.registerMigration("v13",migrate:DatabaseMigrations.v13)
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
            try test("v14 reset archives music and preserves podcasts/imports") {
                let queue = try database()
                try queue.write { db in
                    for (id,episode,uploaded) in [("deezer:track:91",0,0),("abcdefghijk",1,0),("local:import",0,1)] {
                        try db.execute(sql:"INSERT INTO song (id,title,duration,create_date,modify_date,is_episode,is_uploaded) VALUES (?, ?, 100, '2026-01-01', '2026-01-01', ?, ?)",arguments:[id,id,episode,uploaded])
                    }
                    try db.execute(sql:"INSERT INTO podcast (id,name) VALUES ('podcast:show','Show')")
                    try db.execute(sql:"INSERT INTO downloaded_track (id,title,artist,duration,local_path,downloaded_at) VALUES ('deezer:track:91','Music','Artist',100,'music.m4a','2026-01-01')")
                    try DatabaseMigrations.v14(db)
                    let remaining = try String.fetchAll(db,sql:"SELECT id FROM song ORDER BY id")
                    let archived = try String.fetchAll(db,sql:"SELECT id FROM r4_music_reset_song")
                    let files = try String.fetchAll(db,sql:"SELECT id FROM r4_music_reset_download")
                    let shows = try String.fetchAll(db,sql:"SELECT id FROM podcast")
                    precondition(remaining == ["abcdefghijk","local:import"])
                    precondition(archived == ["deezer:track:91"] && files == archived)
                    precondition(shows == ["podcast:show"])
                }
            }
            try test("actual schema v1-v13 restore and ordered membership") {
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
            try test("identity cache rebuild preserves existing library rows") {
                let q = try database()
                try q.write { db in
                    try existing("deezer:track:9").insert(db)
                    try db.execute(sql:"ALTER TABLE catalog_identity ADD COLUMN retired_provider_id TEXT")
                    try DatabaseMigrations.v13(db)
                    let columns = try db.columns(in:"catalog_identity").map(\.name)
                    try check(!columns.contains("retired_provider_id") && columns.contains("updated_at"),"clean schema")
                    try check(try SongEntity.fetchOne(db,key:"deezer:track:9") != nil,"library untouched")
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
                let a = existing("deezer:track:9"), b = existing("retired:track:abc")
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
            try test("D5.3B selected playlist export includes complete canonical membership") {
                let q = try database()
                _ = try q.write { try DeezerLibraryTransactions.restore(snapshot(),in:$0,now:now) }
                let data = try q.read { try DeezerLibraryExport.data(songIDs:[],playlistIDs:["local-list"],in:$0) }
                let restored = try DeezerLibrarySnapshotPolicy.decode(data)
                // Snapshot v1 sorts the song table by canonical string key.
                // Playlist order is represented independently by membership positions.
                // Check every exported field against the fixture, not only ID sets.
                let expected = snapshot()
                try check(restored.version == expected.version,"closure version")
                try check(restored.songs.map(\.id) == ["deezer:track:10","deezer:track:9"],"canonical song order")
                try check(restored.songs == expected.songs.sorted { $0.id < $1.id },"closure song metadata")
                try check(restored.playlists == expected.playlists,"closure playlists")
                try check(restored.memberships == expected.memberships,"closure ordered membership")
                try check(restored.memberships.map(\.songID) == ["deezer:track:9","deezer:track:10"],"playlist position order")
            }
            try test("selected song only excludes unrelated songs and collections") {
                let q = try database()
                _ = try q.write { try DeezerLibraryTransactions.restore(snapshot(),in:$0,now:now) }
                try q.write { try existing("retired:track:abc").insert($0) }
                let data = try q.read { try DeezerLibraryExport.data(songIDs:["deezer:track:9"],playlistIDs:[],in:$0) }
                let s = try DeezerLibrarySnapshotPolicy.decode(data)
                try check(s.songs.map(\.id) == ["deezer:track:9"] && s.playlists.isEmpty && s.memberships.isEmpty,"scope")
            }
            try test("explicit song and playlist members deduplicate deterministically") {
                let q = try database()
                _ = try q.write { try DeezerLibraryTransactions.restore(snapshot(),in:$0,now:now) }
                let a = try q.read { try DeezerLibraryExport.data(songIDs:["deezer:track:10","deezer:track:9"],playlistIDs:["local-list"],in:$0) }
                let b = try q.read { try DeezerLibraryExport.data(songIDs:["deezer:track:9"],playlistIDs:["local-list"],in:$0) }
                try check(a == b,"determinism")
            }
            try test("empty explicit selection does not export entire database") {
                let q = try database()
                _ = try q.write { try DeezerLibraryTransactions.restore(snapshot(),in:$0,now:now) }
                let data = try q.read { try DeezerLibraryExport.data(songIDs:[],playlistIDs:[],in:$0) }
                let s = try DeezerLibrarySnapshotPolicy.decode(data)
                try check(s.songs.isEmpty && s.playlists.isEmpty && s.memberships.isEmpty,"empty")
            }
            try test("remote playlist and foreign member never silently omitted") {
                let q = try database()
                _ = try q.write { try DeezerLibraryTransactions.restore(snapshot(),in:$0,now:now) }
                try q.write { db in
                    try existing("AAAAAAAAAAA").insert(db)
                    try PlaylistSongMap(id:nil,playlistId:"local-list",songId:"AAAAAAAAAAA",position:2,setVideoId:nil).insert(db)
                    try PlaylistEntity(id:"remote-list",browseId:"remote",name:"Remote",thumbnailUrl:nil,isEditable:true,
                        bookmarkedAt:now,remoteSongCount:nil,isAutoSync:false).insert(db)
                }
                for id in ["local-list","remote-list"] {
                    do { _ = try q.read { try DeezerLibraryExport.data(songIDs:[],playlistIDs:[id],in:$0) }
                        throw TransactionLabError.assertion("accepted foreign")
                    } catch DeezerLibrarySnapshotError.invalidRow {}
                }
            }
            try test("missing explicit IDs and dangling canonical members rejected") {
                let q = try database()
                do { _ = try q.read { try DeezerLibraryExport.data(songIDs:["deezer:track:9"],playlistIDs:[],in:$0) }
                    throw TransactionLabError.assertion("missing song")
                } catch DeezerLibraryExportError.missingSong {}
                do { _ = try q.read { try DeezerLibraryExport.data(songIDs:[],playlistIDs:["missing"],in:$0) }
                    throw TransactionLabError.assertion("missing list")
                } catch DeezerLibraryExportError.missingPlaylist {}
                try q.write { db in
                    try PlaylistEntity(id:"local-list",browseId:nil,name:"List",thumbnailUrl:nil,isEditable:true,
                        bookmarkedAt:now,remoteSongCount:nil).insert(db)
                    try PlaylistSongMap(id:nil,playlistId:"local-list",songId:"deezer:track:9",position:0,setVideoId:nil).insert(db)
                }
                do { _ = try q.read { try DeezerLibraryExport.data(songIDs:[],playlistIDs:["local-list"],in:$0) }
                    throw TransactionLabError.assertion("dangling")
                } catch DeezerLibraryExportError.missingSong {}
            }
            try test("export rejects wrong provenance and malformed selection") {
                let q = try database()
                try q.write { try existing("deezer:track:9",episode:true).insert($0) }
                do { _ = try q.read { try DeezerLibraryExport.data(songIDs:["deezer:track:9"],playlistIDs:[],in:$0) }
                    throw TransactionLabError.assertion("episode")
                } catch DeezerLibraryIdentityError.invalidIdentity {}
                for id in ["deezer:track:09","retired:track:abc","AAAAAAAAAAA"] {
                    do { _ = try q.read { try DeezerLibraryExport.data(songIDs:[id],playlistIDs:[],in:$0) }
                        throw TransactionLabError.assertion("malformed")
                    } catch DeezerLibraryExportError.invalidSelection {}
                }
            }
            try test("snapshot never contains remote tokens or signed artwork") {
                let q = try database()
                var row = existing("deezer:track:9")
                row.libraryAddToken = "private-token-fixture"
                row.thumbnailUrl = "https://example.invalid/?token=private-token-fixture"
                let saved = row
                try q.write { try saved.insert($0) }
                let data = try q.read { try DeezerLibraryExport.data(songIDs:[saved.id],playlistIDs:[],in:$0) }
                let text = String(decoding:data,as:UTF8.self)
                try check(!text.contains("private-token-fixture") && !text.contains("https:"),"privacy")
                let after = try q.read { try SongEntity.fetchOne($0,key:saved.id) }
                try check(after == saved,"read only")
            }
            try test("real export restore export roundtrip across two databases") {
                let first = try database(), second = try database()
                _ = try first.write { try DeezerLibraryTransactions.restore(snapshot(),in:$0,now:now) }
                let data = try first.read { try DeezerLibraryExport.data(songIDs:[],playlistIDs:["local-list"],in:$0) }
                let decoded = try DeezerLibrarySnapshotPolicy.decode(data)
                _ = try second.write { try DeezerLibraryTransactions.restore(decoded,in:$0,now:now.addingTimeInterval(1)) }
                let after = try second.read { try DeezerLibraryExport.data(songIDs:[],playlistIDs:["local-list"],in:$0) }
                try check(data == after,"roundtrip")
            }
            try test("selection row bounds enforced before loading records") {
                let q = try database()
                let ids = Set((1...25_001).map { "deezer:track:\($0)" })
                do { _ = try q.read { try DeezerLibraryExport.data(songIDs:ids,playlistIDs:[],in:$0) }
                    throw TransactionLabError.assertion("bound")
                } catch DeezerLibrarySnapshotError.oversized {}
            }
            print("D5.3B PASS: 10/10 real GRDB export groups")
            try test("explicit local favorite and library actions are independent") {
                let q = try database(), e = try evidence()
                let key = e.catalogueID
                let first = try q.write { try DeezerLibraryTransactions.apply(.favorite(true),key:key,evidence:e,in:$0,now:now) }
                try check(first?.liked == true && first?.inLibrary == nil,"favorite")
                let second = try q.write { try DeezerLibraryTransactions.apply(.library(true),key:key,evidence:e,in:$0,now:now) }
                try check(second?.liked == true && second?.inLibrary == now,"library")
                let again = try q.write { try DeezerLibraryTransactions.apply(.library(true),key:key,evidence:e,in:$0,now:now.addingTimeInterval(10)) }
                try check(again?.inLibrary == now,"preserve added date")
                let third = try q.write { try DeezerLibraryTransactions.apply(.favorite(false),key:key,evidence:nil,in:$0,now:now) }
                try check(third?.liked == false && third?.inLibrary == now,"unfavorite")
                let fourth = try q.write { try DeezerLibraryTransactions.apply(.library(false),key:key,evidence:nil,in:$0,now:now) }
                try check(fourth?.liked == false && fourth?.inLibrary == nil,"remove")
            }
            try test("removing absent track never inserts metadata") {
                let q = try database()
                for action in [DeezerLibraryAction.favorite(false),.library(false)] {
                    let row = try q.write { try DeezerLibraryTransactions.apply(action,key:"deezer:track:9",evidence:nil,in:$0,now:now) }
                    try check(row == nil,"no insert")
                }
                let count = try q.read { try SongEntity.fetchCount($0) }
                try check(count == 0,"empty")
            }
            try test("positive actions require exact evidence and canonical identity") {
                let q = try database(), e = try evidence()
                for (key,ev) in [("deezer:track:9",nil as DeezerRecordingEvidence?),("deezer:track:10",e),("retired:track:9",e)] {
                    do {
                        _ = try q.write { try DeezerLibraryTransactions.apply(.favorite(true),key:key,evidence:ev,in:$0,now:now) }
                        throw TransactionLabError.assertion("accepted")
                    } catch DeezerLibraryIdentityError.invalidIdentity {}
                }
                let count = try q.read { try SongEntity.fetchCount($0) }
                try check(count == 0,"no rows")
            }
            try test("local removal preserves history and playlist membership and unrelated songs") {
                let q = try database()
                _ = try q.write { try DeezerLibraryTransactions.restore(snapshot(),in:$0,now:now) }
                let other = existing("AAAAAAAAAAA")
                try q.write { try other.insert($0) }
                _ = try q.write { try DeezerLibraryTransactions.apply(.library(false),key:"deezer:track:9",evidence:nil,in:$0,now:now) }
                try q.read { db in
                    let row = try SongEntity.fetchOne(db,key:"deezer:track:9")
                    let unchanged = try SongEntity.fetchOne(db,key:other.id)
                    let maps = try PlaylistSongMap.fetchAll(db)
                    try check(row?.liked == true && row?.totalPlayTime == 200 && row?.inLibrary == nil &&
                              unchanged == other && maps.count == 2,"preserve")
                }
            }
            print("D5.3C.4C PASS: 4/4 real GRDB local action groups")
            try test("create local playlist and append atomically") {
                let q = try database(), e = try evidence()
                try q.write { try DeezerLibraryTransactions.applyPlaylist(.create("  Mix  "),key:e.catalogueID,evidence:e,in:$0,now:now) }
                try q.read { db in
                    let choices = try DeezerLibraryTransactions.localPlaylistChoices(for:e.catalogueID,in:db)
                    let maps = try PlaylistSongMap.fetchAll(db)
                    try check(choices.count == 1 && choices[0].name == "Mix" && choices[0].containsTrack &&
                        maps.count == 1 && maps[0].position == 0,"created")
                }
            }
            try test("append to mixed local playlist preserves existing positions and avoids duplicate") {
                let q = try database(), e = try evidence()
                try q.write { db in
                    try PlaylistEntity(id:"mix",browseId:nil,name:"Mix",thumbnailUrl:nil,isEditable:true,
                        bookmarkedAt:now,remoteSongCount:nil).insert(db)
                    try existing("AAAAAAAAAAA").insert(db)
                    try PlaylistSongMap(id:nil,playlistId:"mix",songId:"AAAAAAAAAAA",position:5,setVideoId:nil).insert(db)
                    try DeezerLibraryTransactions.applyPlaylist(.add("mix"),key:e.catalogueID,evidence:e,in:db,now:now)
                    try DeezerLibraryTransactions.applyPlaylist(.add("mix"),key:e.catalogueID,evidence:e,in:db,now:now)
                }
                try q.read { db in
                    let maps = try PlaylistSongMap.fetchAll(db,sql:"SELECT * FROM playlist_song_map ORDER BY position")
                    try check(maps.map(\.songId) == ["AAAAAAAAAAA",e.catalogueID] &&
                        maps.map(\.position) == [5,6],"order")
                }
            }
            try test("remove membership keeps song user state and other positions") {
                let q = try database(), e = try evidence()
                _ = try q.write { try DeezerLibraryTransactions.restore(snapshot(),in:$0,now:now) }
                let before = try q.read { try SongEntity.fetchOne($0,key:e.catalogueID) }
                try q.write { db in
                    try DeezerLibraryTransactions.applyPlaylist(.remove("local-list"),key:e.catalogueID,evidence:nil,in:db,now:now)
                    try DeezerLibraryTransactions.applyPlaylist(.remove("local-list"),key:e.catalogueID,evidence:nil,in:db,now:now)
                }
                try q.read { db in
                    let after = try SongEntity.fetchOne(db,key:e.catalogueID)
                    let maps = try PlaylistSongMap.fetchAll(db)
                    try check(before == after && maps.count == 1 && maps[0].position == 1,"preserve")
                }
            }
            try test("remote and autosync lists never receive canonical local membership") {
                let q = try database(), e = try evidence()
                try q.write { db in
                    try PlaylistEntity(id:"remote",browseId:"VLremote",name:"Remote",thumbnailUrl:nil,isEditable:true,
                        bookmarkedAt:now,remoteSongCount:0).insert(db)
                    try PlaylistEntity(id:"auto",browseId:nil,name:"Auto",thumbnailUrl:nil,isEditable:true,
                        bookmarkedAt:now,remoteSongCount:nil,isAutoSync:true).insert(db)
                }
                for key in ["remote","auto","missing"] {
                    do {
                        try q.write { try DeezerLibraryTransactions.applyPlaylist(.add(key),key:e.catalogueID,evidence:e,in:$0,now:now) }
                        throw TransactionLabError.assertion("accepted")
                    } catch DeezerLocalPlaylistError.invalidPlaylist {}
                }
                try q.read { db in
                    let choices = try DeezerLibraryTransactions.localPlaylistChoices(for:e.catalogueID,in:db)
                    let count = try SongEntity.fetchCount(db)
                    try check(choices.isEmpty && count == 0,"no write")
                }
            }
            try test("invalid name and conflicting song roll back playlist creation") {
                let q = try database(), e = try evidence()
                do {
                    try q.write { try DeezerLibraryTransactions.applyPlaylist(.create(" "),key:e.catalogueID,evidence:e,in:$0,now:now) }
                    throw TransactionLabError.assertion("accepted")
                } catch DeezerLocalPlaylistError.invalidName {}
                try q.write { try existing(e.catalogueID,episode:true).insert($0) }
                do {
                    try q.write { try DeezerLibraryTransactions.applyPlaylist(.create("Valid"),key:e.catalogueID,evidence:e,in:$0,now:now) }
                    throw TransactionLabError.assertion("accepted")
                } catch DeezerLibraryIdentityError.conflictingStoredRow {}
                let count = try q.read { try PlaylistEntity.fetchCount($0) }
                try check(count == 0,"atomic rollback")
            }
            print("D5.3C.4D PASS: 5/5 real GRDB playlist action groups")

        } catch { print("D5.3A/B GRDB FAIL \(error)"); exit(1) }
    }
}
