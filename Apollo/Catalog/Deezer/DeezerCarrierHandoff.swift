import Foundation
#if canImport(ApolloTube)
import ApolloTube
#endif

/// A catalogue recording stays the queue/library identity. Only the provider
/// ID is sent to ApolloTube; playback uses the same result as other songs.
enum DeezerCarrierHandoff {
    static func rejection(_ selected: SongItem, _ candidate: SongItem) -> String? {
        guard DeezerPlaybackBoundary.trackID(selected.videoId) != nil,
              selected.catalogID == selected.videoId,
              selected.contentKind == nil || selected.contentKind == .music,
              selected.recordingPreference != .musicVideo,
              let id = CatalogueCarrierID(playbackID: candidate.videoId),
              case .youtube = id else { return "identity" }
        guard candidate.isVideo != true,
              !MusicRecordingSelectionPolicy.isVideoRecording(candidate.musicVideoType) else { return "video" }
        guard MusicVersionPolicy.isCompatible(candidateTitle: candidate.title, requestedExplicit: selected.isExplicit) else { return "explicit" }
        if let wanted = selected.isrc, let observed = candidate.isrc,
           !wanted.isEmpty, !observed.isEmpty,
           wanted.replacingOccurrences(of: "-", with: "").uppercased() != observed.replacingOccurrences(of: "-", with: "").uppercased() {
            return "isrc"
        }
        return TextMatch.catalogueAudioRejection(
            wantedTitle: selected.title, wantedArtists: selected.artists.map(\.name),
            wantedAlbum: selected.album, wantedDuration: selected.duration,
            candidateTitle: candidate.title, candidateArtists: candidate.artists.map(\.name),
            candidateAlbum: candidate.album, candidateDuration: candidate.duration)?.rawValue
    }

    static func matches(_ selected: SongItem, _ candidate: SongItem) -> Bool {
        rejection(selected, candidate) == nil
    }

    /// Fixed reason codes only; no URL, credentials,
    /// provider installation information, or raw response bodies.
    static func rejectionSummary(for selected: SongItem, rows: [SongItem]) -> String {
        var counts: [String: Int] = [:]
        for row in rows {
            if let reason = rejection(selected, row) { counts[reason, default: 0] += 1 }
        }
        return counts.keys.sorted().map { "\($0):\(counts[$0, default: 0])" }.joined(separator: ",")
    }

    static func jioRejection(_ selected: SongItem, _ candidate: MusicCatalogTrack) -> String? {
        guard candidate.isStreamable, candidate.id.source == .jiosaavn else { return "unavailable" }
        let evidence = candidate.jioMetadata
        if let evidence, !evidence.conflicts.isEmpty { return "metadataConflict" }
        let title = TextMatch.decodeProviderEntities(candidate.title)
        guard MusicVersionPolicy.isCompatible(candidateTitle: title, requestedExplicit: selected.isExplicit) else { return "explicit" }
        if let a = selected.isrc, let b = candidate.isrc, !a.isEmpty, !b.isEmpty,
           a.replacingOccurrences(of: "-", with: "").uppercased() != b.replacingOccurrences(of: "-", with: "").uppercased() {
            return "isrc"
        }
        return TextMatch.catalogueAudioRejection(
            wantedTitle: selected.title, wantedArtists: selected.artists.map(\.name),
            wantedAlbum: selected.album, wantedDuration: selected.duration,
            candidateTitle: title, candidateArtists: (evidence?.atomicCredits ?? [candidate.artist]).map(TextMatch.decodeProviderEntities),
            // Jio's catalogue often has no ISRC and a different release.
            // Preserve the pre-PM08 positive timing requirement; an album
            // alone must neither authorize a row nor veto the same recording.
            // Use observed album only to rank already verified rows below.
            candidateAlbum: nil, candidateDuration: evidence == nil ? candidate.durationSeconds : evidence?.duration,
            candidateCreditsAreAtomic: evidence?.atomicCredits != nil)?.rawValue
    }

    /// Stable ordering of verified Jio candidates only. Strong code first,
    /// then matching album; absence or difference is not a recording veto.
    /// The caller retains its existing query and stream-attempt budgets.
    static func jioRankedCandidates(_ selected: SongItem, rows: [MusicCatalogTrack]) -> [MusicCatalogTrack] {
        let wantedCode = selected.isrc.flatMap(DeezerExactCode.normalizedISRC)
        let wantedAlbum = TextMatch.normalize(selected.album ?? "")
        func rank(_ candidate: MusicCatalogTrack) -> Int {
            let code = candidate.isrc.flatMap(DeezerExactCode.normalizedISRC)
            let album = TextMatch.normalize(candidate.jioMetadata?.album.map(TextMatch.decodeProviderEntities) ?? "")
            return (wantedCode != nil && wantedCode == code ? 2 : 0)
                + (!wantedAlbum.isEmpty && wantedAlbum == album ? 1 : 0)
        }
        return rows.enumerated().sorted { a, b in
            let x = rank(a.element), y = rank(b.element)
            return x == y ? a.offset < b.offset : x > y
        }.map(\.element)
    }

    static func searchQueries(for selected: SongItem) -> [String] {
        // Try the original credit/edition before the existing simplified query.
        // Matching still uses the unchanged canonical selection, not the query.
        let artist = selected.artists.first?.name ?? ""
        var seen = Set<String>()
        var queries = [selected.title, TextMatch.queryTitle(selected.title)].map { title in
            [artist, title].filter { !$0.isEmpty }.joined(separator: " ")
        }
        if let credited = TextMatch.catalogueCollaborationQuery(title: selected.title, artists: selected.artists.map(\.name)) {
            queries.insert(credited, at: min(1, queries.count))
        }
        return queries.filter { !$0.isEmpty && seen.insert($0).inserted }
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
