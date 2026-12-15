import Foundation
#if canImport(ApolloTube)
import ApolloTube
#endif

/// A catalogue recording stays the queue/library identity. Only the provider
/// ID is sent to ApolloTube; playback uses the same result as other songs.
enum DeezerCarrierHandoff {
    static func matches(_ selected: SongItem, _ candidate: SongItem) -> Bool {
        guard DeezerPlaybackBoundary.trackID(selected.videoId) != nil,
              selected.catalogID == selected.videoId,
              selected.contentKind == nil || selected.contentKind == .music,
              selected.recordingPreference != .musicVideo,
              let id = CatalogueCarrierID(playbackID: candidate.videoId),
              case .youtube = id,
              candidate.isVideo != true,
              !MusicRecordingSelectionPolicy.isVideoRecording(candidate.musicVideoType),
              let artist = selected.artists.first?.name,
              MusicVersionPolicy.isCompatible(candidateTitle: candidate.title, requestedExplicit: selected.isExplicit)
        else { return false }
        if let wanted = selected.isrc, let observed = candidate.isrc,
           !wanted.isEmpty, !observed.isEmpty,
           wanted.replacingOccurrences(of: "-", with: "").uppercased() != observed.replacingOccurrences(of: "-", with: "").uppercased() {
            return false
        }
        return candidate.artists.contains { credit in
            TextMatch.verifiedAudioSource(wantedTitle: selected.title, wantedArtist: artist,
                wantedAlbum: selected.album, wantedDuration: selected.duration,
                candidateTitle: candidate.title, candidateArtist: credit.name,
                candidateAlbum: candidate.album, candidateDuration: candidate.duration)
        }
    }

    static func searchQueries(for selected: SongItem) -> [String] {
        // Try the original credit/edition before the existing simplified query.
        // Matching still uses the unchanged canonical selection, not the query.
        let artist = selected.artists.first?.name ?? ""
        var seen = Set<String>()
        return [selected.title, TextMatch.queryTitle(selected.title)].map { title in
            [artist, title].filter { !$0.isEmpty }.joined(separator: " ")
        }.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    static func candidates(for selected: SongItem, rows: [SongItem]) -> [SongItem] {
        var seen = Set<String>()
        // Provider order within each group; a second valid hit is a fallback,
        // not an error. Prefer explicitly identified album audio.
        let ordered = rows.filter { $0.musicVideoType == "MUSIC_VIDEO_TYPE_ATV" }
            + rows.filter { $0.musicVideoType != "MUSIC_VIDEO_TYPE_ATV" }
        return ordered.filter { matches(selected, $0) && seen.insert($0.videoId).inserted }
    }

    static func audioURL(_ result: PlaybackResult) -> URL? {
        guard let parts = URLComponents(string: result.streamUrl),
              ["https", "http"].contains(parts.scheme?.lowercased() ?? ""),
              let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil,
              parts.fragment == nil,
              result.mimeType.lowercased().hasPrefix("audio/") ||
                result.mimeType.lowercased().hasPrefix("application/ogg")
        else { return nil }
        return parts.url
    }

    static func bindYouTube(_ result: PlaybackResult, carrier: SongItem, selected: SongItem) -> PlaybackResult? {
        guard matches(selected, carrier), result.videoId == carrier.videoId,
              audioURL(result) != nil,
              !MusicRecordingSelectionPolicy.isVideoRecording(result.musicVideoType),
              result.musicVideoType == "MUSIC_VIDEO_TYPE_ATV" || !result.hasRealVideo
        else { return nil }
        if let duration = result.duration, duration > 0, selected.duration > 0,
           abs(Double(duration) - Double(selected.duration)) > Double(max(8, selected.duration / 30)) {
            return nil
        }
        return PlaybackResult(streamUrl: result.streamUrl, itag: result.itag,
            mimeType: result.mimeType, bitrate: result.bitrate, audioQuality: result.audioQuality,
            videoId: selected.videoId, title: selected.title, author: selected.artists.filter { !$0.name.isEmpty }.map(\.name).joined(separator: ", "),
            duration: selected.duration > 0 ? selected.duration : result.duration,
            expiresInSeconds: result.expiresInSeconds, clientName: result.clientName,
            musicVideoType: result.musicVideoType, hasVideoContent: false, muxedStreamUrl: nil,
            loudnessDb: result.loudnessDb)
    }
}
