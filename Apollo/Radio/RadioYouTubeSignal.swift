import Foundation

/// Co-listening neighbours of one song, from YouTube Music's own song radio
/// (`RDAMVM`). Only names (title + artist) are used: the radio matches them
/// in the primary catalogue and nothing is ever played from YouTube, so no video can reach
/// the queue. If YouTube changes or fails, the radio simply goes on without
/// this signal.
actor RadioYouTubeSignal {
    static let shared = RadioYouTubeSignal()

    struct Neighbour: Codable, Sendable, Equatable {
        let title: String
        let artist: String
    }

    private static let ttl: TimeInterval = 7 * 24 * 60 * 60
    /// Official audio tracks and official music videos are the song itself;
    /// user uploads (covers, lyric videos, live clips) are not.
    private static let songTypes: Set<String> = ["MUSIC_VIDEO_TYPE_ATV", "MUSIC_VIDEO_TYPE_OMV"]

    func neighbours(ofVideoID videoID: String, limit: Int = 20) async -> [Neighbour] {
        let cacheKey = "youtube.rdamvm.\(videoID)"
        if let cached = await RadioDiscoveryCache.shared.load([Neighbour].self, for: cacheKey) {
            return Array(cached.prefix(limit))
        }
        guard let json = try? await InnerTubeClient.apolloShared.next(
            videoId: videoID,
            playlistId: "RDAMVM\(videoID)"
        ).value, let entries = Self.panelEntries(json) else { return [] }

        var result: [Neighbour] = []
        var seen = Set<String>()
        for entry in entries {
            guard let renderer = entry["playlistPanelVideoRenderer"] as? [String: Any],
                  let id = renderer["videoId"] as? String, id != videoID else { continue }
            if let type = VideoAvailability.rowMusicVideoType(renderer), !Self.songTypes.contains(type) {
                continue
            }
            guard let title = InnerTubeJSON.runsText(renderer["title"] as? [String: Any]) else { continue }
            let byline = renderer["longBylineText"] as? [String: Any]
                ?? renderer["shortBylineText"] as? [String: Any]
            guard let artist = ArtistCredits.parse(runs: InnerTubeJSON.rawRuns(byline)).first?.name,
                  !artist.isEmpty else { continue }
            let identity = "\(TextMatch.normalizeTitle(title))|\(TextMatch.normalizeArtist(artist))"
            guard seen.insert(identity).inserted else { continue }
            result.append(Neighbour(title: title, artist: artist))
            if result.count >= 30 { break }
        }
        if !result.isEmpty {
            await RadioDiscoveryCache.shared.store(result, for: cacheKey, ttl: Self.ttl)
        }
        Log.player.info("RADIO_YOUTUBE neighbours=\(result.count) video=\(videoID)")
        return Array(result.prefix(limit))
    }

    private static func panelEntries(_ json: [String: Any]) -> [[String: Any]]? {
        guard let contents = json["contents"] as? [String: Any],
              let singleColumn = contents["singleColumnMusicWatchNextResultsRenderer"] as? [String: Any],
              let tabbed = singleColumn["tabbedRenderer"] as? [String: Any],
              let watchNext = tabbed["watchNextTabbedResultsRenderer"] as? [String: Any],
              let tabs = watchNext["tabs"] as? [[String: Any]],
              let tabRenderer = tabs.first?["tabRenderer"] as? [String: Any],
              let content = tabRenderer["content"] as? [String: Any],
              let queue = content["musicQueueRenderer"] as? [String: Any],
              let queueContent = queue["content"] as? [String: Any],
              let panel = queueContent["playlistPanelRenderer"] as? [String: Any] else { return nil }
        return panel["contents"] as? [[String: Any]]
    }
}
