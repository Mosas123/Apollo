import Foundation
import GRDB

/// Derived aliases only; never touches the legacy cache or library.
enum CatalogVerifiedIdentityPersistence {
    static let capacity = 2048
    static let maximumFingerprintBytes = 128 * 1024

    static func migrate(_ db: Database) throws {
        try db.execute(sql: """
            CREATE TABLE catalog_verified_identity (
                scope_key TEXT PRIMARY KEY NOT NULL,
                fingerprint BLOB NOT NULL,
                policy_version INTEGER NOT NULL,
                mbid TEXT NOT NULL,
                proof_path TEXT NOT NULL,
                provider_ids BLOB NOT NULL,
                observed_at DOUBLE NOT NULL,
                expires_at DOUBLE NOT NULL,
                revision TEXT NOT NULL
            )
            """)
        try db.execute(sql: "CREATE INDEX idx_catalog_verified_expiry ON catalog_verified_identity(expires_at)")
    }

    struct Value: Sendable {
        let mbid: UUID
        let path: CatalogVerifiedIdentity.Path
        let providerIDs: [UUID]
        let observedAt: Date
        let expiresAt: Date
    }
    struct Snapshot: Sendable {
        let fingerprint: CatalogIdentityFingerprint
        let value: Value?
        fileprivate let revision: String?
    }
    static func snapshot(_ db: Database, fingerprint: CatalogIdentityFingerprint,
                         now: Date) throws -> Snapshot {
        guard let row = try Row.fetchOne(db, sql: "SELECT * FROM catalog_verified_identity WHERE scope_key = ?",
                                     arguments: [fingerprint.key])
        else { return .init(fingerprint: fingerprint, value: nil, revision: nil) }
        let revision: String = row["revision"]
        let savedFingerprint: Data = row["fingerprint"]
        let version: Int = row["policy_version"]
        let observed: Double = row["observed_at"]
        let expiry: Double = row["expires_at"]
        let mbid: String = row["mbid"]
        let path: String = row["proof_path"]
        let ids: Data = row["provider_ids"]
        let time = now.timeIntervalSince1970
        guard savedFingerprint == fingerprint.data, version == CatalogIdentityFingerprint.policyVersion,
              observed <= time, time < expiry, expiry - observed <= 24 * 60 * 60,
              let uuid = UUID(uuidString: mbid), let kind = CatalogVerifiedIdentity.Path(rawValue: path),
              ids.count <= 4096,
              let providerIDs = try? JSONDecoder().decode([UUID].self, from: ids), !providerIDs.isEmpty
        else { return .init(fingerprint: fingerprint, value: nil, revision: revision) }
        return .init(fingerprint: fingerprint,
                     value: .init(mbid: uuid, path: kind, providerIDs: providerIDs,
                                  observedAt: Date(timeIntervalSince1970: observed),
                                  expiresAt: Date(timeIntervalSince1970: expiry)),
                     revision: revision)
    }

    /// Must execute within a DB write transaction. Compare revision from before
    /// verification; a delayed positive or conflict cannot replace a newer row.
    static func save(_ db: Database, proof: CatalogVerifiedIdentity,
                     replacing snapshot: Snapshot, now: Date) throws {
        try Task.checkCancellation()
        guard proof.valid(at: now), proof.fingerprint == snapshot.fingerprint,
              proof.fingerprint.data.count <= maximumFingerprintBytes else { return }
        let current = try self.snapshot(db, fingerprint: proof.fingerprint, now: now)
        guard current.revision == snapshot.revision else { return }
        if let value = current.value, proof.observedAt < value.observedAt { return }
        if let value = current.value, value.mbid != proof.mbid {
            try delete(db, key: proof.fingerprint.key, revision: current.revision)
            return
        }
        let providerIDs = try JSONEncoder().encode(proof.providerIDs)
        try db.execute(sql: """
            INSERT INTO catalog_verified_identity
              (scope_key, fingerprint, policy_version, mbid, proof_path, provider_ids, observed_at, expires_at, revision)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(scope_key) DO UPDATE SET
              fingerprint = excluded.fingerprint, policy_version = excluded.policy_version,
              mbid = excluded.mbid, proof_path = excluded.proof_path, provider_ids = excluded.provider_ids,
              observed_at = excluded.observed_at, expires_at = excluded.expires_at, revision = excluded.revision
            """, arguments: [proof.fingerprint.key, proof.fingerprint.data, CatalogIdentityFingerprint.policyVersion,
                              proof.mbid.uuidString, proof.path.rawValue, providerIDs,
                              proof.observedAt.timeIntervalSince1970, proof.expiresAt.timeIntervalSince1970,
                              UUID().uuidString])
        try db.execute(sql: "DELETE FROM catalog_verified_identity WHERE expires_at <= ?",
                       arguments: [now.timeIntervalSince1970])
        try db.execute(sql: """
            DELETE FROM catalog_verified_identity WHERE scope_key IN (
                SELECT scope_key FROM catalog_verified_identity
                ORDER BY observed_at DESC, scope_key ASC LIMIT -1 OFFSET ?
            )
            """, arguments: [capacity])
    }

    static func invalidate(_ db: Database, conflict: CatalogIdentityConflict,
                           snapshot: Snapshot, now: Date) throws {
        try Task.checkCancellation()
        guard conflict.fingerprint == snapshot.fingerprint, snapshot.value != nil else { return }
        let current = try self.snapshot(db, fingerprint: conflict.fingerprint, now: now)
        guard current.revision == snapshot.revision, current.value != nil else { return }
        try delete(db, key: conflict.fingerprint.key, revision: snapshot.revision)
    }
    private static func delete(_ db: Database, key: String, revision: String?) throws {
        guard let revision else { return }
        try db.execute(sql: "DELETE FROM catalog_verified_identity WHERE scope_key = ? AND revision = ?",
                       arguments: [key, revision])
    }
}
