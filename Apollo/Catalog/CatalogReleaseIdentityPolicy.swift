import Foundation

/// M2: release-group identity only. A confirmed group does not make editions
/// interchangeable and never changes native release or track IDs.
enum CatalogReleaseIdentityPolicy {
    struct NativeRelease: Codable, Sendable {
        let id: Int64
        let artistID: Int64
        let upc: String?
        let trackCount: Int
        let trackIDs: [Int64]
        /// Exact recording codes in native track order; nil if any are unproven.
        let orderedISRCs: [String]?
    }

    struct ArtistEvidence: Sendable {
        let nativeArtistID: Int64
        let decision: CatalogArtistIdentityPolicy.Decision
    }

    struct ReleaseEvidence: Sendable {
        let releaseID: UUID
        let groupID: UUID
        let groupArtistIDs: [UUID]
        let releaseArtistIDs: [UUID]
        /// Active exact URL relations only, as decoded by the provider client.
        let deezerURLs: [URL]
        let barcode: String?
        let trackCount: Int?
        /// Exact unambiguous recording codes from full release media in order.
        let orderedISRCs: [String]?
    }

    struct Assessment: Sendable {
        let decision: Decision
        let candidates: [ReleaseEvidence]
        init(_ decision: Decision, candidates: [ReleaseEvidence] = []) {
            self.decision = decision; self.candidates = candidates
        }
    }

    enum Decision: Equatable, Sendable {
        case verified(UUID)
        case conflict
        case unknown
    }

    private static func codes(_ raw: [String]?, count: Int) -> [String]? {
        guard let raw, raw.count == count else { return nil }
        let normalized = raw.compactMap(DeezerExactCode.normalizedISRC)
        return normalized.count == count ? normalized : nil
    }

    /// A conclusive response must contain every scoped candidate; errors or
    /// incomplete provider results cannot authorize a persistent association.
    static func identify(native: NativeRelease, artist: ArtistEvidence,
                         candidates: [ReleaseEvidence], complete: Bool) -> Decision {
        guard complete, native.id > 0, native.artistID > 0,
              artist.nativeArtistID == native.artistID,
              case .verified(let artistMBID) = artist.decision,
              native.trackCount > 0, native.trackIDs.count == native.trackCount,
              native.trackIDs.allSatisfy({ $0 > 0 }),
              Set(native.trackIDs).count == native.trackCount
        else { return .unknown }

        let exactURL = "https://www.deezer.com/album/\(native.id)"
        let direct = candidates.filter { row in
            row.deezerURLs.contains { $0.absoluteString == exactURL }
        }
        let barcode = native.upc.flatMap(DeezerExactCode.normalizedUPC)
        let barcodeRows = candidates.filter { row in
            guard let barcode, let value = row.barcode else { return false }
            return DeezerExactCode.normalizedUPC(value) == barcode
        }
        // A conflicting exact barcode claim is not ignored just because a
        // direct URL exists. Neither path picks an arbitrary first release.
        let relevant = direct + barcodeRows
        guard !relevant.isEmpty else { return .unknown }
        let groups = Set(relevant.map(\.groupID))
        guard groups.count == 1 else { return .conflict }
        guard relevant.allSatisfy({
            $0.groupArtistIDs.contains(artistMBID) && $0.releaseArtistIDs.contains(artistMBID)
        }), let group = groups.first else { return .unknown }

        // Exact active URL + verified artist + unanimous group is group-level
        // evidence. A different track count or barcode may describe a revision.
        if !direct.isEmpty { return .verified(group) }

        // Barcode alone is not enough, even when title, date and count agree.
        // Require an independently corroborating complete ordered ISRC list.
        guard let nativeCodes = codes(native.orderedISRCs, count: native.trackCount),
              barcodeRows.contains(where: { row in
                  row.trackCount == native.trackCount &&
                  codes(row.orderedISRCs, count: native.trackCount) == nativeCodes
              })
        else { return .unknown }
        return .verified(group)
    }
}
