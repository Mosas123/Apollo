import Foundation

/// An unavailable selected quality does not describe a bad recording. Retain
/// the selected row for explicit retry instead of walking the whole queue.
enum DeezerPlaybackUnavailableError: Error, Equatable, Sendable {
    case noSourceForSelectedQuality

    static func holdsSelection(_ error: any Error, playbackID: String) -> Bool {
        DeezerPlaybackBoundary.trackID(playbackID) != nil && error is Self
    }
}

/// A catalogue row is not a carrier. Keep qualified IDs out of provider
/// APIs that accept only their own IDs.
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

    /// Deezer IDs must enter through the catalogue adapter, not a raw
    /// provider lookup.
    /// Existing non-Deezer paths deliberately retain their current behavior.
    static func blocksLegacyPlayback(playbackID: String, catalogueID: String? = nil) -> Bool {
        route(playbackID: playbackID, catalogueID: catalogueID) != .other
    }
}
