import Foundation

/// Public landing-page routing, independent of live API access.
enum DeezerNavigation {
    static func shareURL(_ key: String, kind: DeezerSearchKind) -> URL? {
        let prefix = "deezer:\(kind.rawValue):"
        guard key.hasPrefix(prefix) else { return nil }
        let raw = String(key.dropFirst(prefix.count))
        guard let id = Int64(raw), id > 0, String(id) == raw else { return nil }
        return URL(string:"https://www.deezer.com/\(kind.rawValue)/\(id)")
    }

    static func songShareURL(_ song: SongItem) -> URL? {
        switch DeezerPlaybackBoundary.route(playbackID:song.videoId,catalogueID:song.catalogID) {
        case .catalogueTrack(let id), .pendingCarrier(let id):
            return shareURL("deezer:track:\(id)",kind:.track)
        case .other, .unsupported: return nil
        }
    }

    static func shareURL(_ key: String, kind: DeezerSearchKind, legacy: () -> URL?) -> URL? {
        if DeezerPlaybackBoundary.reserves(key) { return shareURL(key,kind:kind) }
        return legacy()
    }

    /// Queue selection is distinct from media admission. Only a complete
    /// canonical track can cross this UI boundary; legacy carrier fallback
    /// remains blocked by the playback boundary.
    static func canSelectCanonicalSong(_ song: SongItem) -> Bool {
        DeezerPlaybackBoundary.trackID(song.videoId) != nil && song.catalogID == song.videoId
    }

    static func blocksSong(_ song: SongItem) -> Bool {
        DeezerPlaybackBoundary.blocksLegacyPlayback(playbackID:song.videoId,catalogueID:song.catalogID)
    }

    static func blocksItem(_ item: YTItem) -> Bool {
        if case .song(let song) = item { return blocksSong(song) }
        return DeezerPlaybackBoundary.reserves(item.id)
    }
}
