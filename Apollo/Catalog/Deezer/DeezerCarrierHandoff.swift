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
        return TextMatch.cataloguePlaybackRejection(
            wantedTitle:selected.title,wantedArtists:selected.artists.map(\.name),wantedAlbum:selected.album,
            wantedDuration:selected.duration,wantedISRC:selected.isrc,candidateTitle:candidate.title,
            candidateArtists:candidate.artists.map(\.name),candidateAlbum:candidate.album,
            candidateDuration:candidate.duration,candidateISRC:candidate.isrc)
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
        // The parser clears invalid or contradictory ISRC; treat that code as absent.
        // Other contradictory structured metadata still fails closed.
        if let evidence, !evidence.conflicts.subtracting(["isrc"]).isEmpty { return "metadataConflict" }
        let title = TextMatch.decodeProviderEntities(candidate.title)
        guard MusicVersionPolicy.isCompatible(candidateTitle: title, requestedExplicit: selected.isExplicit) else { return "explicit" }
        return TextMatch.cataloguePlaybackRejection(
            wantedTitle:selected.title,wantedArtists:selected.artists.map(\.name),wantedAlbum:selected.album,
            wantedDuration:selected.duration,wantedISRC:selected.isrc,candidateTitle:title,
            candidateArtists:(evidence?.atomicCredits ?? [candidate.artist]).map(TextMatch.decodeProviderEntities),
            candidateAlbum:evidence?.album.map(TextMatch.decodeProviderEntities),
            candidateDuration:evidence == nil ? candidate.durationSeconds : evidence?.duration,
            candidateISRC:candidate.isrc,candidateCreditsAreAtomic:evidence?.atomicCredits != nil,requiresTiming:true)
    }

    /// Stable ordering of verified Jio candidates only. Title and timing first,
    /// code and album as tie-breaks; ambiguous conflicts still fail closed.
    /// The caller retains its existing query and stream-attempt budgets.
    static func jioRankedCandidates(_ selected: SongItem, rows: [MusicCatalogTrack]) -> [MusicCatalogTrack] {
        func rank(_ candidate: MusicCatalogTrack) -> Int {
            TextMatch.cataloguePlaybackRank(wantedTitle:selected.title,wantedAlbum:selected.album,
                wantedDuration:selected.duration,wantedISRC:selected.isrc,
                candidateTitle:TextMatch.decodeProviderEntities(candidate.title),
                candidateAlbum:candidate.jioMetadata?.album.map(TextMatch.decodeProviderEntities),
                candidateDuration:candidate.jioMetadata == nil ? candidate.durationSeconds : candidate.jioMetadata?.duration,
                candidateISRC:candidate.isrc,wantedArtists:selected.artists.map(\.name),
                candidateArtists:(candidate.jioMetadata?.atomicCredits ?? [candidate.artist]).map(TextMatch.decodeProviderEntities))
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
        func rank(_ row: SongItem) -> Int {
            TextMatch.cataloguePlaybackRank(wantedTitle:selected.title,wantedAlbum:selected.album,
                wantedDuration:selected.duration,wantedISRC:selected.isrc,candidateTitle:row.title,
                candidateAlbum:row.album,candidateDuration:row.duration,candidateISRC:row.isrc,
                wantedArtists:selected.artists.map(\.name),candidateArtists:row.artists.map(\.name))
        }
        let ordered = rows.enumerated().filter { matches(selected,$0.element) }.sorted { a,b in
            let atvA = a.element.musicVideoType == "MUSIC_VIDEO_TYPE_ATV"
            let atvB = b.element.musicVideoType == "MUSIC_VIDEO_TYPE_ATV"
            if atvA != atvB { return atvA }
            let x = rank(a.element), y = rank(b.element)
            return x == y ? a.offset < b.offset : x > y
        }.map(\.element)
        return ordered.filter { seen.insert($0.videoId).inserted }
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

    /// Search establishes recording identity; a player response can omit its
    /// music type even for an exact, verified art track with cover-still video.
    /// Never accept an explicit conflicting video type or an untyped video
    /// without positive audio identity from the exact search row.
    static func youtubeBindingRejection(_ result: PlaybackResult, carrier: SongItem, selected: SongItem) -> String? {
        if let reason = rejection(selected, carrier) { return "row_" + reason }
        guard result.videoId == carrier.videoId else { return "providerID" }
        guard audioURL(result) != nil else { return "audioURL" }
        guard !MusicRecordingSelectionPolicy.isVideoRecording(result.musicVideoType) else { return "videoType" }
        let officialAudioTypes: Set<String> = ["MUSIC_VIDEO_TYPE_ATV", "MUSIC_VIDEO_TYPE_OFFICIAL_SOURCE_MUSIC"]
        let resolvedAudio = result.musicVideoType.map { officialAudioTypes.contains($0) } == true
        let rowAudio = carrier.musicVideoType.map { officialAudioTypes.contains($0) } == true
        // Inherit only missing typing, never override a non-nil contradictory type.
        guard resolvedAudio || !result.hasRealVideo || (result.musicVideoType == nil && rowAudio) else {
            return "unverifiedVideo"
        }
        if let duration = result.duration, duration > 0, selected.duration > 0,
           abs(Double(duration) - Double(selected.duration)) > Double(max(8, selected.duration / 30)) {
            return "duration"
        }
        return nil
    }

    /// A MusicBrainz relation only nominates a provider ID. Require the
    /// freshly resolved row's independent title, credits, duration and an
    /// explicit audio type before the existing canonical handoff.
    static func bindWitnessYouTube(_ result: PlaybackResult, selected: SongItem,
                                   witness: CatalogueRecordingWitness) -> PlaybackResult? {
        guard result.videoId == witness.youtubeID,
              witness.matchesSelection(title:selected.title,artists:selected.artists.map(\.name),duration:selected.duration,code:TextMatch.cataloguePlaybackISRC(selected.isrc)),
              let title = result.title, let author = result.author, !author.isEmpty,
              let duration = result.duration, (1...86400).contains(duration),
              selected.duration == witness.duration, abs(duration - witness.duration) <= 2,
              let type = result.musicVideoType,
              ["MUSIC_VIDEO_TYPE_ATV","MUSIC_VIDEO_TYPE_OFFICIAL_SOURCE_MUSIC"].contains(type) else { return nil }
        var carrier = selected
        carrier.videoId = result.videoId
        carrier.catalogID = nil
        carrier.title = title
        carrier.artists = [YTArtist(name:author,id:nil)]
        carrier.album = nil
        carrier.duration = duration
        carrier.isrc = nil
        carrier.isVideo = nil
        carrier.musicVideoType = type
        // If the actual official carrier omits secondary credits, a unique
        // recording witness with the exact selected Deezer and carrier IDs
        // supplies that missing evidence only after the independent checks.
        if rejection(selected,carrier) == "performer",
           TextMatch.catalogueCorroboratedCreditOmission(wantedTitle:selected.title,wantedArtists:selected.artists.map(\.name),
            wantedAlbum:selected.album,wantedDuration:selected.duration,candidateTitle:title,candidateArtists:[author],
            candidateAlbum:nil,candidateDuration:duration) {
            carrier.artists = selected.artists
        }
        return bindYouTube(result,carrier:carrier,selected:selected)
    }

    static func bindYouTube(_ result: PlaybackResult, carrier: SongItem, selected: SongItem) -> PlaybackResult? {
        guard youtubeBindingRejection(result, carrier: carrier, selected: selected) == nil else { return nil }
        return PlaybackResult(streamUrl: result.streamUrl, itag: result.itag,
            mimeType: result.mimeType, bitrate: result.bitrate, audioQuality: result.audioQuality,
            videoId: selected.videoId, title: selected.title, author: selected.artists.filter { !$0.name.isEmpty }.map(\.name).joined(separator: ", "),
            duration: selected.duration > 0 ? selected.duration : result.duration,
            expiresInSeconds: result.expiresInSeconds, clientName: result.clientName,
            musicVideoType: result.musicVideoType ?? carrier.musicVideoType, hasVideoContent: false, muxedStreamUrl: nil,
            loudnessDb: result.loudnessDb)
    }
}
