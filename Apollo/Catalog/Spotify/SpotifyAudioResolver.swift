import Foundation

/// Bridges a Spotify catalogue track to a YouTube audio id. Spotify remains
/// the metadata source; YouTube is only asked for a streamable carrier. The
/// match is cached so repeated taps and queue rebuilds do not re-search.
@MainActor
final class SpotifyAudioResolver {
    static let shared = SpotifyAudioResolver()

    private var cache = SpotifyCarrierCache<SongItem>()
    private struct QualityContext: Equatable {
        let mode: MusicQualityMode
        let hiRes: Bool
        let atmos: Bool
        let addons: Bool
        let installations: [MusicAddonInstallation]
    }
    private var qualityContext: QualityContext?

    private func refreshQualityContext() {
        let settings = SettingsStore.shared
        let current = QualityContext(mode: settings.activeStreamingMode,
                                     hiRes: settings.activeStreamingPreferHiRes,
                                     atmos: settings.preferAtmos,
                                     addons: settings.hasMusicAddons,
                                     installations: MusicAddonsStore.shared.enabledStremioInstallations)
        guard qualityContext != current else { return }
        qualityContext = current
        cache.removeAll()
        lookups.invalidateAll()
    }


    private func storeCarrier(_ song: SongItem, for id: String) {
        // RSS carriers may embed a signed audio URL. Resolve those again.
        guard !song.videoId.hasPrefix("podcast:") else { return }
        cache.store(song, for: id)
    }
    private let lookups = SpotifySharedLookup<SongItem>()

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
        refreshQualityContext()
        guard var result = cache.value(for: videoId) else { return nil }
        result.catalogID = Self.originalCatalogID(sourceID: videoId, catalogID: result.catalogID)
        return result
    }

    func resolve(_ song: SongItem) async -> SongItem? {
        guard !Task.isCancelled else { return nil }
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

        let id = song.videoId
        // A policy change invalidates a lookup, not the selected recording.
        // Retry once under the new policy rather than reporting a false miss.
        for attempt in 0..<2 {
            guard !Task.isCancelled else { return nil }
            refreshQualityContext()
            let context = qualityContext
            let result = await lookups.resolve(id: id) { [self] in
                let start = PlaybackPerf.now()
                let result = await resolveOne(song).map { preservingIdentity($0, for: song) }
                refreshQualityContext()
                guard !Task.isCancelled, qualityContext == context else { return nil }
                if let result { storeCarrier(result, for: id) }
                Log.perf.info("PERF_SPOTIFY outcome=\(result != nil ? "ok" : "nil") resolveMs=\(PlaybackPerf.elapsedMs(since: start))")
                return result
            }
            guard !Task.isCancelled else { return nil }
            refreshQualityContext()
            if qualityContext == context { return result }
            if attempt == 0, let cached = cached(id) { return cached }
        }
        return nil
    }

    private enum PodcastCarrier: Sendable {
        case rss(PodcastAudioMatch)
        case youtube(SongItem)
    }

    @MainActor
    private final class PodcastRaceState {
        private var continuation: CheckedContinuation<PodcastCarrier?, Never>?
        private var tasks: [Task<Void, Never>] = []
        private var remaining = 2
        private var finished = false

        func start(song: SongItem, continuation: CheckedContinuation<PodcastCarrier?, Never>) {
            guard !finished, !Task.isCancelled else {
                continuation.resume(returning: nil)
                return
            }
            self.continuation = continuation
            tasks = [
                Task { @MainActor in
                    let match = await PodcastAudioResolver.shared.resolve(for: song)
                    self.finish(match.map { .rss($0) })
                },
                Task { @MainActor in
                    let resolved = await PodcastYouTubeResolver.shared.resolve(for: song)
                    self.finish(resolved.map { .youtube($0) })
                }
            ]
        }

        func finish(_ value: PodcastCarrier?) {
            guard !finished else { return }
            if let value {
                finishOnce(value)
            } else {
                remaining -= 1
                if remaining == 0 { finishOnce(nil) }
            }
        }

        func cancel() { finishOnce(nil) }

        private func finishOnce(_ value: PodcastCarrier?) {
            guard !finished else { return }
            finished = true
            let pending = continuation
            continuation = nil
            for task in tasks { task.cancel() }
            tasks.removeAll()
            pending?.resume(returning: value)
        }
    }

    /// The first usable carrier wins without waiting for an uncooperative loser.
    private func firstPodcastCarrier(for song: SongItem) async -> PodcastCarrier? {
        let state = PodcastRaceState()
        let carrier: PodcastCarrier? = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                state.start(song: song, continuation: continuation)
            }
        } onCancel: {
            Task { @MainActor in state.cancel() }
        }
        return Task.isCancelled ? nil : carrier
    }

    /// RSS and YouTube race each other; the first playable carrier wins.
    private func resolvePodcastEpisode(_ song: SongItem) async -> SongItem? {
        let carrier = await firstPodcastCarrier(for: song)
        guard !Task.isCancelled else { return nil }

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
            storeCarrier(identified, for: song.videoId)
            return identified
        case .youtube(let resolved):
            let identified = preservingIdentity(resolved, for: song)
            storeCarrier(identified, for: song.videoId)
            return identified
        case nil:
            Log.searchView.error("No podcast audio match for \(song.videoId)")
            return nil
        }
    }

    private func resolveOne(_ song: SongItem) async -> SongItem? {
        let queries = TextMatch.spotifyCarrierSearchQueries(title: song.title, artists: song.artists.map(\.name), album: song.album)
        guard !queries.isEmpty else { return nil }
        // Soft budget: do not start additional searches after four seconds.
        // The current network operation retains its own transport timeout.
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(4))

        var match: SongItem?
        for (index, query) in queries.prefix(3).enumerated() {
            guard !Task.isCancelled else { return nil }
            if index > 0, clock.now >= deadline { break }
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
        guard let match = await registry.bestCandidate(for: song, isrc: isrc, strictSpotifyCredits: true) else { return nil }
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
        let wantedArtist = song.artists.first.map { TextMatch.spotifyPerformerKey($0.name, carrier: false) } ?? ""
        let wantedArtists = song.artists.map(\.name)
        // Never bypass performer verification when the first credit is blank.
        guard wantedArtists.contains(where: { !TextMatch.spotifyPerformerKey($0, carrier: false).isEmpty }) else { return nil }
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
            let artist = candidate.artists.first.map { TextMatch.spotifyPerformerKey($0.name, carrier: true) } ?? ""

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

            // Require performer evidence for every candidate, including when
            // a valid secondary credit follows an empty primary credit.
            guard TextMatch.spotifySharesPerformer(wantedArtists, candidate.artists.map(\.name)) else {
                otherPerformers += 1
                return nil
            }
            score += !wantedArtist.isEmpty && artist == wantedArtist ? 40 : 20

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


// MARK: - Shared lookup lifecycle
// Kept independent of provider APIs so the exact implementation can be tested.
@MainActor
final class SpotifySharedLookup<Value: Sendable> {
    private struct Lookup {
        let token: UUID
        let task: Task<Void, Never>
        var consumers: [UUID: CheckedContinuation<Value?, Never>]
    }
    private var inflight: [String: Lookup] = [:]

    func consumerCount(for id: String) -> Int { inflight[id]?.consumers.count ?? 0 }

    func resolve(id: String, operation: @escaping @MainActor @Sendable () async -> Value?) async -> Value? {
        let consumer = UUID()
        let value: Value? = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else {
                    continuation.resume(returning: nil)
                    return
                }
                if inflight[id] != nil {
                    inflight[id]?.consumers[consumer] = continuation
                    return
                }
                let token = UUID()
                let task = Task { @MainActor in
                    let result = await operation()
                    self.complete(id: id, token: token, result: Task.isCancelled ? nil : result)
                }
                inflight[id] = Lookup(token: token, task: task, consumers: [consumer: continuation])
            }
        } onCancel: {
            Task { @MainActor in self.cancelConsumer(id: id, consumer: consumer) }
        }
        return Task.isCancelled ? nil : value
    }

    func invalidateAll() {
        let obsolete = Array(inflight.values)
        inflight.removeAll()
        for lookup in obsolete {
            lookup.task.cancel()
            for consumer in lookup.consumers.values { consumer.resume(returning: nil) }
        }
    }

    private func cancelConsumer(id: String, consumer: UUID) {
        guard var lookup = inflight[id],
              let continuation = lookup.consumers.removeValue(forKey: consumer) else { return }
        if lookup.consumers.isEmpty {
            inflight.removeValue(forKey: id)
            lookup.task.cancel()
        } else {
            inflight[id] = lookup
        }
        continuation.resume(returning: nil)
    }

    private func complete(id: String, token: UUID, result: Value?) {
        guard let lookup = inflight[id], lookup.token == token else { return }
        inflight.removeValue(forKey: id)
        for continuation in lookup.consumers.values { continuation.resume(returning: result) }
    }
}


// MARK: - Carrier cache policy
struct SpotifyCarrierCache<Value> {
    private struct Entry {
        let value: Value
        let insertedAt: ContinuousClock.Instant
        let order: UInt64
    }
    private var entries: [String: Entry] = [:]
    private var sequence: UInt64 = 0
    private let limit: Int
    private let ttl: Duration
    init(limit: Int = 512, ttl: Duration = .seconds(300)) {
        self.limit = max(1, limit)
        self.ttl = ttl
    }
    mutating func store(_ value: Value, for id: String, now: ContinuousClock.Instant = ContinuousClock().now) {
        entries = entries.filter { now - $0.value.insertedAt < ttl }
        if entries[id] == nil, entries.count >= limit,
           let oldest = entries.min(by: { $0.value.order < $1.value.order })?.key {
            entries.removeValue(forKey: oldest)
        }
        sequence += 1
        entries[id] = Entry(value: value, insertedAt: now, order: sequence)
    }
    mutating func value(for id: String, now: ContinuousClock.Instant = ContinuousClock().now) -> Value? {
        guard let entry = entries[id] else { return nil }
        guard now - entry.insertedAt < ttl else {
            entries.removeValue(forKey: id)
            return nil
        }
        return entry.value
    }
    mutating func removeAll() { entries.removeAll(); sequence = 0 }
}
