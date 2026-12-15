import Foundation

/// Session/configuration failures do not describe a bad recording. Retain
/// the selected row for explicit retry instead of walking the whole queue.
enum DeezerPlaybackConfigurationError: Error, Equatable, Sendable {
    case metadataScopeUnavailable
    case noSourceForSelectedQuality

    static func holdsSelection(_ error: any Error, playbackID: String) -> Bool {
        DeezerPlaybackBoundary.trackID(playbackID) != nil && error is Self
    }
}

/// A catalogue row is not a carrier. During the disabled catalogue rollout,
/// even a row with an apparent carrier and Deezer provenance must not enter
/// an old resolver. This guard does not authorize or resolve playback.
enum DeezerPlaybackBoundary {
    enum Route: Equatable, Sendable {
        case other
        case catalogueTrack(Int64)
        case pendingCarrier(Int64)
        case unsupported
    }

    static func reserves(_ value: String?) -> Bool {
        guard let value else { return false }
        let key = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return key == "deezer" || key.hasPrefix("deezer:")
    }

    static func trackID(_ value: String?) -> Int64? {
        guard let value else { return nil }
        let pieces = value.split(separator: ":", omittingEmptySubsequences: false)
        guard pieces.count == 3, pieces[0] == "deezer", pieces[1] == "track",
              pieces[2].utf8.allSatisfy({ (48...57).contains($0) }),
              let id = Int64(pieces[2]), id > 0, String(id) == pieces[2] else { return nil }
        return id
    }

    static func route(playbackID: String, catalogueID: String? = nil) -> Route {
        if reserves(playbackID) {
            guard let id = trackID(playbackID),
                  catalogueID == nil || catalogueID == playbackID else { return .unsupported }
            return .catalogueTrack(id)
        }
        if reserves(catalogueID) {
            guard let id = trackID(catalogueID),
                  CatalogueCarrierID(playbackID: playbackID) != nil else { return .unsupported }
            return .pendingCarrier(id)
        }
        return .other
    }

    /// Classify the current queue position, not the first occurrence of
    /// a carrier ID elsewhere in the queue. Do not apply stale queue
    /// provenance to radio or another unrelated playback request.
    static func primaryRoute(requestedID: String, activeID: String?,
                             selectedID: String?, selectedCatalogueID: String?) -> Route {
        guard activeID == requestedID, selectedID == requestedID else {
            return route(playbackID:requestedID)
        }
        return route(playbackID:requestedID,catalogueID:selectedCatalogueID)
    }

    /// All Deezer-provenance routes are blocked until the authorized
    /// composition, actual audio verification and full-target QA are ready.
    /// Existing non-Deezer paths deliberately retain their current behavior.
    static func blocksLegacyPlayback(playbackID: String, catalogueID: String? = nil) -> Bool {
        route(playbackID: playbackID, catalogueID: catalogueID) != .other
    }
}


/// Snapshot of one canonical queue selection. Repeated recordings are
/// independent positions. A repeated ID in a newer generation cannot take
/// ownership of the earlier load.
struct DeezerQueuePlaybackIntent: Equatable, Sendable {
    let catalogueID: String
    let generation: Int
    let index: Int

    init?(requestedID: String, activeID: String?, selectedID: String?,
          selectedCatalogueID: String?, generation: Int, index: Int) {
        guard index >= 0, activeID == requestedID, selectedID == requestedID,
              case .catalogueTrack = DeezerPlaybackBoundary.primaryRoute(
                requestedID:requestedID,activeID:activeID,selectedID:selectedID,
                selectedCatalogueID:selectedCatalogueID) else { return nil }
        catalogueID = requestedID
        self.generation = generation
        self.index = index
    }

    func owns(activeID: String?, selectedID: String?, selectedCatalogueID: String?,
              generation: Int, index: Int) -> Bool {
        self == Self(requestedID:catalogueID,activeID:activeID,selectedID:selectedID,
                     selectedCatalogueID:selectedCatalogueID,generation:generation,index:index)
    }
}
