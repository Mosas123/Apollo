import Foundation
import GRDB

// Only logging is stubbed; this lab compiles real migrations, policies and persistence.
enum Log {
    struct Sink: Sendable { func debug(_ message: String) {} }
    static let db = Sink()
}

private func check(_ name: String, _ value: Bool) {
    guard value else { fatalError("FAIL storage: \(name)") }
    print("PASS storage: \(name)")
}

@main
struct VerifiedIdentityStorageLab {
    static func main() throws {
        typealias Store = CatalogVerifiedIdentityPersistence
        typealias Artist = CatalogArtistIdentityPolicy
        typealias Release = CatalogReleaseIdentityPolicy
        typealias Recording = CatalogRecordingIdentityPolicy
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("identity-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        let queue = try DatabaseQueue(path: url.path)
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1", migrate: DatabaseMigrations.v1)
        migrator.registerMigration("v2", migrate: DatabaseMigrations.v2)
        migrator.registerMigration("v3", migrate: DatabaseMigrations.v3)
        migrator.registerMigration("v4", migrate: DatabaseMigrations.v4)
        migrator.registerMigration("v5", migrate: DatabaseMigrations.v5)
        migrator.registerMigration("v6", migrate: DatabaseMigrations.v6)
        migrator.registerMigration("v7", migrate: DatabaseMigrations.v7)
        migrator.registerMigration("v8", migrate: DatabaseMigrations.v8)
        migrator.registerMigration("v9", migrate: DatabaseMigrations.v9)
        migrator.registerMigration("v10", migrate: DatabaseMigrations.v10)
        migrator.registerMigration("v11", migrate: DatabaseMigrations.v11)
        migrator.registerMigration("v12", migrate: DatabaseMigrations.v12)
        migrator.registerMigration("v13", migrate: DatabaseMigrations.v13)
        migrator.registerMigration("v14", migrate: DatabaseMigrations.v14)
        try migrator.migrate(queue)
        try queue.write { db in
            try db.execute(sql: "INSERT INTO catalog_identity (id,source,title,duration_ms,mbid,updated_at) VALUES ('deezer:track:1','deezer','legacy',1,'legacy-mbid','now')")
            try db.execute(sql: "INSERT INTO song (id,title,duration,create_date,modify_date) VALUES ('deezer:track:1','saved song',1,'now','now')")
        }
        migrator.registerMigration("v15", migrate: DatabaseMigrations.v15)
        try migrator.migrate(queue)
        try migrator.migrate(queue)
        try queue.read { db in
            let legacy = try String.fetchOne(db, sql: "SELECT mbid FROM catalog_identity WHERE id='deezer:track:1'")
            let song = try String.fetchOne(db, sql: "SELECT title FROM song WHERE id='deezer:track:1'")
            let count = try Int.fetchOne(db, sql: "SELECT count(*) FROM catalog_verified_identity")
            check("additive migration preserves legacy and library, no alias backfill", legacy == "legacy-mbid" && song == "saved song" && count == 0)
        }
        let now = Date(timeIntervalSince1970: 100_000)
        let later = now.addingTimeInterval(60)
        let expired = now.addingTimeInterval(86_400)
        let artistID = UUID(uuidString: "55814ae1-f5aa-4481-9878-05d9faf98c5a")!
        let groupID = UUID(uuidString: "7e9b11f2-4625-45e9-96b3-247e8982a270")!
        let other = UUID(uuidString: "90c51cee-0079-4d87-9fac-5c2683a438ac")!
        let releaseID = UUID(uuidString: "1296e39a-8982-42cf-9df7-1b8f14a17b3c")!
        let recordingID = UUID(uuidString: "682fcb93-48c1-4c7a-9771-3d5afddd001f")!
        func artistAssessment(_ id: Int64, _ mbid: UUID) -> Artist.Assessment {
            .init(.verified(mbid), relations: [.init(musicBrainzID: mbid, deezerURL: URL(string: "https://www.deezer.com/artist/\(id)")!)])
        }
        let first = try CatalogVerifiedIdentity.artist(id: 1, assessment: artistAssessment(1, artistID), now: now)!
        let second = try CatalogVerifiedIdentity.artist(id: 2, assessment: artistAssessment(2, artistID), now: now)!
        let bare = try CatalogVerifiedIdentity.artist(id: 1, assessment: .init(.verified(artistID)), now: now)
        check("bare verified UUID rejected", bare == nil)
        let wrong = try CatalogVerifiedIdentity.artist(id: 2, assessment: artistAssessment(1, artistID), now: now)
        check("foreign artist relation rejected", wrong == nil)
        let fingerprint = first.fingerprint
        let original = try queue.read { db in try Store.snapshot(db, fingerprint: fingerprint, now: now) }
        try queue.write { db in try Store.save(db, proof: first, replacing: original, now: now) }
        let persisted = try queue.read { db in try Store.snapshot(db, fingerprint: fingerprint, now: later) }
        check("positive proof persists with path", persisted.value?.mbid == artistID && persisted.value?.path == .artistURL)
        // Open the same on-disk database through a separate reader.
        let reopened = try DatabaseQueue(path: url.path)
        let disk = try reopened.read { db in try Store.snapshot(db, fingerprint: fingerprint, now: later) }
        check("positive survives reopening", disk.value?.mbid == artistID)
        let elapsed = try queue.read { db in try Store.snapshot(db, fingerprint: fingerprint, now: expired) }
        check("TTL boundary misses", elapsed.value == nil)
        let backwards = try queue.read { db in try Store.snapshot(db, fingerprint: fingerprint, now: now.addingTimeInterval(-1)) }
        check("clock rollback misses", backwards.value == nil)
        let changed = try CatalogIdentityFingerprint.artist(id: 1, native: .init(albumID: 10, artistID: 1, isrc: "USSM11915312", title: "JACKBOYS", durationMS: 46000))
        let changedRow = try queue.read { db in try Store.snapshot(db, fingerprint: changed, now: later) }
        check("different native fingerprint misses", changedRow.value == nil)
        let staleOther = try CatalogVerifiedIdentity.artist(id: 1, assessment: artistAssessment(1, other), now: later)!
        try queue.write { db in try Store.save(db, proof: staleOther, replacing: original, now: later) }
        let afterStale = try queue.read { db in try Store.snapshot(db, fingerprint: fingerprint, now: later) }
        check("late result cannot overwrite newer revision", afterStale.value?.mbid == artistID)
        try queue.write { db in try Store.save(db, proof: staleOther, replacing: afterStale, now: later) }
        let afterConflict = try queue.read { db in try Store.snapshot(db, fingerprint: fingerprint, now: later) }
        check("competing positive invalidates, never overwrites", afterConflict.value == nil)

        let native = Release.NativeRelease(id: 10, artistID: 1, upc: "886448209393", trackCount: 1,
                                          trackIDs: [11], orderedISRCs: ["USSM11915312"])
        let direct = Release.ReleaseEvidence(releaseID: releaseID, groupID: groupID,
            groupArtistIDs: [artistID], releaseArtistIDs: [artistID],
            deezerURLs: [URL(string: "https://www.deezer.com/album/10")!], barcode: "886448209393",
            trackCount: 1, orderedISRCs: ["USSM11915312"])
        let disagreement = Release.ReleaseEvidence(releaseID: other, groupID: other,
            groupArtistIDs: [artistID], releaseArtistIDs: [artistID], deezerURLs: [],
            barcode: "886448209393", trackCount: 1, orderedISRCs: ["USSM11915312"])
        guard case .verified(let group) = try CatalogVerifiedIdentity.release(native, artist: first,
            assessment: .init(.verified(groupID), candidates: [direct]), now: later)
        else { fatalError("release proof") }
        check("release proof bounded by artist expiry", group.path == .releaseURL && group.expiresAt == first.expiresAt)
        let noEvidence = try CatalogVerifiedIdentity.release(native, artist: first,
            assessment: .init(.verified(groupID)), now: later)
        if case .unknown = noEvidence { check("release UUID without rows rejected", true) }
        else { check("release UUID without rows rejected", false) }
        guard case .conflict(let conflict) = try CatalogVerifiedIdentity.release(native, artist: first,
            assessment: .init(.conflict, candidates: [direct, disagreement]), now: later)
        else { fatalError("release conflict") }
        let releaseBase = try queue.read { db in try Store.snapshot(db, fingerprint: group.fingerprint, now: later) }
        try queue.write { db in try Store.save(db, proof: group, replacing: releaseBase, now: later) }
        let releaseSaved = try queue.read { db in try Store.snapshot(db, fingerprint: group.fingerprint, now: later) }
        try queue.write { db in try Store.save(db, proof: group, replacing: releaseSaved, now: later) }
        try queue.write { db in try Store.invalidate(db, conflict: conflict, snapshot: releaseSaved, now: later) }
        let releaseNewer = try queue.read { db in try Store.snapshot(db, fingerprint: group.fingerprint, now: later) }
        check("late scoped conflict cannot delete newer revision", releaseNewer.value?.mbid == groupID)
        try queue.write { db in try Store.invalidate(db, conflict: conflict, snapshot: releaseNewer, now: later) }
        let releaseInvalidated = try queue.read { db in try Store.snapshot(db, fingerprint: group.fingerprint, now: later) }
        check("matching conclusive conflict removes exact row", releaseInvalidated.value == nil)

        let left = Recording.NativeRecording(trackID: 11, albumID: 10, artistIDs: [1], title: "JACKBOYS",
                                            isrc: "USSM11915312", durationMS: 46000, explicit: true)
        let right = Recording.NativeRecording(trackID: 22, albumID: 20, artistIDs: [2], title: "JACKBOYS",
                                             isrc: "USSM11915312", durationMS: 47000, explicit: true)
        let witness = MusicBrainzIdentityRecording(id: recordingID, title: "JACKBOYS", artistIDs: [artistID],
                                                   isrcs: ["USSM11915312"], durationMS: 47000)
        guard case .verified(let recording) = try CatalogVerifiedIdentity.recording(left, right, artists: [first, second],
            assessment: .init(.verified(recordingID), witness: witness), now: later)
        else { fatalError("recording proof") }
        let reverse = try CatalogIdentityFingerprint.recording(right, left, artists: [second, first], now: later)
        check("recording pair fingerprint order independent", reverse == recording.fingerprint)
        let missing = try CatalogVerifiedIdentity.recording(left, right, artists: [first],
            assessment: .init(.verified(recordingID), witness: witness), now: later)
        if case .unknown = missing { check("recording requires all verified artist dependencies", true) }
        else { check("recording requires all verified artist dependencies", false) }
        let recordingBase = try queue.read { db in try Store.snapshot(db, fingerprint: recording.fingerprint, now: later) }
        try queue.write { db in try Store.save(db, proof: recording, replacing: recordingBase, now: later) }
        let recordingSaved = try queue.read { db in try Store.snapshot(db, fingerprint: recording.fingerprint, now: later) }
        check("recording uses pair scope and exact ISRC provenance", recordingSaved.value?.mbid == recordingID && recordingSaved.value?.path == .recordingISRC)
        try queue.write { db in
            try db.execute(sql: "UPDATE catalog_verified_identity SET policy_version=0 WHERE scope_key = ?", arguments: [recording.fingerprint.key])
        }
        let oldPolicy = try queue.read { db in try Store.snapshot(db, fingerprint: recording.fingerprint, now: later) }
        check("policy-version mismatch misses", oldPolicy.value == nil)
        // A successful write prunes expired rows and bounds retained rows.
        try queue.write { db in
            for i in 0...Store.capacity {
                try db.execute(sql: """
                    INSERT INTO catalog_verified_identity
                    (scope_key,fingerprint,policy_version,mbid,proof_path,provider_ids,observed_at,expires_at,revision)
                    VALUES (?,X'00',1,'x','artistURL',X'00',?,?,?)
                    """, arguments: ["test:\(i)", now.timeIntervalSince1970, expired.timeIntervalSince1970, UUID().uuidString])
            }
            let base = try Store.snapshot(db, fingerprint: second.fingerprint, now: later)
            try Store.save(db, proof: second, replacing: base, now: later)
        }
        let count = try queue.read { db in try Int.fetchOne(db, sql: "SELECT count(*) FROM catalog_verified_identity") }
        check("positive storage bounded", count == Store.capacity)
        let freshTime = expired.addingTimeInterval(1)
        let fresh = try CatalogVerifiedIdentity.artist(id: 3, assessment: artistAssessment(3, artistID), now: freshTime)!
        let freshBase = try queue.read { db in try Store.snapshot(db, fingerprint: fresh.fingerprint, now: freshTime) }
        enum Rollback: Error { case test }
        do {
            try queue.write { db in
                try Store.save(db, proof: fresh, replacing: freshBase, now: freshTime)
                throw Rollback.test
            }
        } catch Rollback.test {}
        let rolledBack = try queue.read { db in try Store.snapshot(db, fingerprint: fresh.fingerprint, now: freshTime) }
        check("transaction rollback leaves no positive", rolledBack.value == nil)
        try queue.write { db in try Store.save(db, proof: fresh, replacing: freshBase, now: freshTime) }
        let freshCount = try queue.read { db in try Int.fetchOne(db, sql: "SELECT count(*) FROM catalog_verified_identity") }
        check("successful write prunes expired rows", freshCount == 1)
    }
}
