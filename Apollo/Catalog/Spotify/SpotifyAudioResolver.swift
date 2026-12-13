import Foundation

/// Bridges a Spotify catalogue track to a YouTube audio id. Spotify remains
/// the metadata source; YouTube is only asked for a streamable carrier. The
/// match is cached so repeated taps and queue rebuilds do not re-search.
@MainActor
final class SpotifyAudioResolver {
    static let shared = SpotifyAudioResolver()

    private var cache: [String: SongItem] = [:]
    private var inflight: [String: Task<SongItem?, Never>] = [:]

    // Keep the existing carrier-based player contract, but never lose the
    // catalogue key when older/imported rows lack catalogID.
    nonisolated static func originalCatalogID(sourceID: String, catalogID: String?) -> String? {
        guard sourceID.hasPrefix("spotify:"), !sourceID.isEmpty else { return catalogID }
        return sourceID
    }

    private func preservingIdentity(_ carrier: SongItem, for original: SongItem) -> SongItem {
        var result = carrier
        result.catalogID = Self.originalCatalogID(sourceID: original.videoId, catalogID: original.catalogID)
        return result
    }

    func cached(_ videoId: String) -> SongItem? {
        guard var result = cache[videoId] else { return nil }
        result.catalogID = Self.originalCatalogID(sourceID: videoId, catalogID: result.catalogID)
        return result
    }

    func resolve(_ song: SongItem) async -> SongItem? {
        if song.contentKind != .episode,
           let stub = CatalogTrack.spotifyStub(from: song) {
            Task { await CatalogEnrichmentWorker.shared.enqueue([stub]) }
        }

        if let cached = cached(song.videoId) { return cached }

        // Podcasts come from Spotify as metadata only. Resolve the publisher's
        // RSS enclosure and a YouTube carrier at the same time and use whichever
        // arrives first, so a slow feed can never stall playback.
        if song.contentKind == .episode || song.videoId.hasPrefix("spotify:episode:") {
            return await resolvePodcastEpisode(song)
        }

        // Single-flight per Spotify track ID without serializing unrelated songs
        // behind slow or superseded lookups (SearchService isolates each call).
        if let existing = inflight[song.videoId] {
            return await existing.value
        }
        let id = song.videoId
        let task = Task { @MainActor [weak self] () -> SongItem? in
            guard let self else { return nil }
            let resolveStart = PlaybackPerf.now()
            let result = await self.resolveOne(song).map { self.preservingIdentity($0, for: song) }
            let resolveMs = PlaybackPerf.elapsedMs(since: resolveStart)
            if let result { self.cache[id] = result }
            self.inflight.removeValue(forKey: id)
            Log.perf.info(
                "PERF_SPOTIFY id=\(id) outcome=\(result != nil ? "ok" : "nil") queueWaitMs=0 resolveMs=\(resolveMs) resolvedId=\(result?.videoId ?? "nil")"
            )
            return result
        }
        inflight[id] = task
        return await task.value
    }

    private enum PodcastCarrier: Sendable {
        case rss(PodcastAudioMatch)
        case youtube(SongItem)
    }

    @MainActor
    private final class PodcastRaceState {
        private var continuation: CheckedContinuation<PodcastCarrier?, Never>?
        private var remaining = 2

        init(_ continuation: CheckedContinuation<PodcastCarrier?, Never>) {
            self.continuation = continuation
        }

        func finish(_ value: PodcastCarrier?) {
            if let value {
                finishOnce(value)
            } else {
                remaining -= 1
                if remaining == 0 { finishOnce(nil) }
            }
        }

        private func finishOnce(_ value: PodcastCarrier?) {
            guard let continuation else { return }
            self.continuation = nil
            continuation.resume(returning: value)
        }
    }

    /// This is an unstructured race on purpose: a structured task group waits
    /// for the losing child before returning, which put the 8 s RSS timeout
    /// back on the podcast play path. The first usable carrier wins.
    private func firstPodcastCarrier(for song: SongItem) async -> PodcastCarrier? {
        await withCheckedContinuation { continuation in
            let state = PodcastRaceState(continuation)
            Task { @MainActor in
                let match = await PodcastAudioResolver.shared.resolve(for: song)
                state.finish(match.map { .rss($0) })
            }
            Task { @MainActor in
                let resolved = await PodcastYouTubeResolver.shared.resolve(for: song)
                state.finish(resolved.map { .youtube($0) })
            }
        }
    }

    /// RSS and YouTube race each other; the first playable carrier wins.
    private func resolvePodcastEpisode(_ song: SongItem) async -> SongItem? {
        let carrier = await firstPodcastCarrier(for: song)

        switch carrier {
        case .rss(let match):
            var resolved = song
            resolved.videoId = MusicCatalogID(
                source: .podcast,
                rawValue: match.audioURL.absoluteString
            ).storageKey
            resolved.sourceAttribution = "Podcast RSS · \(match.feedTitle)"
            if let artwork = match.artworkURL {
                resolved.thumbnailUrl = artwork.absoluteString
            }
            let identified = preservingIdentity(resolved, for: song)
            cache[song.videoId] = identified
            return identified
        case .youtube(let resolved):
            let identified = preservingIdentity(resolved, for: song)
            cache[song.videoId] = identified
            return identified
        case nil:
            Log.searchView.error("No podcast audio match for \(song.videoId)")
            return nil
        }
    }

    private func resolveOne(_ song: SongItem) async -> SongItem? {
        let title = TextMatch.queryTitle(song.title)
        guard !title.isEmpty else { return nil }
        let artists = TextMatch.performerActs(song.artists.map(\.name))
        // Bounded alternatives: primary credit, another credited act, release.
        // Never relax the candidate validation for a broader search.
        var queries: [String] = []
        func addQuery(_ parts: [String]) {
            let query = parts.filter { !$0.isEmpty }.joined(separator: " ")
            guard !query.isEmpty, !queries.contains(query) else { return }
            queries.append(query)
        }
        addQuery([title, artists.first ?? ""])
        if artists.count > 1 { addQuery([title, artists[1]]) }
        if let album = song.album, !album.isEmpty {
            addQuery([title, artists.first ?? "", album])
        }

        var match: SongItem?
        for query in queries.prefix(3) {
            guard !Task.isCancelled else { return nil }
            do {
                let json = try await SearchService.shared.search(query: query)
                guard !Task.isCancelled else { return nil }
                let candidates = SearchParser.parseSearchResults(from: json)
                    .flatMap(\.items)
                    .compactMap { item -> SongItem? in
                        guard case .song(let candidate) = item,
                              !SpotifyCatalogID.isSpotify(candidate.videoId) else { return nil }
                        return candidate
                    }
                if let best = bestCandidate(for: song, in: candidates) {
                    match = best
                    break
                }
            } catch {
                guard !Task.isCancelled else { return nil }
                Log.searchView.error("Spotify audio search attempt failed")
            }
        }
        guard let best = match else {
            guard !Task.isCancelled else { return nil }
            if let fallback = await fallbackCandidate(for: song) {
                return preservingIdentity(fallback, for: song)
            }
            Log.searchView.error("No audio match for Spotify track")
            return nil
        }

        var resolved = best
        resolved.title = song.title
        resolved.artists = song.artists
        resolved.album = song.album
        resolved.albumId = song.albumId
        resolved.duration = song.duration > 0 ? song.duration : best.duration
        // The playable carrier is usually a YouTube upload, but the visible
        // artwork must stay the catalogue cover. Otherwise the player shows a
        // 480p video still instead of the release art.
        resolved.thumbnailUrl = song.thumbnailUrl ?? best.thumbnailUrl
        resolved.catalogID = song.catalogID
        resolved.isrc = song.isrc ?? best.isrc
        resolved.isExplicit = song.isExplicit
        resolved.contentKind = song.contentKind ?? best.contentKind
        resolved.recordingPreference = song.recordingPreference ?? best.recordingPreference
        resolved.thumbnailUrl = song.thumbnailUrl
        resolved.isExplicit = song.isExplicit
        resolved.viewCount = nil
        resolved.year = song.year
        resolved.recordingPreference = .albumAudio
        resolved.contentKind = .music
        // Keep the radio's reason ("Similar to…", "Listened together") on
        // the playable copy, or the queue can't say where a song came from.
        resolved.stationReason = song.stationReason

        return resolved
    }

    /// When YouTube has no carrier, ask the formal audio providers. ISRC is
    /// used when both sides expose it; otherwise metadata decides.
    private func fallbackCandidate(for song: SongItem) async -> SongItem? {
        var isrc = song.isrc
        if isrc == nil, let spotifyID = Self.originalCatalogID(sourceID: song.videoId, catalogID: song.catalogID).flatMap(SpotifyCatalogID.rawID) {
            isrc = await CatalogIdentityStore.isrc(forSpotifyTrackID: spotifyID)
        }

        let registry = AudioProviderRegistry.forQuality(SettingsStore.shared.activeStreamingMode)
        guard let match = await registry.bestCandidate(for: song, isrc: isrc) else { return nil }
        guard MusicVersionPolicy.isCompatible(
            candidateTitle: match.song.title,
            requestedExplicit: song.isExplicit
        ) else { return nil }

        var resolved = match.song
        resolved.title = song.title
        resolved.artists = song.artists
        resolved.album = song.album
        resolved.albumId = song.albumId
        resolved.duration = song.duration > 0 ? song.duration : match.song.duration
        resolved.thumbnailUrl = song.thumbnailUrl ?? match.song.thumbnailUrl
        resolved.isExplicit = song.isExplicit
        resolved.year = song.year
        resolved.contentKind = .music
        resolved.catalogID = song.catalogID
        resolved.isrc = match.isrc ?? isrc
        resolved.stationReason = song.stationReason
        if song.contentKind == .episode {
            resolved.sourceAttribution = "Podcast audio · \(match.source)"
        }
        return resolved
    }

    private func bestCandidate(for song: SongItem, in candidates: [SongItem]) -> SongItem? {
        let wantedTitle = TextMatch.normalizeTitle(song.title)
        let wantedArtist = song.artists.first.map { TextMatch.normalizeArtist($0.name) } ?? ""
        let wantedArtists = song.artists.map(\.name)
        var otherPerformers = 0

        let scored = candidates.compactMap { candidate -> (SongItem, Int)? in
            // Never let a labelled clean carrier satisfy an explicit track (or
            // the reverse). Unlabelled uploads stay eligible because most
            // official YouTube audio has no version tag.
            guard MusicVersionPolicy.isCompatible(
                candidateTitle: candidate.title,
                requestedExplicit: song.isExplicit
            ) else { return nil }

            // normalizeTitle drops "(Remix)", "(Live)"…: check the version on
            // the full titles first, or a remix stands in for the original.
            guard TextMatch.sameRecordingVersion(song.title, candidate.title) else { return nil }

            let title = TextMatch.normalizeTitle(candidate.title)
            let artist = candidate.artists.first.map { TextMatch.normalizeArtist($0.name) } ?? ""

            var score = 0
            if title == wantedTitle {
                score += 100
            } else if !wantedTitle.isEmpty, !title.isEmpty,
                      title.contains(wantedTitle) || wantedTitle.contains(title) {
                // Only part of the title matches (a DJ mix, a medley, a long
                // upload name): it needs a known duration that fits.
                guard TextMatch.partialTitleDurationFits(
                    wanted: song.duration,
                    candidate: candidate.duration,
                    isVideo: candidate.isVideo == true
                ) else { return nil }
                score += 45
            } else {
                return nil
            }

            if !wantedArtist.isEmpty {
                // The same title by another performer is another song: it must
                // never play in its place, whatever its duration.
                guard TextMatch.sharePerformer(wantedArtists, candidate.artists.map(\.name)) else {
                    otherPerformers += 1
                    return nil
                }
                score += artist == wantedArtist ? 40 : 20
            }

            if song.duration > 0, candidate.duration > 0 {
                // A music video with an intro or a skit is not the track.
                guard TextMatch.carrierDurationFits(
                    wanted: song.duration,
                    candidate: candidate.duration,
                    isVideo: candidate.isVideo == true
                ) else { return nil }
                let delta = abs(candidate.duration - song.duration)
                if delta <= 5 { score += 30 } else if delta <= 15 { score += 10 }
            }

            if candidate.isVideo == true { score -= 5 }
            score += MusicVersionPolicy.scoreBonus(
                candidateTitle: candidate.title,
                requestedExplicit: song.isExplicit
            )
            return (candidate, score)
        }

        if scored.isEmpty, otherPerformers > 0 {
            Log.searchView.info(
                "Spotify audio: rejected \(otherPerformers) same-title uploads by other performers for \(song.videoId)"
            )
        }
        return scored.max { $0.1 < $1.1 }?.0
    }
}
