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
    static func main() async throws {
        try storageChecks()
        try await resolverChecks()
        try await artistExpansionChecks()
        try await recordingAliasChecks()
    }

    private static func storageChecks() throws {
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

        // Real transactional rehydration, separate from the M4 raw storage tests.
        let test = try DatabaseQueue()
        try test.write { db in
            try Store.migrate(db)
            let base = try Store.snapshot(db, fingerprint: first.fingerprint, now: now)
            let restored = try Store.apply(db, evaluation: .verified(first), replacing: base, now: now)
            check("M5 artist round trip preserves observation and expiry",
                  restored?.observedAt == first.observedAt && restored?.expiresAt == first.expiresAt)
            let releaseBase = try Store.snapshot(db, fingerprint: group.fingerprint, now: later)
            let groupSaved = try Store.apply(db, evaluation: .verified(group), replacing: releaseBase, now: later)
            check("M5 dependent release round trip with current artist", groupSaved?.mbid == groupID)
            let recordingBase = try Store.snapshot(db, fingerprint: recording.fingerprint, now: later)
            let missingArtist = try Store.apply(db, evaluation: .verified(recording), replacing: recordingBase, now: later)
            check("M5 missing collaborator row blocks write", missingArtist == nil)
            let secondBase = try Store.snapshot(db, fingerprint: second.fingerprint, now: now)
            _ = try Store.apply(db, evaluation: .verified(second), replacing: secondBase, now: now)
            let recordingSaved = try Store.apply(db, evaluation: .verified(recording), replacing: recordingBase, now: later)
            check("M5 all exact artist rows permit recording read", recordingSaved?.mbid == recordingID)
            let oldArtist = try Store.snapshot(db, fingerprint: first.fingerprint, now: later)
            let unknown = try Store.apply(db, evaluation: .unknown, replacing: oldArtist, now: later)
            let unchanged = try Store.reusable(db, fingerprint: first.fingerprint, now: later)
            check("M5 unknown does not erase warm proof", unknown == nil && unchanged?.mbid == artistID)
            // Same UUID freshly observed after dependent proof: previous dependency epoch is stale.
            let newest = later.addingTimeInterval(60)
            let renewed = try CatalogVerifiedIdentity.artist(id: 1, assessment: artistAssessment(1, artistID), now: newest)!
            _ = try Store.apply(db, evaluation: .verified(renewed), replacing: oldArtist, now: newest)
            let staleGroup = try Store.reusable(db, fingerprint: group.fingerprint, now: newest)
            let staleRecording = try Store.reusable(db, fingerprint: recording.fingerprint, now: newest)
            check("M5 artist refresh invalidates older dependent observations", staleGroup == nil && staleRecording == nil)
            let lateWrite = try Store.apply(db, evaluation: .verified(group), replacing: releaseBase, now: newest)
            check("M5 provider result cannot resurrect stale dependency", lateWrite == nil)
            try db.execute(sql: "UPDATE catalog_verified_identity SET proof_path = 'releaseURL' WHERE scope_key = ?", arguments: [renewed.fingerprint.key])
            let wrongPath = try Store.reusable(db, fingerprint: renewed.fingerprint, now: newest)
            check("M5 incompatible persisted proof path rejected", wrongPath == nil)
        }
    }

    private static func resolverChecks() async throws {
        typealias Store = CatalogVerifiedIdentityPersistence
        let queue = try DatabaseQueue()
        let now = Date()
        let mbid = UUID()
        let artist = try CatalogVerifiedIdentity.artist(id: 7,
            assessment: .init(.verified(mbid), relations: [.init(musicBrainzID: mbid,
                deezerURL: URL(string: "https://www.deezer.com/artist/7")!)]), now: now)!
        try await queue.write { db in
            try Store.migrate(db)
            let initial = try Store.snapshot(db, fingerprint: artist.fingerprint, now: now)
            _ = try Store.apply(db, evaluation: .verified(artist), replacing: initial, now: now)
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [NoNetwork.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let scope = CatalogIdentityRequestScope(
            catalogue: DeezerUnifiedCatalogue { _ in fatalError("Warm direct artist must not load a native track") },
            musicBrainzSession: session)
        let resolver = CatalogIdentityResolver(scope: scope, read: { fingerprint, now in
            try await queue.read { db in try Store.reusable(db, fingerprint: fingerprint, now: now) }
        }, snapshot: { fingerprint, now in
            try await queue.read { db in try Store.snapshot(db, fingerprint: fingerprint, now: now) }
        }, apply: { evaluation, snapshot, now in
            try await queue.write { db in try Store.apply(db, evaluation: evaluation, replacing: snapshot, now: now) }
        })
        let warm = try await resolver.artist(id: 7, selectedTrackID: 123)
        check("M5 resolver warm artist does not touch Deezer or MusicBrainz", warm?.mbid == mbid && warm?.expiresAt == artist.expiresAt)
        do {
            _ = try await resolver.artist(id: 8)
            fatalError("Cold transport failure must propagate")
        } catch is URLError {
            let fingerprint = try CatalogIdentityFingerprint.artist(id: 8)
            let absent = try await queue.read { db in try Store.reusable(db, fingerprint: fingerprint, now: Date()) }
            check("M5 cold transport failure never creates a persisted alias", absent == nil)
        }
    }
    private static func artistExpansionChecks() async throws {
        let mbid = UUID(uuidString: "55814ae1-f5aa-4481-9878-05d9faf98c5a")!
        let groupID = UUID(uuidString: "7e9b11f2-4625-45e9-96b3-247e8982a270")!
        let other = UUID(uuidString: "90c51cee-0079-4d87-9fac-5c2683a438ac")!
        let now = Date()
        let root = try CatalogVerifiedIdentity.artist(id: 81764332,
            assessment: .init(.verified(mbid), relations: [.init(musicBrainzID: mbid,
                deezerURL: URL(string: "https://www.deezer.com/artist/81764332")!)]), now: now)!
        let nativeRecording = CatalogArtistIdentityPolicy.NativeRecording(albumID: 124362732,
            artistID: 249619382, isrc: "USSM11915312", title: "JACKBOYS", durationMS: 46000)
        let releaseID = UUID(uuidString: "4ea1844b-5c23-4446-bec0-9e1e2e4d7467")!
        let recordingID = UUID(uuidString: "682fcb93-48c1-4c7a-9771-3d5afddd001f")!
        let witness = CatalogArtistIdentityPolicy.RecordingWitness(
            deezerAlbumID: 124362732, deezerArtistIDs: [249619382], deezerISRC: "USSM11915312",
            deezerTitle: "JACKBOYS", deezerDurationMS: 46000,
            musicBrainzReleaseDeezerURL: URL(string: "https://www.deezer.com/album/124362732")!,
            musicBrainzReleaseArtistIDs: [mbid], musicBrainzReleaseRecordingIDs: [recordingID],
            musicBrainzRecordingArtistIDs: [mbid], musicBrainzRecordingID: recordingID,
            musicBrainzISRCs: ["USSM11915312"], musicBrainzRecordingTitle: "JACKBOYS",
            musicBrainzDurationMS: 47000, uniqueRecording: true)
        let alias = try CatalogVerifiedIdentity.artist(id: 249619382,
            assessment: .init(.verified(mbid), native: nativeRecording, recordings: [witness],
                releaseIDs: [releaseID]), now: now)!
        let homonym = try CatalogVerifiedIdentity.artist(id: 249619382,
            assessment: .init(.verified(other), relations: [.init(musicBrainzID: other,
                deezerURL: URL(string: "https://www.deezer.com/artist/249619382")!)]), now: now)!
        let detail = try JSONDecoder().decode(DeezerCatalogueAlbumDetail.self, from: Data(#"{"id":124362732,"title":"JACKBOYS","record_type":"ep","nb_tracks":1,"artist":{"id":249619382,"name":"Jackboys"},"tracks":{"data":[{"id":841897052,"title":"JACKBOYS","artist":{"id":249619382,"name":"Jackboys"}}],"total":1}}"#.utf8))
        let native = CatalogReleaseIdentityPolicy.NativeRelease(album: detail, expectedID: 124362732)!
        let releaseEvidence = CatalogReleaseIdentityPolicy.ReleaseEvidence(releaseID: releaseID, groupID: groupID,
            groupArtistIDs: [mbid], releaseArtistIDs: [mbid],
            deezerURLs: [URL(string: "https://www.deezer.com/album/124362732")!], barcode: nil,
            trackCount: 1, orderedISRCs: nil)
        guard case .verified(let group) = try CatalogVerifiedIdentity.release(native, artist: alias,
            assessment: .init(.verified(groupID), candidates: [releaseEvidence]), now: now)
        else { fatalError("Missing release proof") }

        // Date internally uses a different epoch from the persisted Double.
        // Sweep adjacent representable reference-date values, including
        // values which round forward in the Unix-epoch representation.
        var tick = 819_000_000.0
        var sameInstant = true
        var strictBounds = true
        var persistedSameInstant = true
        let precisionDB = try DatabaseQueue()
        try await precisionDB.write { db in try CatalogVerifiedIdentityPersistence.migrate(db) }
        for _ in 0..<16 {
            tick = tick.nextUp
            let instant = Date(timeIntervalSinceReferenceDate: tick)
            let proof = try CatalogVerifiedIdentity.artist(id: 249619382,
                assessment: .init(.verified(mbid), native: nativeRecording, recordings: [witness],
                    releaseIDs: [releaseID]), now: instant)!
            let result = try CatalogVerifiedIdentity.release(native, artist: proof,
                assessment: .init(.verified(groupID), candidates: [releaseEvidence]), now: instant)
            guard case .verified(let dependent) = result else {
                sameInstant = false
                continue
            }
            let restored = try await precisionDB.write { db in
                let initial = try CatalogVerifiedIdentityPersistence.snapshot(db, fingerprint: proof.fingerprint, now: instant)
                return try CatalogVerifiedIdentityPersistence.apply(db, evaluation: .verified(proof), replacing: initial, now: instant)
            }
            persistedSameInstant = persistedSameInstant && restored?.mbid == proof.mbid && restored?.expiresAt == proof.expiresAt
            sameInstant = sameInstant && proof.valid(at: instant) && dependent.valid(at: instant)
            strictBounds = strictBounds && !proof.valid(at: instant.addingTimeInterval(-0.001)) &&
                !dependent.valid(at: dependent.expiresAt) && dependent.expiresAt == proof.expiresAt
        }
        check("M5 epoch precision does not reject same-instant artist dependency", sameInstant)
        check("M5 epoch precision retains strict rollback and expiry boundaries", strictBounds)
        check("M5 epoch precision preserves same-instant persisted proof", persistedSameInstant)

        let hint = MusicBrainzArtistReleaseHint(albumID: 124362732, groupID: groupID)
        // Synthetic payload with the actual incident IDs: not a live API replay.
        func jsonRelease(_ id: UUID, artist: UUID, group: UUID, urls: [String]) -> [String: Any] {
            ["id":id.uuidString, "artist-credit":[["artist":["id":artist.uuidString]]],
             "release-group":["id":group.uuidString], "relations":urls.map {
                ["target-type":"url", "type":"free streaming", "ended":false, "url":["resource":$0]]
             }]
        }
        let rows = [
            jsonRelease(releaseID, artist: mbid, group: groupID, urls: ["https://www.deezer.com/album/124362732",
                "https://evil.invalid/album/99", "https://www.deezer.com/album/99?wrong=1"]),
            jsonRelease(UUID(), artist: other, group: groupID, urls: ["https://www.deezer.com/album/777"]),
            jsonRelease(UUID(), artist: mbid, group: other, urls: ["https://www.deezer.com/album/888"]),
            jsonRelease(UUID(), artist: mbid, group: groupID, urls: ["https://www.deezer.com/album/888"])
        ]
        let payload = try JSONSerialization.data(withJSONObject: ["release-count":30,"release-offset":0,"releases":rows])
        let hints = try MusicBrainzArtistReleaseBrowse.decode(payload, artistID: mbid)
        check("M5.2 browse admits scoped exact URLs and drops conflicting/foreign hints", hints == [hint])
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ReleaseBrowseProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let scope = CatalogIdentityRequestScope(catalogue: DeezerUnifiedCatalogue { _ in fatalError("Unexpected native call") },
                                               musicBrainzSession: session)
        let coldHints = try await scope.releaseHints(artistMBID: mbid)
        let warmHints = try await scope.releaseHints(artistMBID: mbid)
        check("M5.2 exact artist browse uses single shared provider request", coldHints == [hint] && warmHints == coldHints && ReleaseBrowseProtocol.calls.count() == 1)
        let trace = ExpansionTrace()
        func make(_ candidate: CatalogVerifiedIdentity?, hints: [MusicBrainzArtistReleaseHint],
                  groupProof: CatalogVerifiedIdentity?, stale: Bool = false) -> DeezerArtistReleaseExpansion {
            .init(artist: { id, track in
                await trace.record("artist:\(id):\(track ?? 0)")
                return id == 81764332 ? root : candidate
            }, hints: { _ in await trace.record("hints"); return hints },
            album: { id in await trace.record("album:\(id)"); return id == 124362732 ? detail : nil },
            release: { _, _ in await trace.record("release"); return groupProof },
            stillCurrent: { proof in !stale || proof.fingerprint.key != root.fingerprint.key })
        }
        let accepted = try await make(alias, hints: [hint], groupProof: group)
            .additionalReleases(artistID: 81764332, referenceTrackID: nil, existingIDs: [787248701, 947476781])
        let requests = await trace.take()
        check("M5.2 missing native EP recovered only after same artist and group proof",
              accepted.count == 1 && accepted.first?.album.id == "deezer:album:124362732" && accepted.first?.isSingle == true &&
              requests.contains("artist:249619382:841897052") && requests.contains("release"))
        let already = try await make(alias, hints: [hint], groupProof: group)
            .additionalReleases(artistID: 81764332, referenceTrackID: nil, existingIDs: [124362732])
        let duplicateCalls = await trace.take()
        check("M5.2 native album remains unchanged without duplicate detail", already.isEmpty && !duplicateCalls.contains("album:124362732"))
        let wrongArtist = try await make(homonym, hints: [hint], groupProof: group)
            .additionalReleases(artistID: 81764332, referenceTrackID: nil, existingIDs: [])
        let wrongCalls = await trace.take()
        check("M5.2 same-name different artist never reaches release verification", wrongArtist.isEmpty && !wrongCalls.contains("release"))
        let unknown = try await make(nil, hints: [hint], groupProof: group)
            .additionalReleases(artistID: 81764332, referenceTrackID: nil, existingIDs: [])
        _ = await trace.take()
        check("M5.2 unknown alias not added", unknown.isEmpty)
        let wrongGroup = try await make(alias, hints: [.init(albumID: hint.albumID, groupID: other)], groupProof: group)
            .additionalReleases(artistID: 81764332, referenceTrackID: nil, existingIDs: [])
        _ = await trace.take()
        check("M5.2 independently verified but different group abstains", wrongGroup.isEmpty)
        let stale = try await make(alias, hints: [hint], groupProof: group, stale: true)
            .additionalReleases(artistID: 81764332, referenceTrackID: nil, existingIDs: [])
        let staleCalls = await trace.take()
        check("M5.2 stale root never loads candidate detail", stale.isEmpty && !staleCalls.contains("album:124362732"))
        let bounded = try await make(alias, hints: [1,2,3,4].map { .init(albumID: Int64($0), groupID: groupID) }, groupProof: group)
            .additionalReleases(artistID: 81764332, referenceTrackID: nil, existingIDs: [])
        let boundedCalls = await trace.take()
        check("M5.2 candidate detail budget bounded", bounded.isEmpty && boundedCalls.filter { $0.hasPrefix("album:") }.count == 2)

        // M5.3a: synthetic distinct native edition, not a live JACKBOYS alias.
        let siblingID: Int64 = 124362733
        let sibling = try JSONDecoder().decode(DeezerCatalogueAlbumDetail.self, from: Data(#"{"id":124362733,"title":"JACKBOYS","record_type":"ep","nb_tracks":1,"explicit_lyrics":false,"artist":{"id":81764332,"name":"Jackboys"},"tracks":{"data":[{"id":841897053,"title":"JACKBOYS","artist":{"id":81764332,"name":"Jackboys"}}],"total":1}}"#.utf8))
        let siblingNative = CatalogReleaseIdentityPolicy.NativeRelease(album: sibling, expectedID: siblingID)!
        func siblingProof(_ target: UUID) throws -> CatalogVerifiedIdentity {
            let evidence = CatalogReleaseIdentityPolicy.ReleaseEvidence(releaseID: UUID(), groupID: target,
                groupArtistIDs: [mbid], releaseArtistIDs: [mbid],
                deezerURLs: [URL(string: "https://www.deezer.com/album/\(siblingID)")!],
                barcode: nil, trackCount: 1, orderedISRCs: nil)
            guard case .verified(let proof) = try CatalogVerifiedIdentity.release(siblingNative, artist: root,
                assessment: .init(.verified(target), candidates: [evidence]), now: now)
            else { fatalError("Missing edition proof") }
            return proof
        }
        let sameGroup = try siblingProof(groupID)
        let differentGroup = try siblingProof(other)
        let siblingHint = MusicBrainzArtistReleaseHint(albumID: siblingID, groupID: groupID)
        func editions(_ candidates: [MusicBrainzArtistReleaseHint], allowCandidateArtist: Bool = true,
                      allowRootRelease: Bool = true, candidateRelease: CatalogVerifiedIdentity? = nil,
                      staleKey: String? = nil, aliasOverride: CatalogVerifiedIdentity? = nil) -> DeezerArtistReleaseExpansion {
            .init(artist: { id, _ in
                await trace.record("artist:\(id)")
                return id == 249619382 ? (aliasOverride ?? alias) : (allowCandidateArtist ? root : nil)
            }, hints: { _ in await trace.record("hints"); return candidates },
            album: { id in
                await trace.record("album:\(id)")
                if id == 124362732 { return detail }
                return id == siblingID ? sibling : nil
            }, release: { value, _ in
                await trace.record("release:\(value.id)")
                return value.id == 124362732 ? (allowRootRelease ? group : nil) : (candidateRelease ?? sameGroup)
            }, stillCurrent: { $0.fingerprint.key != staleKey })
        }
        let acceptedEditions = try await editions([hint, siblingHint, siblingHint])
            .otherEditions(albumID: 124362732)
        let editionCalls = await trace.take()
        let hasOneEdition: Bool = acceptedEditions.count == 1
        let siblingNativeID: String? = acceptedEditions.first?.album.id
        let explicitFlag: Bool? = acceptedEditions.first?.explicitLyrics
        let editionTrackCount: Int? = acceptedEditions.first?.trackCount
        let siblingDetailCount: Int = editionCalls.filter { $0 == "album:124362733" }.count
        let selectedDetailCount: Int = editionCalls.filter { $0 == "album:124362732" }.count
        let editionChecks: [Bool] = [
            hasOneEdition, siblingNativeID == "deezer:album:124362733",
            explicitFlag == false, editionTrackCount == 1,
            siblingDetailCount == 1, selectedDetailCount == 1
        ]
        check("M5.3 exact same group and artist retains distinct native edition and explicit flag",
              editionChecks.allSatisfy { $0 })
        let unverifiedRoot = try await editions([siblingHint], allowRootRelease: false).otherEditions(albumID: 124362732)
        let rootCalls = await trace.take()
        check("M5.3 missing root group never browses siblings", unverifiedRoot.isEmpty && !rootCalls.contains("hints"))
        let mismatchedHint = try await editions([.init(albumID: siblingID, groupID: other)])
            .otherEditions(albumID: 124362732)
        let hintCalls = await trace.take()
        check("M5.3 unrelated hinted group never fetches album", mismatchedHint.isEmpty && !hintCalls.contains("album:124362733"))
        let conflict = try await editions([siblingHint, .init(albumID: siblingID, groupID: other)])
            .otherEditions(albumID: 124362732)
        let conflictCalls = await trace.take()
        check("M5.3 conflicting hints do not fetch sibling", conflict.isEmpty && !conflictCalls.contains("album:124362733"))
        let unknownAlias = try await editions([siblingHint], allowCandidateArtist: false).otherEditions(albumID: 124362732)
        let aliasCalls = await trace.take()
        check("M5.3 unverified candidate artist cannot reach release evidence",
              unknownAlias.isEmpty && !aliasCalls.contains("release:124362733"))
        let wrongProof = try await editions([siblingHint], candidateRelease: differentGroup).otherEditions(albumID: 124362732)
        _ = await trace.take()
        check("M5.3 independently verified different group kept separate", wrongProof.isEmpty)
        let noncurrent = try await editions([siblingHint], staleKey: "release:124362732").otherEditions(albumID: 124362732)
        let staleEditionCalls = await trace.take()
        check("M5.3 stale selected release stops discovery", noncurrent.isEmpty && !staleEditionCalls.contains("hints"))
        let staleSibling = try await editions([siblingHint], staleKey: "release:124362733").otherEditions(albumID: 124362732)
        _ = await trace.take()
        check("M5.3 stale sibling proof never displayed", staleSibling.isEmpty)
        let boundedEditions = try await editions([1,2,3].map { .init(albumID: Int64($0), groupID: groupID) })
            .otherEditions(albumID: 124362732)
        let boundedEditionCalls = await trace.take()
        check("M5.3 maximum two other album details", boundedEditions.isEmpty &&
              boundedEditionCalls.filter { $0.hasPrefix("album:") }.count == 3)

        // M5.3b profile projection: a duplicate title is only a bounded
        // discovery key. Both exact native releases still require proofs.
        let profileRows: [DeezerProfileReleaseCandidate] = [
            .init(albumID: 124362732, title: "JACKBOYS", isSingle: true),
            .init(albumID: siblingID, title: "Jackboys", isSingle: true),
            .init(albumID: 124362734, title: "JACKBOYS", isSingle: true)
        ]
        let pairIDs = DeezerArtistReleaseExpansion.existingReleasePair(profileRows).map { $0.albumID }
        check("M5.3b deterministic bounded two native rows", pairIDs == [124362732, siblingID])
        let crossShelf: [DeezerProfileReleaseCandidate] = [
            .init(albumID: 124362732, title: "JACKBOYS", isSingle: true),
            .init(albumID: 124362732, title: "JACKBOYS", isSingle: true),
            .init(albumID: siblingID, title: "JACKBOYS", isSingle: false)
        ]
        let noPair = try await editions([]).groupExistingReleases(artistID: 81764332, referenceTrackID: nil, rows: crossShelf)
        let noPairCalls = await trace.take()
        check("M5.3b duplicate ID and cross-shelf rows never probe", noPair == nil && noPairCalls.isEmpty)

        let profileGroup = try await editions([]).groupExistingReleases(artistID: 81764332, referenceTrackID: nil, rows: profileRows)
        let profileCalls = await trace.take()
        let members: [String] = profileGroup?.editions.map { $0.album.id } ?? []
        let expectedMembers = ["deezer:album:124362732", "deezer:album:124362733"]
        check("M5.3b same verified group retains both native IDs", members == expectedMembers)
        let detailCallCount = profileCalls.filter { $0.hasPrefix("album:") }.count
        check("M5.3b two detail requests and no browse for title discovery", detailCallCount == 2 && !profileCalls.contains("hints"))
        guard let display = profileGroup else { fatalError("Missing verified display group") }
        let visibleRows = expectedMembers + ["deezer:album:124362734"]
        let expectedVisible = ["deezer:album:124362732", "deezer:album:124362734"]
        check("M5.3b collapse only verified editions, keep unknown third row",
              display.visibleIDs(in: visibleRows, now: now) == expectedVisible)
        let reversed = Array(visibleRows.reversed())
        check("M5.3b representative follows existing native ordering",
              display.representativeID(in: reversed, now: now) == "deezer:album:124362733")
        check("M5.3b expired group restores original rows",
              display.visibleIDs(in: visibleRows, now: display.expiresAt) == visibleRows)
        let partial = ["deezer:album:124362732", "deezer:album:124362734"]
        check("M5.3b missing member restores original rows",
              display.visibleIDs(in: partial, now: now) == partial)
        let titleOnly = try await editions([], candidateRelease: differentGroup)
            .groupExistingReleases(artistID: 81764332, referenceTrackID: nil, rows: profileRows)
        _ = await trace.take()
        check("M5.3b same titles but different verified group remain separate", titleOnly == nil)
        let noRoot = try await editions([], allowCandidateArtist: false)
            .groupExistingReleases(artistID: 81764332, referenceTrackID: nil, rows: profileRows)
        let noRootCalls = await trace.take()
        check("M5.3b missing profile artist proof never probes album",
              noRoot == nil && !noRootCalls.contains("album:124362732"))
        let wrongProfileArtist = try await editions([], aliasOverride: homonym)
            .groupExistingReleases(artistID: 81764332, referenceTrackID: nil, rows: profileRows)
        let wrongProfileCalls = await trace.take()
        check("M5.3b homonymous native artist never reaches release proof",
              wrongProfileArtist == nil && !wrongProfileCalls.contains("release:124362732"))
        let staleProfile = try await editions([], staleKey: "release:124362733")
            .groupExistingReleases(artistID: 81764332, referenceTrackID: nil, rows: profileRows)
        _ = await trace.take()
        check("M5.3b stale member proof cannot collapse profile", staleProfile == nil)
        let wrongShelf = profileRows.map { DeezerProfileReleaseCandidate(albumID: $0.albumID, title: $0.title, isSingle: false) }
        let shelfConflict = try await editions([])
            .groupExistingReleases(artistID: 81764332, referenceTrackID: nil, rows: wrongShelf)
        _ = await trace.take()
        check("M5.3b contradictory native shelf classification abstains", shelfConflict == nil)


    }


    private static func recordingAliasChecks() async throws {
        let trace = ExpansionTrace()
        let mbid = UUID()
        let recordingID = UUID()
        let now = Date()
        func native(id: Int64, album: Int64, artist: Int64, code: String = "USSM11915312",
                    explicit: Bool? = true, creditRole: String = "main",
                    extraCredits: Int = 0) throws -> DeezerRecordingEvidence {
            var contributors: [[String: Any]] = [["id":artist,"name":"Jackboys","role":creditRole]]
            for i in 0..<extraCredits {
                contributors.append(["id":Int64(100 + i),"name":"Guest \(i)","role":"featured"])
            }
            var row: [String: Any] = ["id":id,"title":"JACKBOYS","isrc":code,"duration":47,
                "artist":["id":artist,"name":"Jackboys"],"album":["id":album,"title":"Album \(album)"],
                "contributors":contributors]
            if let explicit { row["explicit_lyrics"] = explicit }
            let payload = try JSONSerialization.data(withJSONObject: row)
            let detail = try JSONDecoder().decode(DeezerTrackDetail.self, from: payload)
            return try DeezerRecordingEvidence(detail: detail, expectedID: id)
        }
        let left = try native(id: 11, album: 10, artist: 1)
        let right = try native(id: 22, album: 20, artist: 2)
        func artistProof(_ id: Int64, _ uuid: UUID) throws -> CatalogVerifiedIdentity {
            try CatalogVerifiedIdentity.artist(id: id, assessment: .init(.verified(uuid), relations: [
                .init(musicBrainzID: uuid, deezerURL: URL(string: "https://www.deezer.com/artist/\(id)")!)
            ]), now: now)!
        }
        let first = try artistProof(1, mbid)
        let second = try artistProof(2, mbid)
        let homonym = try artistProof(2, UUID())
        let witness = MusicBrainzIdentityRecording(id: recordingID, title: "JACKBOYS",
            artistIDs: [mbid], isrcs: ["USSM11915312"], durationMS: 47000)
        guard let leftNative = left.recordingIdentitySelection, let rightNative = right.recordingIdentitySelection,
              case .verified(let pairProof) = try CatalogVerifiedIdentity.recording(leftNative,rightNative,
                  artists: [first,second], assessment: .init(.verified(recordingID),witness: witness), now: now)
        else { fatalError("Invalid synthetic alias fixture") }
        func make(_ candidate: DeezerRecordingEvidence, missingArtist: Bool = false,
                  wrongArtist: Bool = false, wrongPair: Bool = false,
                  staleKey: String? = nil) -> CatalogRecordingAliasVerifier {
            .init(exact: { code in await trace.record("exact:\(code)"); return candidate },
                  artist: { id, track in
                      await trace.record("artist:\(id):\(track ?? 0)")
                      if id == 1 { return first }
                      return missingArtist ? nil : (wrongArtist ? homonym : second)
                  }, recording: { a,b,_ in
                      await trace.record("recording:\(a.trackID):\(b.trackID)")
                      return wrongPair ? first : pairProof
                  }, stillCurrent: { proof in proof.fingerprint.key != staleKey })
        }
        func unverified(_ result: CatalogRecordingAliasResult) -> Bool {
            if case .unverified = result { return true }
            return false
        }
        func notApplicable(_ result: CatalogRecordingAliasResult) -> Bool {
            if case .notApplicable = result { return true }
            return false
        }
        let good = try await make(right).verify(left)
        let calls = await trace.take()
        guard case .verified(let alias) = good else { fatalError("M5.4 expected alias") }
        let idOK = alias.selectedID == "deezer:track:11" && alias.alternate.id == "deezer:track:22"
        let albumOK = alias.alternate.album?.id == "deezer:album:20"
        let proofOK = alias.proof.mbid == recordingID
        check("M5.4 exact verified alias keeps selected and alternate IDs", [idOK,albumOK,proofOK].allSatisfy { $0 })
        check("M5.4 one exact candidate and scoped primary artist witnesses",
              calls == ["exact:USSM11915312","artist:1:11","artist:2:22","recording:11:22"])
        let same = try await make(left).verify(left)
        let sameCalls = await trace.take()
        check("M5.4 self result not promoted and no artist requests",
              notApplicable(same) && sameCalls == ["exact:USSM11915312"])
        let unknownExplicit = try native(id: 11, album: 10, artist: 1, explicit: nil)
        let unknown = try await make(right).verify(unknownExplicit)
        let unknownCalls = await trace.take()
        check("M5.4 missing native explicitness no network", notApplicable(unknown) && unknownCalls.isEmpty)
        let tooMany = try native(id: 11, album: 10, artist: 1, extraCredits: 6)
        let budget = try await make(right).verify(tooMany)
        let budgetCalls = await trace.take()
        check("M5.4 bounded artist credits before network", notApplicable(budget) && budgetCalls.isEmpty)
        let wrongCode = try native(id: 22, album: 20, artist: 2, code: "USSM11915313")
        let otherCode = try await make(wrongCode).verify(left)
        let otherCalls = await trace.take()
        check("M5.4 different literal ISRC refused before artist lookup",
              unverified(otherCode) && otherCalls == ["exact:USSM11915312"])
        let clean = try native(id: 22, album: 20, artist: 2, explicit: false)
        let cleanResult = try await make(clean).verify(left)
        let cleanCalls = await trace.take()
        check("M5.4 clean explicit mismatch refused before artist lookup",
              unverified(cleanResult) && cleanCalls == ["exact:USSM11915312"])
        let incomplete = try native(id: 22, album: 20, artist: 2, creditRole: "unknown")
        let incompleteResult = try await make(incomplete).verify(left)
        let incompleteCalls = await trace.take()
        check("M5.4 incomplete candidate performer evidence abstains",
              unverified(incompleteResult) && incompleteCalls == ["exact:USSM11915312"])
        let missingResult = try await make(right, missingArtist: true).verify(left)
        let missingCalls = await trace.take()
        check("M5.4 missing artist proof never reaches recording", unverified(missingResult) && !missingCalls.contains("recording:11:22"))
        let homonymResult = try await make(right, wrongArtist: true).verify(left)
        let homonymCalls = await trace.take()
        check("M5.4 different verified artist does not reach recording", unverified(homonymResult) && !homonymCalls.contains("recording:11:22"))
        let wrongPairResult = try await make(right, wrongPair: true).verify(left)
        _ = await trace.take()
        check("M5.4 foreign proof path never returned", unverified(wrongPairResult))
        let stale = try await make(right, staleKey: pairProof.fingerprint.key).verify(left)
        _ = await trace.take()
        check("M5.4 stale recording proof never displayed", unverified(stale))
        let staleArtist = try await make(right, staleKey: second.fingerprint.key).verify(left)
        _ = await trace.take()
        check("M5.4 stale atomic artist proof never displayed", unverified(staleArtist))
    }

}

private actor ExpansionTrace {
    private var entries: [String] = []
    func record(_ value: String) { entries.append(value) }
    func take() -> [String] { defer { entries = [] }; return entries }
}

private final class BrowseCalls: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func increment() { lock.withLock { value += 1 } }
    func count() -> Int { lock.withLock { value } }
}

private final class ReleaseBrowseProtocol: URLProtocol, @unchecked Sendable {
    static let calls = BrowseCalls()
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.calls.increment()
        guard let url = request.url, url.host == "musicbrainz.org", url.path == "/ws/2/release",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              items.contains(URLQueryItem(name: "artist", value: "55814ae1-f5aa-4481-9878-05d9faf98c5a")),
              items.contains(URLQueryItem(name: "inc", value: "artist-credits+release-groups+url-rels")),
              items.contains(URLQueryItem(name: "limit", value: "25")), items.contains(URLQueryItem(name: "offset", value: "0"))
        else { client?.urlProtocol(self, didFailWithError: URLError(.badURL)); return }
        let body = #"{"release-count":1,"release-offset":0,"releases":[{"id":"4ea1844b-5c23-4446-bec0-9e1e2e4d7467","release-group":{"id":"7e9b11f2-4625-45e9-96b3-247e8982a270"},"artist-credit":[{"artist":{"id":"55814ae1-f5aa-4481-9878-05d9faf98c5a"}}],"relations":[{"target-type":"url","type":"free streaming","ended":false,"url":{"resource":"https://www.deezer.com/album/124362732"}}]}]}"#
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type":"application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

private final class NoNetwork: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
    }
    override func stopLoading() {}
}
