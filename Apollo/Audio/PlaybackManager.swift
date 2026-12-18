//
//  PlaybackManager.swift
//  Apollo
//
//  Created by 686udjie on 29/06/2026.
//

import Foundation
import Combine
import ApolloTube

/// Resolves streams and hands off to PlayerController, trying the client fallback chain.
actor PlaybackManager {
    static let shared = PlaybackManager()

    private let resolutionRegistry = SharedPlaybackResolution<PlaybackResult>()
    private let canonicalJioRegistry = SharedPlaybackResolution<PlaybackResult?>()
    private let catalogueEvidenceRegistry = SharedPlaybackResolution<DeezerRecordingEvidence>()
    private let catalogueSecondaryEvidenceRegistry = SharedPlaybackResolution<MusicBrainzRecording?>()
    private var playbackWitnessCache: [String:(witness:CatalogueRecordingWitness,at:Date)] = [:]
    private var albumAudioMatchCache: [String: (videoId: String?, at: Date)] = [:]



    /// Invalidate only the selected canonical recording. Cancel old workers
    /// before clearing caches; a recovery never joins their result.
    private func invalidateCatalogueCarrier(_ recovery: CatalogueRecoveryContext.Attempt, intentGeneration: Int) async throws {
        let videoId = recovery.videoId
        guard await isCurrentIntent(intentGeneration) else { throw CancellationError() }
        inflightLosslessTasks[videoId]?.cancel()
        clearInflightLossless(videoId: videoId)
        inflightLossyTasks[videoId]?.cancel()
        clearInflightLossy(videoId: videoId)
        await resolutionRegistry.cancelMatching(prefix: resolutionKey(videoId: videoId, forDownload: false) + ":")
        guard await isCurrentIntent(intentGeneration) else { throw CancellationError() }
        await invalidateCanonicalJio(videoId: videoId)
        guard await isCurrentIntent(intentGeneration) else { throw CancellationError() }
        upgradeResultCache[videoId] = nil
        catalogueFallbackCache = catalogueFallbackCache.filter { $0.value.result.videoId != videoId }
        searchWarmLossyCache[videoId] = nil
        recoverableLosslessMisses.remove(videoId)
        await StreamCache.shared.remove(videoId: videoId)
        await AddonMatchCache.shared.removeFailedURL(recovery.failedURL)
        await StreamPrebuffer.shared.invalidateCanonicalStaging(videoId:videoId,sourceURL:recovery.failedURL)
        guard await isCurrentIntent(intentGeneration) else { throw CancellationError() }
        Log.player.info("CATALOGUE_AUDIO recovery invalidated selected carrier")
    }

    private func resolutionKey(videoId: String, forDownload: Bool) -> String {
        forDownload ? "\(videoId):download" : "\(videoId):resolve"
    }

    /// Playback resolution must never share an in-flight entry with a bare
    /// `resolve(...)` (preload/Top-100 warmup), because that task never calls
    /// `play()` — awaiting it would return a result without starting audio.
    private func playKey(videoId: String, intentGeneration: Int) -> String {
        "\(videoId):play:\(intentGeneration)"
    }

    private func isCurrentIntent(_ intentGeneration: Int) async -> Bool {
        guard !Task.isCancelled else { return false }
        let current = await MainActor.run {
            !Task.isCancelled && NowPlaying.shared.playbackGeneration == intentGeneration
        }
        return current && !Task.isCancelled
    }

    private init() {}

    /// Audius uses its own full-track streaming endpoint and never passes a
    /// provider-prefixed ID to the YouTube stream resolver.
    private func resolveAudius(videoId: String, song fallbackSong: SongItem? = nil) async throws -> PlaybackResult {
        guard let identifier = MusicCatalogID(storageKey: videoId),
              identifier.source == .audius else {
            throw MusicCatalogError.unavailableTrack
        }
        guard let song = await songForResolve(videoId, fallback: fallbackSong) else {
            throw MusicCatalogError.unavailableTrack
        }
        let sourceTrack = MusicCatalogTrack(
            id: identifier,
            title: song.title,
            artist: song.artistNamesDisplay,
            durationSeconds: song.duration,
            artworkURL: song.thumbnailUrl.flatMap(URL.init(string:)),
            permalinkURL: nil,
            isStreamable: true
        )
        let streamURL = try AudiusClient().streamURL(for: sourceTrack)
        return PlaybackResult(
            streamUrl: streamURL.absoluteString,
            itag: 0,
            mimeType: "audio/mpeg",
            bitrate: 0,
            audioQuality: "audius",
            videoId: videoId,
            title: song.title,
            author: sourceTrack.artist,
            duration: song.duration,
            expiresInSeconds: 0,
            clientName: "audius",
            musicVideoType: nil,
            hasVideoContent: false,
            muxedStreamUrl: nil,
            loudnessDb: nil
        )
    }

    /// Qobuz uses fresh, authorized, short-lived FLAC links. Its IDs must
    /// never enter the YouTube stream resolver.
    private func resolveQobuz(videoId: String, song fallbackSong: SongItem? = nil) async throws -> PlaybackResult {
        guard let identifier = MusicCatalogID(storageKey: videoId),
              identifier.source == .qobuz else {
            throw QobuzError.invalidTrack
        }
        guard let song = await songForResolve(videoId, fallback: fallbackSong) else {
            throw QobuzError.invalidTrack
        }
        guard let credentials = try await QobuzCredentialStore.shared.load() else {
            throw QobuzError.notConfigured
        }
        let streamURL = try await QobuzClient().streamURL(
            trackId: identifier.rawValue, credentials: credentials
        )
        return PlaybackResult(
            streamUrl: streamURL.absoluteString,
            itag: 0,
            mimeType: "audio/flac",
            bitrate: 0,
            audioQuality: "qobuz-cd",
            videoId: videoId,
            title: song.title,
            author: song.artistNamesDisplay,
            duration: song.duration,
            expiresInSeconds: 0,
            clientName: "qobuz",
            musicVideoType: nil,
            hasVideoContent: false,
            muxedStreamUrl: nil,
            loudnessDb: nil
        )
    }

    /// PencariMusic was removed from the app; ids saved by older versions are
    /// resolved by the installed add-ons using the track metadata.
    private func resolveLegacyPencari(videoId: String, song fallbackSong: SongItem? = nil) async throws -> PlaybackResult {
        guard let song = await songForResolve(videoId, fallback: fallbackSong) else {
            throw MusicCatalogError.unavailableTrack
        }
        guard let preference = addonPreference else { throw MusicCatalogError.unavailableTrack }
        guard let match = await AddonSourceResolver.bestMatch(
                  for: song,
                  requireCD: preference.requireCD,
                  preferAtmos: preference.preferAtmos,
                  preferHiRes: preference.preferHiRes
              ),
              case .url(let url) = match.stream.kind,
              let finalURL = await Self.verifiedStreamURL(url.absoluteString) else {
            throw MusicCatalogError.unavailableTrack
        }
        if let name = await addonName(for: match.track.installationKey) {
            rememberSourceName(name, for: videoId)
        }
        guard let lifetime = Self.addonRemainingLifetime(match.stream) else { throw MusicAddonClientError.expiredStream }
        let quality: String
        switch match.stream.qualityTier {
        case "Atmos": quality = "addon-atmos"
        case "Lossless": quality = match.stream.isHiRes ? "addon-hi-res" : "addon-cd"
        default: quality = "addon-\(match.stream.qualityTier.lowercased())"
        }
        return PlaybackResult(
            streamUrl: finalURL.absoluteString,
            itag: 0,
            mimeType: match.stream.mimeType,
            bitrate: match.stream.bitrate,
            audioQuality: quality,
            videoId: videoId,
            title: song.title,
            author: song.artistNamesDisplay,
            duration: song.duration,
            expiresInSeconds: lifetime,
            clientName: "addon",
            musicVideoType: nil,
            hasVideoContent: false,
            muxedStreamUrl: nil,
            loudnessDb: nil
        )
    }

    /// Podcast RSS enclosures are already direct, public audio URLs.
    private func resolvePodcast(videoId: String, song fallbackSong: SongItem? = nil) async throws -> PlaybackResult {
        guard let identifier = MusicCatalogID(storageKey:videoId), identifier.source == .podcast else {
            throw MusicCatalogError.unavailableTrack
        }
        let url: URL
        var declaredMIME: String?
        if videoId.hasPrefix("podcast:rss1:") {
            guard let feedURL = PodcastRSSIdentity.episodeFeed(videoId),
                  let feed = await PodcastRSSFeedLoader.shared.content(for:feedURL),
                  let episode = PodcastRSSIdentity.match(videoId,episodes:feed.episodes) else {
                throw MusicCatalogError.unavailableTrack
            }
            url = episode.audioURL
            declaredMIME = episode.mimeType
        } else {
            guard let legacy = URL(string:identifier.rawValue), PodcastRSSIdentity.publicURL(legacy) else {
                throw MusicCatalogError.unavailableTrack
            }
            url = legacy
        }
        guard let song = await songForResolve(videoId, fallback: fallbackSong) else {
            throw MusicCatalogError.unavailableTrack
        }

        let mime: String
        switch url.pathExtension.lowercased() {
        case "m4a", "mp4": mime = "audio/mp4"
        case "aac": mime = "audio/aac"
        case "ogg", "opus": mime = "audio/ogg"
        default: mime = "audio/mpeg"
        }

        return PlaybackResult(
            streamUrl: url.absoluteString,
            itag: 0,
            mimeType: declaredMIME ?? mime,
            bitrate: 0,
            audioQuality: "podcast-rss",
            videoId: videoId,
            title: song.title,
            author: song.artistNamesDisplay,
            duration: song.duration,
            expiresInSeconds: 0,
            clientName: "podcast",
            musicVideoType: nil,
            hasVideoContent: false,
            muxedStreamUrl: nil,
            loudnessDb: nil
        )
    }

    /// JioSaavn resolves to a decrypted (usually 320 kbps AAC) URL.
    private func resolveJioSaavn(videoId: String, song fallbackSong: SongItem? = nil) async throws -> PlaybackResult {
        guard let identifier = MusicCatalogID(storageKey: videoId),
              identifier.source == .jiosaavn else {
            throw MusicCatalogError.unavailableTrack
        }
        guard let song = await songForResolve(videoId, fallback: fallbackSong) else {
            throw MusicCatalogError.unavailableTrack
        }
        let streamURL = try await JioSaavnClient().resolveStreamURL(for: identifier.rawValue)
        let ext = streamURL.pathExtension.lowercased()
        let mime: String
        let quality: String
        switch ext {
        case "mp3": mime = "audio/mpeg"; quality = "jiosaavn-320-mp3"
        case "aac": mime = "audio/aac"; quality = "jiosaavn-320-aac"
        default: mime = "audio/mp4"; quality = "jiosaavn-320"
        }
        return PlaybackResult(
            streamUrl: streamURL.absoluteString,
            itag: 0,
            mimeType: mime,
            bitrate: 320_000,
            audioQuality: quality,
            videoId: videoId,
            title: song.title,
            author: song.artistNamesDisplay,
            duration: song.duration,
            expiresInSeconds: 0,
            clientName: "jiosaavn",
            musicVideoType: nil,
            hasVideoContent: false,
            muxedStreamUrl: nil,
            loudnessDb: nil
        )
    }

    /// Queue metadata for a track that isn't necessarily playing (downloads
    /// from a list pass their own SongItem).
    private func songForResolve(_ videoId: String, fallback: SongItem?) async -> SongItem? {
        if let fallback { return fallback }
        return await queueSong(for: videoId)
    }

    /// Reads a Stremio music addon: resolves the stream URL and maps its
    /// declared quality into the player badge.
    private func resolveAddon(videoId: String, song fallbackSong: SongItem? = nil,
                              recoveryQuality: AddonRecoveryQuality? = nil) async throws -> PlaybackResult {
        guard let ref = AddonPlaybackID.decode(videoId),
              let installation = await MainActor.run(body: {
                  MusicAddonsStore.shared.installation(key: ref.k)
              }) else {
            throw MusicCatalogError.unavailableTrack
        }
        guard let song = await songForResolve(videoId, fallback: fallbackSong) else {
            throw MusicCatalogError.unavailableTrack
        }
        let client = try MusicAddonClient(installation: installation)
        // Direct Search → Add-ons playback must obey the same user opt-ins
        // as quality upgrades from a YouTube-origin song.
        let policy = AddonStreamQualityPolicy(
            mode: SettingsStore.shared.activeStreamingMode,
            preferHiRes: SettingsStore.shared.activeStreamingPreferHiRes,
            preferAtmos: SettingsStore.shared.preferAtmos,
            allowLossless: SettingsStore.shared.activeStreamingMode != .auto || SettingsStore.shared.activeStreamingAllowsLossless
        )
        let stream = try await client.resolveStream(
            type: ref.t,
            id: ref.i,
            preferAtmos: policy.allowAtmos,
            quality: policy.requestedQuality,
            allowHiRes: policy.allowHiRes,
            requireLossless: policy.mode == .cd || policy.mode == .lossless
                || recoveryQuality?.requiresLossless == true,
            priority: .urgent
        )
        try await validateAddonConfiguration(installation)
        guard stream.isFresh() else { throw MusicAddonClientError.expiredStream }
        let currentPolicy = AddonStreamQualityPolicy(mode:SettingsStore.shared.activeStreamingMode,
            preferHiRes:SettingsStore.shared.activeStreamingPreferHiRes, preferAtmos:SettingsStore.shared.preferAtmos,
            allowLossless:SettingsStore.shared.activeStreamingMode != .auto || SettingsStore.shared.activeStreamingAllowsLossless)
        guard !stream.isEncrypted, policy.accepts(stream), currentPolicy.accepts(stream) else {
            Log.player.info(
                "ADDON_QUALITY_REJECT mode=\(policy.mode.rawValue) " +
                "hiresAllowed=\(policy.allowHiRes) atmosAllowed=\(policy.allowAtmos) " +
                "tier=\(stream.qualityTier) bitDepth=\(stream.bitDepth ?? 0) " +
                "sampleRate=\(stream.sampleRateHz ?? 0)"
            )
            throw MusicCatalogError.unavailableTrack
        }
        let isAtmosStream = stream.qualityTier.lowercased().contains("atmos")
            || stream.mimeType.lowercased().contains("eac3")
            || stream.mimeType.lowercased().contains("ec+3")
        Log.player.info(
            "ADDON_STREAM quality=\(stream.qualityTier) mime=\(stream.mimeType) atmos=\(isAtmosStream) requested=\(policy.allowAtmos)"
        )
        rememberSourceName(installation.manifest.name, for: videoId)

        if case .youtube(let youTubeId) = stream.kind {
            var request = StreamResolveRequest.playback(videoId: youTubeId)
            request.options.audioQuality = SettingsStore.shared.effectiveAudioQuality
            let resolved = try await StreamFallback.resolveFirstValid(
                request, using: InnerTubeClient.apolloShared, providers: .apolloLive
            )
            try await validateAddonConfiguration(installation)
            return PlaybackResult(
                streamUrl: resolved.streamUrl,
                itag: resolved.itag,
                mimeType: resolved.mimeType,
                bitrate: resolved.bitrate,
                audioQuality: resolved.audioQuality,
                videoId: videoId,
                title: song.title,
                author: song.artistNamesDisplay,
                duration: song.duration,
                expiresInSeconds: resolved.expiresInSeconds,
                clientName: "addon",
                musicVideoType: nil,
                hasVideoContent: false,
                muxedStreamUrl: nil,
                loudnessDb: nil,
            addonConfigurationRevision: installation.runtimeConfigurationRevision
            )
        }

        guard case .url(let url) = stream.kind else {
            throw MusicCatalogError.unavailableTrack
        }
        guard let lifetime = Self.addonRemainingLifetime(stream) else { throw MusicAddonClientError.expiredStream }
        let quality: String
        if stream.qualityTier == "Lossless" {
            quality = stream.isHiRes ? "hi-res" : "cd"
        } else {
            quality = stream.qualityTier.lowercased()
        }
        return PlaybackResult(
            streamUrl: url.absoluteString,
            itag: 0,
            mimeType: stream.mimeType,
            bitrate: stream.bitrate,
            audioQuality: "addon-\(quality)",
            videoId: videoId,
            title: song.title,
            author: song.artistNamesDisplay,
            duration: song.duration,
            expiresInSeconds: lifetime,
            clientName: "addon",
            musicVideoType: nil,
            hasVideoContent: false,
            muxedStreamUrl: nil,
            loudnessDb: nil,
            addonConfigurationRevision: installation.runtimeConfigurationRevision
        )
    }

    private func isCurrentAddonResult(_ result: PlaybackResult) async -> Bool {
        guard !Task.isCancelled else { return false }
        guard result.clientName == "addon" else { return true }
        let revision = await MainActor.run { MusicAddonsStore.shared.configurationRevision }
        guard !Task.isCancelled, result.addonConfigurationRevision == revision else { return false }
        // Explicit addon selections already have their separate quality gate.
        if MusicPlaybackIdentity.isExternal(result.videoId) { return true }
        return acceptsCachedUpgrade(result)
    }

    private func validateAddonConfiguration(_ installation: MusicAddonInstallation) async throws {
        try Task.checkCancellation()
        let current = await MainActor.run {
            MusicAddonsStore.shared.installation(key: installation.key)
        }
        try Task.checkCancellation()
        guard current == installation else { throw CancellationError() }
    }

    // MARK: - Automatic lossless upgrade

    /// Prefetched FLAC resolutions keyed by the YouTube videoId they upgrade.
    private var upgradeResultCache: [String: (result: PlaybackResult, at: Date, metadataKey: String?)] = [:]
    private var searchWarmLossyCache: [String: (result: PlaybackResult, at: Date)] = [:]
    private var recentCatalogue = RecentCataloguePlayback()
    private var canonicalJioCache: [String: (result: PlaybackResult, at: Date)] = [:]
    private var canonicalJioWarmAttempts: [String: ContinuousClock.Instant] = [:]
    // A completed canonical fallback is not a FLAC upgrade. Keep it separate
    // so subsequent queue consumers can reuse it without masking a late FLAC.
    private var catalogueFallbackCache: [String: (result: PlaybackResult, at: Date)] = [:]
    private var upgradePrefetchInFlight: Set<String> = []
    private var inflightLosslessRevisions: [String: UInt64] = [:]
    private var inflightLosslessTasks: [String: Task<PlaybackResult?, Never>] = [:]
    private var inflightLosslessPreferences: [String: AddonQualityPreference] = [:]
    private var inflightLosslessMetadata: [String: String] = [:]
    private var inflightLosslessPriority: [String: EclipseStreamGate.LookupPriority] = [:]
    private var inflightLossyRevisions: [String: UInt64] = [:]
    private var inflightLossyMetadata: [String: String] = [:]
    private var inflightLossyTasks: [String: Task<PlaybackResult?, Never>] = [:]
    private var inflightLossyPriority: [String: EclipseStreamGate.LookupPriority] = [:]
    private var recoverableLosslessMisses: Set<String> = []

    // Retry hints are opportunistic, not persistent playback history.
    private func rememberRecoverableLosslessMiss(_ videoId: String) {
        if !recoverableLosslessMisses.contains(videoId),
           recoverableLosslessMisses.count >= 200,
           let victim = recoverableLosslessMisses.first {
            recoverableLosslessMisses.remove(victim)
        }
        recoverableLosslessMisses.insert(videoId)
    }
    private var resolvedSourceNames: [String: String] = [:]
    private var resolvedSourceNameOrder: [String] = []

    private func rememberSourceName(_ name: String, for videoId: String) {
        resolvedSourceNameOrder.removeAll { $0 == videoId }
        resolvedSourceNameOrder.append(videoId)
        resolvedSourceNames[videoId] = name
        while resolvedSourceNameOrder.count > 200 {
            let oldest = resolvedSourceNameOrder.removeFirst()
            resolvedSourceNames.removeValue(forKey: oldest)
        }
    }
    private var queueObserver: NSObjectProtocol?
    private var queueChangeTask: Task<Void, Never>?
    private var upgradePrefetchTask: Task<Void, Never>?
    private var prefetchRefreshTask: Task<Void, Never>?
    private var gaplessPrepareTask: Task<Void, Never>?

    /// Only a renderer-owned first-playing confirmation enters the recent set.
    func rememberRecentCataloguePlayback(videoId: String, generation: Int) async {
        let owns = await MainActor.run {
            NowPlaying.shared.catalogueWarmupAllowed(videoId:videoId,generation:generation)
        }
        guard owns, !Task.isCancelled else { return }
        recentCatalogue.record(videoId)
    }

    /// Engine-driven advances bypass `resolveAndPlay`, so the app must start
    /// the same prepare chain for the new current track.
    func prepareGaplessAfterEngineAdvance(videoId: String) {
        scheduleGaplessPrepare(after: videoId)
    }

    func prepareCatalogueGapless(videoId: String, generation: Int, nextID: String) async {
        let owns = await MainActor.run {
            let now = NowPlaying.shared
            return now.catalogueWarmupAllowed(videoId:videoId,generation:generation)
                && now.hasNext && now.queueSongs[now.queueIndex + 1].videoId == nextID
        }
        guard owns, !Task.isCancelled else { return }
        scheduleGaplessPrepare(after:videoId,expectedGeneration:generation,expectedNextID:nextID)
    }

    /// Resolves the next music item and hands it to Apolo while the current
    /// track is still playing. The preload task can race the resolver cache,
    /// so retry a few times before giving up; a missing successor turns the
    /// next EOF into a reload.
    private func scheduleGaplessPrepare(after videoId: String, expectedGeneration: Int? = nil, expectedNextID: String? = nil) {
        gaplessPrepareTask?.cancel()
        gaplessPrepareTask = Task { [weak self] in
            guard let self else { return }
            // Let the normal preload start first; resolving at 400 ms used to
            // miss when the same source was still in flight.
            try? await Task.sleep(for: .milliseconds(1200))
            guard !Task.isCancelled else { return }
            let next: SongItem? = await MainActor.run {
                guard NowPlaying.shared.videoId == videoId,
                      NowPlaying.shared.hasNext else { return nil }
                let song = NowPlaying.shared.queueSongs[
                    NowPlaying.shared.queueIndex + 1
                ]
                guard song.contentKind == .music,
                      expectedNextID == nil || song.videoId == expectedNextID,
                      expectedGeneration.map({ NowPlaying.shared.catalogueWarmupAllowed(videoId:videoId,generation:$0) }) ?? true else { return nil }
                return song
            }
            guard let next else {
                Log.player.info("GAPLESS_PREPARE_SKIP videoId=\(videoId) reason=noNext")
                return
            }
            let preparedContext = await MainActor.run {
                (NowPlaying.shared.queueIndex, PlayerController.preparedCatalogueMetadata(next),
                 PlayerController.preparedCatalogueConfiguration(), ProcessInfo.processInfo.systemUptime)
            }
            let source = await resolveGaplessSource(
                expectedCurrent: videoId,
                next: next, expectedGeneration: expectedGeneration
            )
            guard let source,
                  let remoteURL = URL(string: source.result.streamUrl) else {
                Log.player.warning("GAPLESS_PREPARE_FAILED videoId=\(next.videoId)")
                return
            }
            let canonicalNext = DeezerPlaybackBoundary.trackID(next.videoId) != nil
            let staging: (url: URL?, required: Bool)
            if canonicalNext { staging = await self.canonicalM4AURLIfRequired(for:next.videoId,result:source.result) }
            else { staging = (nil,false) }
            guard !Task.isCancelled, !staging.required || staging.url != nil else { return }
            if canonicalNext {
                guard await self.isCurrentAddonResult(source.result) else { return }
            }
            let url = staging.url ?? remoteURL
            let isCurrent = await MainActor.run {
                NowPlaying.shared.videoId == videoId
                    && (expectedGeneration.map { NowPlaying.shared.catalogueWarmupAllowed(videoId:videoId,generation:$0) } ?? true)
                    && NowPlaying.shared.hasNext
                    && NowPlaying.shared.queueSongs[
                        NowPlaying.shared.queueIndex + 1
                    ].videoId == next.videoId
            }
            guard isCurrent, !Task.isCancelled else { return }
            Log.player.info(
                "GAPLESS_SOURCE videoId=\(next.videoId) client=\(source.result.clientName) cached=\(source.cached ? 1 : 0)"
            )
            let preparedSource: PreparedCatalogueSource?
            if canonicalNext, let expectedGeneration, DeezerPlaybackBoundary.trackID(videoId) != nil,
               ["jiosaavn","addon"].contains(source.result.clientName.lowercased()),
               source.result.videoId == next.videoId {
                let lifetime = source.result.expiresInSeconds > 0
                    ? min(90, max(0, Double(source.result.expiresInSeconds) - 5)) : 90
                preparedSource = PreparedCatalogueSource(
                    ownership: PreparedCatalogueOwnership(currentID:videoId,nextID:next.videoId,
                        generation:expectedGeneration,queueIndex:preparedContext.0,
                        metadata:preparedContext.1,configuration:preparedContext.2,
                        preparedAt:preparedContext.3,lifetime:lifetime),
                    result:source.result,url:url,sourceName:await self.sourceName(for:source.result,videoId:next.videoId),
                    qualityLabel:Self.qualityLabel(source.result),losslessLabel:Self.losslessLabel(source.result))
            } else { preparedSource = nil }
            await PlayerController.shared.enqueueApoloNext(
                url: url,
                title: self.cleanedTitle(
                    next.title,
                    artist: next.artistNamesDisplay
                ),
                artist: next.artistNamesDisplay,
                videoId: next.videoId,
                sourceMIMEType: source.result.mimeType,
                isAtmos: source.result.audioQuality.lowercased().contains("atmos"),
                canonicalSourceURL: canonicalNext && staging.url != nil ? source.result.streamUrl : nil,
                expectedCurrentID: videoId, expectedSelectionGeneration: expectedGeneration,
                preparedSource: preparedSource
            )
            guard !Task.isCancelled else { return }
            // The engine now opens the decoder off its audio queue. Do not
            // enqueue again while that open is in flight: a second enqueue
            // invalidates the reservation and restarts the preload.
            for poll in 1...8 {
                let prepared = await MainActor.run {
                    PlayerController.shared.hasPreparedApoloNext(for: next.videoId)
                }
                if prepared {
                    Log.player.info(
                        "GAPLESS_PREPARE videoId=\(next.videoId) prepared=1 attempt=\(poll)"
                    )
                    return
                }
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled else { return }
            }
            // The preload may still finish; the EOF decision consults the
            // engine directly, so this is informational, not a failure.
            Log.player.info(
                "GAPLESS_PREPARE_PENDING videoId=\(next.videoId) ready=0"
            )
        }
    }
    /// Resolves the same source the play path will prefer. The gapless
    /// preload used to call `resolve` directly, which selected YouTube while
    /// `resolveAndPlay` used a cached JioSaavn upgrade. Give the prefetch a
    /// short grace, then fall back to the normal resolver.
    private func resolveGaplessSource(
        expectedCurrent: String,
        next: SongItem, expectedGeneration: Int? = nil
    ) async -> (result: PlaybackResult, cached: Bool)? {
        func stillCurrent() async -> Bool {
            await MainActor.run {
                NowPlaying.shared.videoId == expectedCurrent
                    && (expectedGeneration.map { NowPlaying.shared.catalogueWarmupAllowed(videoId:expectedCurrent,generation:$0) } ?? true)
                    && NowPlaying.shared.hasNext
                    && NowPlaying.shared.queueSongs[
                        NowPlaying.shared.queueIndex + 1
                    ].videoId == next.videoId
            }
        }
        switch DeezerPlaybackBoundary.route(playbackID:next.videoId,catalogueID:next.catalogID) {
        case .catalogueTrack:
            guard await stillCurrent(), let result = try? await resolve(videoId:next.videoId,song:next,cataloguePriority:.background),
                  await stillCurrent(), !Task.isCancelled else { return nil }
            return (result, false)
        case .other: break
        default: return nil
        }
        let deadline = Date().addingTimeInterval(2)
        while Date() < deadline {
            guard !Task.isCancelled else { return nil }
            guard await stillCurrent() else {
                Log.player.info(
                    "GAPLESS_PREPARE_STALE videoId=\(expectedCurrent) next=\(next.videoId)"
                )
                return nil
            }
            if let cached = await cachedUpgrade(videoId: next.videoId) {
                return (cached.result, true)
            }
            try? await Task.sleep(for: .milliseconds(200))
        }
        guard !Task.isCancelled, await stillCurrent() else { return nil }
        if let cached = await cachedUpgrade(videoId: next.videoId) {
            return (cached.result, true)
        }
        do {
            return (try await resolve(videoId: next.videoId, song: next), false)
        } catch {
            Log.player.warning(
                "GAPLESS_PREPARE_RESOLVE_FAILED videoId=\(next.videoId) error=\(error.localizedDescription)"
            )
            return nil
        }
    }

    private var activeUpgradeSwaps: Set<String> = []

    /// Legacy fast-start policy. The canonical Deezer online route separately
    /// permits the next quality tier after an unsuccessful FLAC search.
    private var lossySourcesAllowed: Bool {
        let mode = SettingsStore.shared.activeStreamingMode
        return mode != .cd && mode != .lossless
    }

    /// Instant lossy startup is also permitted in Hi-Res Lossless when mid-track
    /// upgrades are enabled so taps never stall in silence waiting on FLAC.
    private var allowsFastLossyStart: Bool {
        lossySourcesAllowed
            || (SettingsStore.shared.activeStreamingMode == .lossless
                && SettingsStore.shared.upgradeDuringPlayback)
    }

    /// Auto/High race YouTube, JioSaavn and add-on AAC 320. Standard/Low stay
    /// on YouTube and only use the others when YouTube has no stream.
    private var prefers320Lossy: Bool {
        guard lossySourcesAllowed else { return false }
        // The music High tier itself selects 320, regardless of the
        // separate YouTube-only audioQuality option.
        if SettingsStore.shared.activeStreamingMode == .high { return true }
        let quality = SettingsStore.shared.effectiveAudioQuality
        return quality == .auto || quality == .high
    }

    private var prefers320FastStart: Bool {
        guard allowsFastLossyStart else { return false }
        if SettingsStore.shared.activeStreamingMode == .high { return true }
        let quality = SettingsStore.shared.effectiveAudioQuality
        return quality == .auto || quality == .high
    }

    private struct AddonQualityPreference: Sendable, Equatable {
        let requireCD: Bool
        let preferHiRes: Bool
        let preferAtmos: Bool
        var allowLossless: Bool = true
    }

    /// What the add-ons should look for. Nil means no add-ons (or no upgrade).
    private var addonPreference: AddonQualityPreference? {
        guard SettingsStore.shared.hasMusicAddons else { return nil }
        switch SettingsStore.shared.activeStreamingMode {
        case .off:
            return nil
        case .cd:
            return AddonQualityPreference(
                requireCD: true,
                preferHiRes: false,
                preferAtmos: false
            )
        case .lossless:
            return AddonQualityPreference(
                requireCD: false,
                preferHiRes: SettingsStore.shared.activeStreamingPreferHiRes,
                preferAtmos: SettingsStore.shared.preferAtmos
            )
        case .auto:
            let allows = SettingsStore.shared.activeStreamingAllowsLossless
            let atmos = SettingsStore.shared.preferAtmos
            guard allows || atmos else { return nil }
            return AddonQualityPreference(requireCD:false,preferHiRes:SettingsStore.shared.activeStreamingPreferHiRes,
                                          preferAtmos:atmos,allowLossless:allows)
        case .high:
            return AddonQualityPreference(requireCD:false,preferHiRes:false,preferAtmos:SettingsStore.shared.preferAtmos)
        }
    }

    /// Only ever returns an *already prefetched* FLAC, so the play path never
    /// touches the network for lossless. Misses go straight to YouTube.
    private func currentUpgradeEntry(videoId: String, metadataKey: String? = nil) async -> (result: PlaybackResult, at: Date)? {
        let canonical = DeezerPlaybackBoundary.trackID(videoId) != nil
        let resolvedKey: String?
        if canonical, metadataKey == nil, upgradeResultCache[videoId] != nil {
            let selected = await enrichedLookupSong(for: videoId)
            resolvedKey = selected.map(catalogueMetadataKey)
        } else { resolvedKey = metadataKey }
        guard !Task.isCancelled else { return nil }
        let revision = await MainActor.run { MusicAddonsStore.shared.configurationRevision }
        guard let entry = upgradeResultCache[videoId] else { return nil }
        if entry.result.clientName == "addon",
           entry.result.addonConfigurationRevision != revision {
            upgradeResultCache[videoId] = nil
            return nil
        }
        if canonical {
            guard let resolvedKey, entry.metadataKey == resolvedKey else { return nil }
        }
        return (entry.result, entry.at)
    }

    private func cachedUpgrade(videoId: String, metadataKey: String? = nil) async -> (result: PlaybackResult, age: TimeInterval)? {
        guard !MusicPlaybackIdentity.isExternal(videoId) else { return nil }
        let canonical = DeezerPlaybackBoundary.trackID(videoId) != nil
        let candidates = [await currentUpgradeEntry(videoId: videoId, metadataKey: metadataKey),
                          !canonical && prefers320FastStart ? searchWarmLossyCache[videoId] : nil]
        let now = Date()
        for candidate in candidates {
            guard let cached = candidate else { continue }
            let age = now.timeIntervalSince(cached.at)
            guard PlaybackCachePolicy.isFresh(age: age, ttl: upgradeTTL(for: cached.result)) else { continue }
            if acceptsCachedUpgrade(cached.result) { return (cached.result, age) }
        }
        return nil
    }

    private func acceptsCachedUpgrade(_ result: PlaybackResult) -> Bool {
        if let preference = addonPreference {
            return Self.resultMatches(result, preference: preference)
        }
        let quality = result.audioQuality.lowercased()
        return prefers320Lossy
            && (quality.contains("jiosaavn") || quality.contains("addon-aac"))
    }

    private func prefetchedUpgrade(videoId: String) async -> PlaybackResult? {
        await cachedUpgrade(videoId: videoId)?.result
    }

    private static func resultMatches(
        _ result: PlaybackResult,
        preference: AddonQualityPreference
    ) -> Bool {
        let quality = result.audioQuality.lowercased()
        let mode = SettingsStore.shared.activeStreamingMode
        guard MusicRecordingSelectionPolicy.acceptsPrefetchedQuality(
            mode: mode.rawValue, quality: quality
        ) else { return false }
        if quality.contains("addon-aac") || quality.contains("jiosaavn") {
            let allowedMode = mode != .cd && mode != .off
                && (mode != .lossless || SettingsStore.shared.upgradeDuringPlayback)
            let qualitySetting = SettingsStore.shared.effectiveAudioQuality
            return allowedMode && (
                mode == .high || qualitySetting == .auto || qualitySetting == .high
            )
        }
        if quality.contains("atmos") { return preference.preferAtmos }
        guard preference.allowLossless, isLosslessResult(result) else { return false }
        if isHiResResult(result), !preference.preferHiRes { return false }
        if preference.requireCD, isHiResResult(result) { return false }
        return true
    }

    /// Add-on URLs are minted per request and expire quickly.
    private func upgradeTTL(for result: PlaybackResult) -> TimeInterval {
        guard result.clientName == "addon", result.expiresInSeconds > 0 else { return 240 }
        return min(240, max(0, Double(result.expiresInSeconds) - 5))
    }

    /// Zero represents an unspecified lifetime. Known near-expiry URLs are rejected.
    private static func addonRemainingLifetime(_ stream: AddonStream) -> Int? {
        guard let expiry = stream.expiresAt else { return 0 }
        let remaining = expiry.timeIntervalSinceNow
        guard remaining.isFinite, remaining > 5 else { return nil }
        return Int(min(remaining.rounded(.down), Double(Int32.max)))
    }

    /// Dispatches resolution by the user's quality mode. Background mid-track
    /// upgrades wait for the full Lossless add-on lookup before falling back
    /// to High (Auto mode) so slow FLAC origins are never timed out at 0.42 s.
    private func resolvePreferredUpgrade(
        videoId: String,
        interactive: Bool = false,
        budget: Double? = nil,
        ignoreCache: Bool = false,
        preferFullLosslessUpgrade: Bool = false,
        backgroundPrefetch: Bool = false
    ) async -> PlaybackResult? {
        guard let preference = addonPreference else { return nil }
        let entry = ignoreCache ? nil : await currentUpgradeEntry(videoId: videoId)
        let cached = entry.flatMap {
            PlaybackCachePolicy.isFresh(age: Date().timeIntervalSince($0.at), ttl: upgradeTTL(for: $0.result)) ? $0.result : nil
        }
        if let cached,
           Self.resultMatches(cached, preference: preference),
           (!preferFullLosslessUpgrade
               || SettingsStore.shared.activeStreamingMode == .high
               || Self.isLosslessResult(cached)
               || cached.audioQuality.lowercased().contains("atmos")) {
            return cached
        }
        if SettingsStore.shared.activeStreamingMode == .high {
            let fallback = await resolveLossyBestWithinBudget(
                videoId: videoId,
                seconds: budget ?? (interactive ? 6 : 12), priority: interactive ? .urgent : (backgroundPrefetch ? .background : .normal)
            )
            if let fallback {
                cacheUpgradeResult(fallback, for: videoId)
            }
            return fallback
        }

        let losslessTask = await sharedAddonLosslessTask(videoId: videoId, preference: preference, priority: interactive ? .urgent : (backgroundPrefetch ? .background : .normal))

        if preferFullLosslessUpgrade || !lossySourcesAllowed || !prefers320Lossy {
            let lossless = await awaitWithBudget(
                losslessTask,
                seconds: budget ?? (interactive ? 10 : 12)
            )
            if let lossless { return lossless }
            if preferFullLosslessUpgrade, allowsFastLossyStart, prefers320FastStart {
                let fallback = await resolveLossyBestWithinBudget(
                    videoId: videoId,
                    seconds: min(budget ?? 10.0, 10.0), priority: interactive ? .urgent : (backgroundPrefetch ? .background : .normal)
                )
                if let fallback {
                    cacheUpgradeResult(fallback, for: videoId)
                }
                return fallback
            }
            return nil
        }

        // In Auto mode with add-ons, start lossless and verified 320 kbps lossy
        // at the same time so slow lossless add-ons never force long cold waits.
        let raceStart = PlaybackPerf.now()
        let lossyTask = await sharedLossyTask(videoId: videoId, priority: interactive ? .urgent : (backgroundPrefetch ? .background : .normal))
        let losslessGrace = interactive ? min(budget ?? 4.0, 0.42) : min(budget ?? 8.0, 1.2)
        if let lossless = await awaitWithBudget(losslessTask, seconds: losslessGrace) {
            return lossless
        }

        let elapsed = Double(PlaybackPerf.elapsedMs(since: raceStart)) / 1000.0
        let totalCap = interactive ? 1.20 : 3.0
        let lossyBudget = max(0.20, totalCap - elapsed)
        if let fallback = await awaitWithBudget(lossyTask, seconds: lossyBudget) {
            cacheUpgradeResult(fallback, for: videoId)
            return fallback
        }
        return nil
    }

    /// Cold-tap fast start for Lossless / Hi-Res when mid-track upgrades are on:
    /// starts lossless within 0.42 s if ready, else fast JioSaavn 320 within 0.48 s
    /// without cancelling the background `sharedAddonLosslessTask`.
    private func resolveFastStartCandidate(videoId: String) async -> PlaybackResult? {
        guard let preference = addonPreference else { return nil }
        if let cached = await currentUpgradeEntry(videoId: videoId),
           PlaybackCachePolicy.isFresh(age: Date().timeIntervalSince(cached.at), ttl: upgradeTTL(for: cached.result)),
           Self.resultMatches(cached.result, preference: preference) {
            return cached.result
        }
        let raceStart = PlaybackPerf.now()
        let losslessTask = await sharedAddonLosslessTask(videoId: videoId, preference: preference, priority: .urgent)
        let fastLossyTask = Task { [self] () -> PlaybackResult? in
            await self.resolveJioSaavnFallback(videoId: videoId)
        }
        if let lossless = await awaitWithBudget(losslessTask, seconds: 0.42) {
            fastLossyTask.cancel()
            return lossless
        }
        let elapsed = Double(PlaybackPerf.elapsedMs(since: raceStart)) / 1000.0
        let lossyBudget = max(0.06, 0.48 - elapsed)
        if let fastHigh = await awaitWithBudget(fastLossyTask, seconds: lossyBudget) {
            return fastHigh
        }
        fastLossyTask.cancel()
        return nil
    }

    private func sharedAddonLosslessTask(
        videoId: String,
        song providedSong: SongItem? = nil,
        preference: AddonQualityPreference,
        priority: EclipseStreamGate.Priority = .normal
    ) async -> Task<PlaybackResult?, Never> {
        let canonical = DeezerPlaybackBoundary.trackID(videoId) != nil
        let selected = if canonical, providedSong == nil {
            await enrichedLookupSong(for: videoId)
        } else { providedSong }
        guard !Task.isCancelled, !canonical || selected != nil else { return Task { nil } }
        let metadataKey = canonical ? selected.map { catalogueMetadataKey($0) + (CatalogueRecoveryContext.attempt(for: videoId)?.keySuffix ?? "") } : nil
        let revision = await MainActor.run { MusicAddonsStore.shared.configurationRevision }
        if let existing = inflightLosslessTasks[videoId] {
            if inflightLosslessRevisions[videoId] == revision, !existing.isCancelled, inflightLosslessPreferences[videoId] == preference, inflightLosslessMetadata[videoId] == metadataKey {
                if priority == .urgent { inflightLosslessPriority[videoId]?.promote() }
                return existing
            }
            existing.cancel()
            clearInflightLossless(videoId: videoId)
        }
        inflightLosslessPreferences[videoId] = preference
        inflightLosslessMetadata[videoId] = metadataKey
        inflightLosslessRevisions[videoId] = revision
        let context = EclipseStreamGate.LookupPriority()
        if priority == .urgent { context.promote() }
        inflightLosslessPriority[videoId] = context
        let task = Task { [self] () -> PlaybackResult? in
            let result = await EclipseStreamGate.$lookupPriority.withValue(context) {
                await self.resolveAddonLossless(videoId: videoId, song: selected, preference: preference, priority: priority)
            }
            let currentRevision = await MainActor.run { MusicAddonsStore.shared.configurationRevision }
            let stillRegistered = self.inflightLosslessPriority[videoId] === context
            if stillRegistered {
                self.clearInflightLossless(videoId: videoId)
            }
            return stillRegistered && revision == currentRevision && !Task.isCancelled ? result : nil
        }
        inflightLosslessTasks[videoId] = task
        return task
    }

    private func clearInflightLossless(videoId: String) {
        inflightLosslessRevisions.removeValue(forKey: videoId)
        inflightLosslessMetadata.removeValue(forKey: videoId)
        inflightLosslessTasks.removeValue(forKey: videoId)
        inflightLosslessPreferences.removeValue(forKey: videoId)
        inflightLosslessPriority.removeValue(forKey: videoId)
    }

    private func sharedLossyTask(
        videoId: String,
        song: SongItem? = nil,
        priority: EclipseStreamGate.Priority = .normal
    ) async -> Task<PlaybackResult?, Never> {
        let canonical = DeezerPlaybackBoundary.trackID(videoId) != nil
        let selected = if canonical, song == nil {
            await enrichedLookupSong(for: videoId)
        } else { song }
        guard !Task.isCancelled, !canonical || selected != nil else { return Task { nil } }
        let metadataKey = canonical ? selected.map(catalogueMetadataKey) : nil
        let revision = await MainActor.run { MusicAddonsStore.shared.configurationRevision }
        if let existing = inflightLossyTasks[videoId] {
            if inflightLossyRevisions[videoId] == revision, !existing.isCancelled, inflightLossyMetadata[videoId] == metadataKey {
                if priority == .urgent { inflightLossyPriority[videoId]?.promote() }
                return existing
            }
            existing.cancel()
            clearInflightLossy(videoId: videoId)
        }
        inflightLossyRevisions[videoId] = revision
        inflightLossyMetadata[videoId] = metadataKey
        let context = EclipseStreamGate.LookupPriority()
        if priority == .urgent { context.promote() }
        inflightLossyPriority[videoId] = context
        let task = Task { [self] () -> PlaybackResult? in
            let result = await EclipseStreamGate.$lookupPriority.withValue(context) {
                await self.resolveLossyBest(videoId: videoId, song: selected, priority: priority)
            }
            let currentRevision = await MainActor.run { MusicAddonsStore.shared.configurationRevision }
            let stillRegistered = self.inflightLossyPriority[videoId] === context
            if stillRegistered {
                self.clearInflightLossy(videoId: videoId)
            }
            return stillRegistered && revision == currentRevision && !Task.isCancelled ? result : nil
        }
        inflightLossyTasks[videoId] = task
        return task
    }

    private func clearInflightLossy(videoId: String) {
        inflightLossyRevisions.removeValue(forKey: videoId)
        inflightLossyMetadata.removeValue(forKey: videoId)
        inflightLossyTasks.removeValue(forKey: videoId)
        inflightLossyPriority.removeValue(forKey: videoId)
    }

    /// Enforces a hard wall-clock budget even if an underlying network provider ignores Task cancellation.
    private func awaitWithBudget(
        _ task: Task<PlaybackResult?, Never>,
        seconds: Double
    ) async -> PlaybackResult? {
        await PlaybackBudgetWait.value(of: task, seconds: seconds)
    }

    /// Canonical Jio callers share only the same verified recording metadata.
    /// Home/Search warming is opportunistic; foreground/queue playback never
    /// inherits a warm-only miss cooldown.
    private func canonicalJioKey(_ song: SongItem) -> String {
        song.videoId + "|metadata:" + catalogueMetadataKey(song)
    }

    private func cachedCanonicalJio(key: String, videoId: String) -> PlaybackResult? {
        guard let cached = canonicalJioCache[key], cached.result.videoId == videoId,
              CatalogueRecoveryContext.attempt(for: videoId)?.rejects(cached.result.streamUrl) != true,
              RecentCataloguePlayback.hasUsableExpiry(cached.result.streamUrl),
              DeezerCarrierHandoff.audioURL(cached.result) != nil else {
            canonicalJioCache.removeValue(forKey: key)
            return nil
        }
        let age = Date().timeIntervalSince(cached.at)
        if PlaybackCachePolicy.isFresh(age: age, ttl: min(300, upgradeTTL(for: cached.result))) {
            return cached.result
        }
        // Retain an unknown-lifetime recent URL for a probe, not for playback.
        if !recentCatalogue.canRevalidate(cached.result, age: age) {
            canonicalJioCache.removeValue(forKey: key)
        }
        return nil
    }

    private func revalidateRecentCanonicalJio(key: String, videoId: String) async -> PlaybackResult? {
        guard CatalogueRecoveryContext.attempt(for: videoId) == nil,
              let old = canonicalJioCache[key], old.result.videoId == videoId,
              recentCatalogue.canRevalidate(old.result, age: Date().timeIntervalSince(old.at)) else { return nil }
        let result = old.result
        let verified: PlaybackResult? = await FirstAvailablePlaybackRace.value(timeout: .milliseconds(800), operations: [{
            guard let final = await Self.verifiedStreamURL(result.streamUrl),
                  final.absoluteString == result.streamUrl else { return nil }
            return result
        }])
        // A late probe must not restore an invalidated or replaced cache entry.
        guard !Task.isCancelled, let current = canonicalJioCache[key],
              current.at == old.at, current.result.streamUrl == result.streamUrl else { return nil }
        guard let verified, recentCatalogue.canRevalidate(verified, age: Date().timeIntervalSince(old.at)) else {
            canonicalJioCache.removeValue(forKey: key)
            return nil
        }
        canonicalJioCache[key] = (verified, Date())
        Log.player.info("CATALOGUE_AUDIO recentJioCache revalidated id=\(videoId)")
        return verified
    }

    private func admitCanonicalJioWarm(key: String, now: ContinuousClock.Instant = .now) -> Bool {
        canonicalJioWarmAttempts = canonicalJioWarmAttempts.filter { now - $0.value < .seconds(5) }
        guard canonicalJioWarmAttempts[key] == nil else { return false }
        if canonicalJioWarmAttempts.count >= 40,
           let oldest = canonicalJioWarmAttempts.min(by: { $0.value < $1.value })?.key {
            canonicalJioWarmAttempts.removeValue(forKey: oldest)
        }
        canonicalJioWarmAttempts[key] = now
        return true
    }

    private func invalidateCanonicalJio(videoId: String) async {
        let prefix = videoId + "|metadata:"
        await canonicalJioRegistry.cancelMatching(prefix: prefix)
        canonicalJioCache = canonicalJioCache.filter { !$0.key.hasPrefix(prefix) }
        canonicalJioWarmAttempts = canonicalJioWarmAttempts.filter { !$0.key.hasPrefix(prefix) }
    }

    /// JioSaavn 320 fallback: query and recording selection are unchanged.
    private func resolveJioSaavnFallback(
        videoId: String,
        song providedSong: SongItem? = nil,
        backgroundWarm: Bool = false
    ) async -> PlaybackResult? {
        guard !Task.isCancelled, !MusicPlaybackIdentity.isExternal(videoId),
              !MusicPlaybackIdentity.isLegacyPencari(videoId) else { return nil }
        let canonicalID = DeezerPlaybackBoundary.trackID(videoId) != nil
        if !canonicalID, let warmed = searchWarmLossyCache[videoId],
           PlaybackCachePolicy.isFresh(age: Date().timeIntervalSince(warmed.at), ttl: min(300, upgradeTTL(for: warmed.result))) {
            return warmed.result
        }
        guard let song = await enrichedLookupSong(for: videoId, provided: providedSong), !Task.isCancelled else {
            return nil
        }
        guard canonicalID else {
            return await resolveJioSaavnNetwork(videoId: videoId, song: song, canonicalKey: nil)
        }
        guard song.videoId == videoId, song.catalogID == videoId else { return nil }
        let key = canonicalJioKey(song)
        if let cached = cachedCanonicalJio(key: key, videoId: videoId) {
            Log.player.info("CATALOGUE_AUDIO jioCache hit id=\(videoId)")
            return cached
        }
        if backgroundWarm, !admitCanonicalJioWarm(key: key) {
            Log.player.info("CATALOGUE_AUDIO jioWarm deferred id=\(videoId)")
            return nil
        }
        // Separate consumer lifetimes: cancelling a Home task must not
        // cancel a concurrent playback or gapless consumer.
        do {
            return try await canonicalJioRegistry.resolve(key: key + (CatalogueRecoveryContext.attempt(for: videoId)?.keySuffix ?? ""), timeout: .seconds(20)) { [self] in
                // Recheck after admission: the previous worker may have
                // completed between this consumer's cache check and registration.
                await self.resolveCanonicalJioWorker(videoId: videoId, song: song, key: key)
            }
        } catch {
            return nil
        }
    }

    private func resolveCanonicalJioWorker(videoId: String, song: SongItem, key: String) async -> PlaybackResult? {
        guard !Task.isCancelled else { return nil }
        if let cached = cachedCanonicalJio(key: key, videoId: videoId) { return cached }
        if let recent = await revalidateRecentCanonicalJio(key: key, videoId: videoId) { return recent }
        guard !Task.isCancelled else { return nil }
        return await resolveJioSaavnNetwork(videoId: videoId, song: song, canonicalKey: key)
    }

    private func resolveJioSaavnNetwork(videoId: String, song: SongItem, canonicalKey: String?) async -> PlaybackResult? {
        let canonical = canonicalKey != nil
        let title = song.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }
        let artist = song.artists.first?.name ?? ""
        let query = artist.isEmpty ? title : "\(artist) \(title)"
        let client = JioSaavnClient()
        // Preserve the legacy single-candidate path. Canonical playback can
        // try a second independently verified recording when the first URL fails.
        let queries = canonical ? Array(DeezerCarrierHandoff.searchQueries(for: song).prefix(2)) : [query]
        var attempted = Set<MusicCatalogID>()
        var resolvedURL: URL?
        for (queryIndex, term) in queries.enumerated() {
            guard !Task.isCancelled, attempted.count < (canonical ? 2 : 1) else { break }
#if PM01_CAPTURE
            let trace = PM01Capture.trace(canonical ? videoId : nil, .jio, .search, queryIndex: queryIndex)
#endif
            let tracks: [MusicCatalogTrack]
            do {
#if PM01_CAPTURE
                tracks = try await PM01Capture.$current.withValue(trace) {
                    try await client.search(query: term, limit: 8)
                }
#else
                tracks = try await client.search(query: term, limit: 8)
#endif
            }
            catch {
#if PM01_CAPTURE
                PM01Capture.emit(trace, .outcome, Task.isCancelled ? .cancelled : .requestFailed)
#endif
                if canonical { Log.player.info("CATALOGUE_AUDIO jioSearch id=\(videoId) failed") }
                continue
            }
            let verified: [MusicCatalogTrack]
            if canonical {
                var reasons: [String: Int] = [:]
                let eligible = tracks.filter { track in
                    if let reason = DeezerCarrierHandoff.jioRejection(song, track) {
                        reasons[reason, default: 0] += 1
                        return false
                    }
                    return true
                }
                let rejected = reasons.keys.sorted().map { "\($0):\(reasons[$0, default: 0])" }.joined(separator: ",")
                verified = DeezerCarrierHandoff.jioRankedCandidates(song, rows: eligible)
                Log.player.info("CATALOGUE_AUDIO jioSearch id=\(videoId) rows=\(tracks.count) verified=\(verified.count) rejected=\(rejected)")
            } else {
                verified = Self.bestCatalogMatch(tracks, title: title, artist: artist, duration: song.duration).map { [$0] } ?? []
            }
#if PM01_CAPTURE
            if let trace {
                let rows = tracks.prefix(24).enumerated().map { index, track in
                    let reason = DeezerCarrierHandoff.jioRejection(song, track)
                    return PM01Capture.Row(index, PM01Capture.jio(track), reason: reason, eligible: reason == nil)
                }
                PM01Capture.emit(trace, .parsed, .returned, source: PM01Capture.song(song, source: true),
                                 rows: rows, totalRows: tracks.count)
            }
#endif
            for candidate in verified where attempted.count < (canonical ? 2 : 1) && attempted.insert(candidate.id).inserted {
                guard !Task.isCancelled else { return nil }
                guard candidate.isStreamable,
                      let url = try? await client.resolveStreamURL(for: candidate.id.rawValue),
                      let final = await Self.verifiedStreamURL(url.absoluteString),
                      CatalogueRecoveryContext.attempt(for: videoId)?.rejects(final.absoluteString) != true else {
#if PM01_CAPTURE
                    if let trace {
                        PM01Capture.emit(trace, .outcome, Task.isCancelled ? .cancelled : .unavailable,
                                         rows: [.init(0, PM01Capture.jio(candidate))])
                    }
#endif
                    if canonical { Log.player.info("CATALOGUE_AUDIO jioCarrier id=\(videoId) unavailable") }
                    continue
                }
#if PM01_CAPTURE
                if let trace {
                    PM01Capture.emit(trace, .outcome, .bound, rows: [.init(0, PM01Capture.jio(candidate))])
                }
#endif
                resolvedURL = final
                break
            }
            if resolvedURL != nil { break }
        }
        guard !Task.isCancelled, let finalURL = resolvedURL else { return nil }
        rememberSourceName("JioSaavn", for: videoId)
        let result = PlaybackResult(
            streamUrl: finalURL.absoluteString,
            itag: 0,
            mimeType: finalURL.pathExtension.lowercased() == "mp3" ? "audio/mpeg" :
                (finalURL.pathExtension.lowercased() == "aac" ? "audio/aac" : "audio/mp4"),
            bitrate: 320_000,
            audioQuality: "jiosaavn-320",
            videoId: videoId,
            title: song.title,
            author: song.artistNamesDisplay,
            duration: song.duration,
            expiresInSeconds: 0,
            clientName: "jiosaavn",
            musicVideoType: nil,
            hasVideoContent: false,
            muxedStreamUrl: nil,
            loudnessDb: nil
        )
        cacheJioResult(result, videoId: videoId, canonicalKey: canonicalKey)
        return result
    }

    private func cacheJioResult(_ result: PlaybackResult, videoId: String, canonicalKey: String?) {
        guard !Task.isCancelled else { return }
        if let canonicalKey {
            if canonicalJioCache[canonicalKey] == nil, canonicalJioCache.count >= 40,
               let oldest = recentCatalogue.evictionKey(in: canonicalJioCache, id: { $0.result.videoId }, date: { $0.at }) {
                canonicalJioCache.removeValue(forKey: oldest)
            }
            canonicalJioCache[canonicalKey] = (result, Date())
        } else {
            if searchWarmLossyCache[videoId] == nil, searchWarmLossyCache.count >= 40,
               let oldest = searchWarmLossyCache.min(by: { $0.value.at < $1.value.at })?.key {
                searchWarmLossyCache.removeValue(forKey: oldest)
            }
            searchWarmLossyCache[videoId] = (result, Date())
        }
    }

    /// JioSaavn and the add-on AAC 320 copy race each other.
    private func resolveLossyBest(
        videoId: String,
        song providedSong: SongItem? = nil,
        priority: EclipseStreamGate.Priority = .normal,
        losslessFallbackMode: MusicQualityMode? = nil
    ) async -> PlaybackResult? {
        guard !Task.isCancelled else { return nil }
        if DeezerPlaybackBoundary.trackID(videoId) == nil,
           let warmed = searchWarmLossyCache[videoId],
           PlaybackCachePolicy.isFresh(age: Date().timeIntervalSince(warmed.at), ttl: min(300, upgradeTTL(for: warmed.result))) {
            return warmed.result
        }
        if let song = providedSong, song.videoId == videoId, song.catalogID == videoId,
           DeezerPlaybackBoundary.trackID(videoId) != nil,
           let cached = cachedCanonicalJio(key: canonicalJioKey(song), videoId: videoId) {
            return cached
        }
        let hasAddonAAC = await MainActor.run {
            SettingsStore.shared.hasMusicAddons
                && MusicAddonsStore.shared.availableAudioCapabilities.aac320
        }
        if DeezerPlaybackBoundary.trackID(videoId) != nil {
            // Do not let a losing provider delay a verified source or the next tier.
            let recovery = CatalogueRecoveryContext.attempt(for: videoId)
            let jio: @Sendable () async -> PlaybackResult? = {
                let candidate = await CatalogueRecoveryContext.$current.withValue(recovery) {
                    await self.resolveJioSaavnFallback(videoId: videoId, song: providedSong)
                }
                guard let result = candidate,
                      recovery?.rejects(result.streamUrl) != true,
                      !Task.isCancelled, result.videoId == videoId,
                      DeezerCarrierHandoff.audioURL(result) != nil else { return nil }
                return result
            }
            let addon: @Sendable () async -> PlaybackResult? = {
                let candidate = await CatalogueRecoveryContext.$current.withValue(recovery) {
                    await self.resolveAddonAAC(videoId: videoId, song: providedSong,
                        priority: priority, losslessFallbackMode: losslessFallbackMode)
                }
                guard let result = candidate,
                      recovery?.rejects(result.streamUrl) != true,
                      !Task.isCancelled, result.videoId == videoId,
                      DeezerCarrierHandoff.audioURL(result) != nil else { return nil }
                return result
            }
            return await FirstAvailablePlaybackRace.value(
                timeout: .seconds(20), operations: hasAddonAAC ? [jio, addon] : [jio])
        }
        if !hasAddonAAC {
            return await resolveJioSaavnFallback(videoId: videoId, song: providedSong)
        }
        return await withTaskGroup(of: PlaybackResult?.self) { group in
            group.addTask {
                await self.resolveAddonAAC(videoId: videoId, song: providedSong, priority: priority,
                                           losslessFallbackMode: losslessFallbackMode)
            }
            group.addTask { await self.resolveJioSaavnFallback(videoId: videoId, song: providedSong) }
            var best: PlaybackResult?
            for await candidate in group {
                guard let candidate else { continue }
                if losslessFallbackMode != nil,
                   (candidate.videoId != videoId || DeezerCarrierHandoff.audioURL(candidate) == nil) {
                    continue
                }
                best = candidate
                break
            }
            group.cancelAll()
            return best
        }
    }

    /// Race source discovery against a deadline: never wait indefinitely
    /// for an unavailable provider when the user requested High quality.
    /// Returns the first add-on/JioSaavn result or nil after the budget. Uses
    /// a shared task so an immediate background upgrade after a fast timeout
    /// reuses the same in-flight lookup instead of duplicating requests.
    private func resolveLossyBestWithinBudget(
        videoId: String,
        seconds: Double,
        priority: EclipseStreamGate.Priority = .normal
    ) async -> PlaybackResult? {
        let task = await sharedLossyTask(videoId: videoId, priority: priority)
        return await awaitWithBudget(task, seconds: seconds)
    }

    /// The selected FLAC tier is a preference for canonical online playback.
    /// Only the caller that has already attempted FLAC may opt into AAC here.
    private func permitsAddonAAC(videoId: String, losslessFallbackMode: MusicQualityMode?) -> Bool {
        guard SettingsStore.shared.hasMusicAddons else { return false }
        if let mode = losslessFallbackMode {
            return mode.prefersLossless && SettingsStore.shared.activeStreamingMode == mode
                && DeezerPlaybackBoundary.trackID(videoId) != nil
        }
        return allowsFastLossyStart && prefers320FastStart
    }

    /// AAC 320 fallback from the add-ons.
    private func resolveAddonAAC(
        videoId: String,
        song providedSong: SongItem? = nil,
        priority: EclipseStreamGate.Priority = .normal,
        losslessFallbackMode: MusicQualityMode? = nil
    ) async -> PlaybackResult? {
        guard !Task.isCancelled,
              permitsAddonAAC(videoId: videoId, losslessFallbackMode: losslessFallbackMode) else { return nil }
        let revision = await MainActor.run { MusicAddonsStore.shared.configurationRevision }
        guard !MusicPlaybackIdentity.isExternal(videoId),
              !MusicPlaybackIdentity.isLegacyPencari(videoId) else { return nil }
        guard let song = await enrichedLookupSong(for: videoId, provided: providedSong) else {
            return nil
        }
#if PM01_CAPTURE
        let handoff = PM01Capture.trace(videoId, .addon, .handoff)
#endif
        let anyLossy = SettingsStore.shared.activeStreamingMode == .auto && losslessFallbackMode == nil
        guard let match = await AddonSourceResolver.bestLossyMatch(for: song, priority: priority,
            allowAnyLossy:anyLossy, verifyURL: { url in
            await Self.verifiedStreamURL(url.absoluteString)
        }) else {
#if PM01_CAPTURE
            PM01Capture.emit(handoff, .outcome, Task.isCancelled ? .cancelled : .noResult,
                             source: PM01Capture.song(song, source: true))
#endif
            return nil
        }
        guard case .url(let url) = match.stream.kind else {
#if PM01_CAPTURE
            PM01Capture.emit(handoff, .outcome, .rejected,
                             rows: [.init(0, PM01Capture.addon(match.track), reason: "nonURLCarrier")])
#endif
            return nil
        }
        guard let finalURL = match.verifiedURL,
              CatalogueRecoveryContext.attempt(for: videoId)?.rejects(url.absoluteString) != true,
              CatalogueRecoveryContext.attempt(for: videoId)?.rejects(finalURL.absoluteString) != true else {
#if PM01_CAPTURE
            PM01Capture.emit(handoff, .outcome, Task.isCancelled ? .cancelled : .unavailable,
                             rows: [.init(0, PM01Capture.addon(match.track), reason: "urlVerificationFailed")])
#endif
            return nil
        }
        let sourceName = await addonName(for: match.track.installationKey)
        let duration = song.duration > 0 ? song.duration : (match.track.durationSeconds ?? 0)
        guard let lifetime = Self.addonRemainingLifetime(match.stream) else {
#if PM01_CAPTURE
            PM01Capture.emit(handoff, .outcome, .unavailable,
                             rows: [.init(0, PM01Capture.addon(match.track), reason: "expiredCarrier")])
#endif
            return nil
        }
        let result = PlaybackResult(
            streamUrl: finalURL.absoluteString,
            itag: 0,
            mimeType: match.stream.mimeType,
            bitrate: anyLossy ? max(0,match.stream.bitrate) : (match.stream.bitrate > 0 ? match.stream.bitrate : 320_000),
            audioQuality: anyLossy ? "addon-aac-auto" : "addon-aac-320",
            videoId: videoId,
            title: song.title,
            author: song.artistNamesDisplay,
            duration: duration,
            expiresInSeconds: lifetime,
            clientName: "addon",
            musicVideoType: nil,
            hasVideoContent: false,
            muxedStreamUrl: nil,
            loudnessDb: nil,
            addonConfigurationRevision: revision
        )
        let currentRevision = await MainActor.run { MusicAddonsStore.shared.configurationRevision }
        guard !Task.isCancelled, revision == currentRevision,
              anyLossy == (SettingsStore.shared.activeStreamingMode == .auto && losslessFallbackMode == nil),
              permitsAddonAAC(videoId: videoId, losslessFallbackMode: losslessFallbackMode) else {
#if PM01_CAPTURE
            PM01Capture.emit(handoff, .outcome, Task.isCancelled ? .cancelled : .rejected,
                             rows: [.init(0, PM01Capture.addon(match.track), reason: "configurationOrIntentChanged")])
#endif
            return nil
        }
#if PM01_CAPTURE
        PM01Capture.emit(handoff, .outcome, .bound,
                         source: PM01Capture.song(song, source: true),
                         rows: [.init(0, PM01Capture.addon(match.track))])
#endif
        if let sourceName { rememberSourceName(sourceName, for: videoId) }
        // A late FLAC result may already have populated the upgrade cache.
        // Never replace it with the lower tier requested after a FLAC miss.
        if losslessFallbackMode == nil { cacheUpgradeResult(result, for: videoId, song: song) }
        if DeezerPlaybackBoundary.trackID(videoId) == nil,
           MusicRecordingSelectionPolicy.requiresLocalM4APrebuffer(
            url: finalURL,
            mimeType: result.mimeType,
            clientName: result.clientName
        ) {
            Task {
                await StreamPrebuffer.shared.warmBackground(videoId: videoId, result: result)
            }
        }
        return result
    }

    private func cacheUpgradeResult(_ result: PlaybackResult, for videoId: String, song: SongItem? = nil) {
        guard !Task.isCancelled, result.clientName != "addon" || result.addonConfigurationRevision != nil else { return }
        var metadataKey: String? = nil
        if DeezerPlaybackBoundary.trackID(videoId) != nil {
            guard let song, song.videoId == videoId, song.catalogID == videoId else { return }
            metadataKey = catalogueMetadataKey(song)
        }
        if upgradeResultCache[videoId] == nil, upgradeResultCache.count >= 100,
           let oldest = recentCatalogue.evictionKey(in: upgradeResultCache, id: { $0.result.videoId }, date: { $0.at }) {
            upgradeResultCache.removeValue(forKey: oldest)
        }
        upgradeResultCache[videoId] = (result, Date(), metadataKey)
    }

    /// Same track as a lossless stream on one of the installed add-ons.
    private func resolveAddonLossless(
        videoId: String,
        song providedSong: SongItem? = nil,
        preference: AddonQualityPreference,
        priority: EclipseStreamGate.Priority = .normal
    ) async -> PlaybackResult? {
        guard addonPreference == preference else { return nil }
        let revision = await MainActor.run { MusicAddonsStore.shared.configurationRevision }
        guard !MusicPlaybackIdentity.isExternal(videoId) else { return nil }
        recoverableLosslessMisses.remove(videoId)
        guard let song = await enrichedLookupSong(for: videoId, provided: providedSong) else {
            rememberRecoverableLosslessMiss(videoId)
            return nil
        }
        let hadCompleteMetadata = !song.artists.isEmpty
            && !(song.album ?? "").isEmpty
            && song.title != videoId
            && song.title != "Unknown"
        guard let match = await AddonSourceResolver.bestMatch(
                  for: song,
                  requireCD: preference.requireCD,
                  preferAtmos: preference.preferAtmos,
                  preferHiRes: preference.preferHiRes,
                  priority: priority
              ) else {
            // Only retry a clean empty response if track metadata wasn't complete yet.
            if !hadCompleteMetadata {
                rememberRecoverableLosslessMiss(videoId)
            }
            return nil
        }
        guard (preference.allowLossless && match.stream.qualityTier == "Lossless")
                  || (preference.preferAtmos && match.stream.qualityTier == "Atmos") else {
            return nil
        }
        guard case .url(let url) = match.stream.kind,
              let finalURL = await Self.verifiedStreamURL(url.absoluteString),
              CatalogueRecoveryContext.attempt(for: videoId)?.rejects(finalURL.absoluteString) != true else {
            // Add-on matched a lossless stream, but the link isn't readable yet (e.g. warming).
            rememberRecoverableLosslessMiss(videoId)
            return nil
        }
        if let name = await addonName(for: match.track.installationKey) {
            rememberSourceName(name, for: videoId)
        }
        guard let lifetime = Self.addonRemainingLifetime(match.stream) else { return nil }
        let result = PlaybackResult(
            streamUrl: finalURL.absoluteString,
            itag: 0,
            mimeType: match.stream.mimeType,
            bitrate: match.stream.bitrate,
            audioQuality: match.stream.qualityTier == "Atmos"
                ? "addon-atmos"
                : (match.stream.isHiRes ? "addon-hi-res" : "addon-cd"),
            videoId: videoId,
            title: song.title,
            author: song.artistNamesDisplay,
            duration: song.duration,
            expiresInSeconds: lifetime,
            clientName: "addon",
            musicVideoType: nil,
            hasVideoContent: false,
            muxedStreamUrl: nil,
            loudnessDb: nil,
            addonConfigurationRevision: revision
        )
        let currentRevision = await MainActor.run { MusicAddonsStore.shared.configurationRevision }
        guard !Task.isCancelled, revision == currentRevision, addonPreference == preference else { return nil }
        cacheUpgradeResult(result, for: videoId, song: song)
        return result
    }

    private static func isLosslessResult(_ result: PlaybackResult) -> Bool {
        losslessLabel(result) != nil
    }

    private static func isHiResResult(_ result: PlaybackResult) -> Bool {
        losslessLabel(result) == "FLAC · Hi-Res"
    }

    private static func tierRank(_ label: String?) -> Int {
        switch label {
        case "Dolby Atmos": return 3
        case "Lossless": return 2
        case "High": return 1
        default: return 0
        }
    }

    private func localM4AURLIfRequired(
        for videoId: String,
        result: PlaybackResult,
        timeoutSeconds: Double,
        generation: Int? = nil
    ) async -> (url: URL?, required: Bool) {
        if let existing = await StreamPrebuffer.shared.localURL(
            for: videoId,
            expectedSourceURL: result.streamUrl
        ) {
            return (existing, false)
        }
        let required = URL(string: result.streamUrl).map {
            MusicRecordingSelectionPolicy.requiresLocalM4APrebuffer(
                url: $0, mimeType: result.mimeType, clientName: result.clientName
            )
        } ?? false
        guard required else { return (nil, false) }

        let started = PlaybackPerf.now()
        let localURL = await StreamPrebuffer.shared.ensureLocalURL(
            for: videoId,
            result: result,
            timeoutSeconds: timeoutSeconds
        )
        if let generation {
            PlaybackPerf.step(
                generation: generation,
                "addonLocalM4APrebuffer",
                videoId: videoId,
                stepMs: PlaybackPerf.elapsedMs(since: started),
                detail: "hit=\(localURL != nil)"
            )
        }
        return (localURL, true)
    }

    /// Restore the existing compatibility gate only on extensionless carriers.
    /// Ordinary canonical MP4, FLAC, HLS and explicit MIME hints remain direct.
    private func canonicalM4AURLIfRequired(
        for videoId: String, result: PlaybackResult, generation: Int? = nil
    ) async -> (url: URL?, required: Bool) {
        guard result.videoId == videoId, let remote = URL(string:result.streamUrl),
              MusicRecordingSelectionPolicy.requiresLocalM4APrebuffer(
                url:remote,mimeType:result.mimeType,clientName:result.clientName) else { return (nil,false) }
        let cacheID = StreamPrebuffer.canonicalCacheID(videoId:videoId,sourceURL:result.streamUrl)
        let staged = await localM4AURLIfRequired(for:cacheID,result:result,timeoutSeconds:5.0,generation:generation)
        return (staged.url,true)
    }

    /// Optional mid-track upgrade (user setting). Pre-buffers and verifies the
    /// better stream before fading out, reloads at the live position, and
    /// fades back in smoothly.
    @discardableResult
    private func applyUpgradeIfEnabled(
        _ result: PlaybackResult,
        videoId: String,
        ignoreUpgradeSetting: Bool = false
    ) async -> Bool {
        guard ignoreUpgradeSetting || SettingsStore.shared.upgradeDuringPlayback else { return false }
        let initialState = await MainActor.run {
            (
                videoId: NowPlaying.shared.videoId,
                isPlaying: NowPlaying.shared.isPlaying,
                label: NowPlaying.shared.qualityBadgeLabel,
                generation: NowPlaying.shared.playbackGeneration
            )
        }
        guard initialState.videoId == videoId, initialState.isPlaying else { return false }

        let newLabel = Self.qualityLabel(result)
        guard Self.tierRank(newLabel) > Self.tierRank(initialState.label) else { return false }

        let swapKey = "\(initialState.generation)|\(videoId)"
        guard activeUpgradeSwaps.insert(swapKey).inserted else { return false }
        defer { activeUpgradeSwaps.remove(swapKey) }

        // Pre-buffer / verify WHILE the active stream continues playing so the
        // listener never waits in silence during add-on CDN download.
        let localCheck = await localM4AURLIfRequired(
            for: videoId,
            result: result,
            timeoutSeconds: 8.0,
            generation: initialState.generation
        )
        let playbackURL: String
        if let localURL = localCheck.url {
            playbackURL = localURL.absoluteString
        } else if localCheck.required {
            return false
        } else if let remoteURL = URL(string: result.streamUrl),
                  LocalAudioProxy.shouldProxyChunks(mimeType: result.mimeType, remoteURL: remoteURL) {
            await LocalAudioProxy.shared.warmPrefix(videoId: videoId, result: result)
            let proxyInfo = await LocalAudioProxy.shared.playbackURL(
                for: videoId,
                sourceURL: result.streamUrl,
                mimeType: result.mimeType
            )
            if let proxyInfo, proxyInfo.warmedChunk0 {
                playbackURL = proxyInfo.url.absoluteString
            } else {
                guard await Self.verifyStream(result.streamUrl) else {
                    upgradeResultCache[videoId] = nil
                    return false
                }
                playbackURL = proxyInfo?.url.absoluteString ?? result.streamUrl
            }
        } else if let bufferedURL = await StreamPrebuffer.shared.ensureLocalURL(
            for: videoId,
            result: result,
            timeoutSeconds: 8.0
        ) {
            playbackURL = bufferedURL.absoluteString
        } else {
            // Never cut the current audio for a stream that can't even serve bytes.
            guard await Self.verifyStream(result.streamUrl) else {
                upgradeResultCache[videoId] = nil
                return false
            }
            playbackURL = result.streamUrl
        }

        // Snapshot live position AFTER background download/verification completes.
        let snapshot = await MainActor.run {
            (
                videoId: NowPlaying.shared.videoId,
                isPlaying: NowPlaying.shared.isPlaying,
                position: NowPlaying.shared.currentTime,
                label: NowPlaying.shared.qualityBadgeLabel,
                oldURL: NowPlaying.shared.currentStreamURL,
                oldLossless: NowPlaying.shared.currentLosslessLabel,
                generation: NowPlaying.shared.playbackGeneration
            )
        }
        guard snapshot.videoId == videoId,
              snapshot.isPlaying,
              snapshot.generation == initialState.generation,
              Self.tierRank(newLabel) > Self.tierRank(snapshot.label),
              await isCurrentIntent(snapshot.generation) else {
            return false
        }

        let position = snapshot.position
        let oldLabel = snapshot.label
        let oldURL = snapshot.oldURL
        let oldLossless = snapshot.oldLossless
        let intentGeneration = snapshot.generation
        let song = await queueSong(for: videoId)
        let resolvedDuration: TimeInterval? = result.duration.flatMap {
            $0 > 0 ? TimeInterval($0) : nil
        } ?? song.flatMap { $0.duration > 0 ? TimeInterval($0.duration) : nil }
        let targetVolume = await MainActor.run { SettingsStore.shared.playerVolume }
        guard await isCurrentIntent(intentGeneration) else { return false }

        Log.player.info(
            "MID_TRACK_UPGRADE begin videoId=\(videoId) client=\(result.clientName) from=\(oldLabel ?? "nil") to=\(newLabel ?? "nil") prebuffered=\(localCheck.url != nil) pos=\(String(format: "%.2f", position))"
        )
        let upgradeSourceName = sourceName(for: result, videoId: videoId)
        let apoloActive = await MainActor.run { PlayerController.shared.isApoloActive }
        guard await isCurrentAddonResult(result), await isCurrentIntent(intentGeneration) else { return false }
        if apoloActive {
            let swapped = await PlayerController.shared.crossfadeToApoloUpgrade(
                urlString: playbackURL,
                videoId: videoId,
                duration: resolvedDuration,
                losslessLabel: Self.losslessLabel(result),
                qualityLabel: newLabel,
                sourceMIMEType: result.mimeType,
                isAtmos: result.audioQuality.lowercased().contains("atmos"),
                intentGeneration: intentGeneration
            )
            if swapped, await isCurrentIntent(intentGeneration) {
                await MainActor.run {
                    NowPlaying.shared.currentResult = result
                    NowPlaying.shared.currentSourceName = upgradeSourceName
                }
            }
            return swapped
        }

        await PlayerController.shared.fadeVolume(to: 0, duration: 0.12)
        await PlayerController.shared.play(
            url: playbackURL,
            title: song?.title,
            artist: song?.artistNamesDisplay,
            videoId: videoId,
            duration: resolvedDuration,
            artists: song?.artists ?? [],
            thumbnailUrl: song?.thumbnailUrl,
            losslessLabel: Self.losslessLabel(result),
            qualityLabel: newLabel,
            startAt: position,
            intentGeneration: intentGeneration,
            sourceMIMEType: result.mimeType,
            isAtmos: result.audioQuality.lowercased().contains("atmos")
        )
        guard await isCurrentIntent(intentGeneration) else {
            await MainActor.run {
                PlayerController.shared.setVolumeOverride(targetVolume)
            }
            return false
        }
        if await isCurrentIntent(intentGeneration) {
            await MainActor.run {
                NowPlaying.shared.currentResult = result
                NowPlaying.shared.currentSourceName = upgradeSourceName
            }
        }
        // Stay muted while the new stream buffers; fade in only once audio is
        // actually advancing. Fading during buffering made it enter abruptly
        // at full volume.
        var started = false
        for _ in 0..<60 {
            try? await Task.sleep(for: .milliseconds(50))
            let time = await MainActor.run { NowPlaying.shared.currentTime }
            let currentId = await MainActor.run { NowPlaying.shared.videoId }
            let generation = await MainActor.run {
                NowPlaying.shared.playbackGeneration
            }
            if currentId != videoId || generation != intentGeneration { break }
            if time > position + 0.05 { started = true; break }
        }

        guard await isCurrentIntent(intentGeneration) else {
            await MainActor.run {
                PlayerController.shared.setVolumeOverride(targetVolume)
            }
            return false
        }

        if started {
            await PlayerController.shared.fadeVolume(to: targetVolume, duration: 0.35)
            await MainActor.run { PlayerController.shared.setVolumeOverride(nil) }
            return true
        }

        // Didn't start: roll back to the previous stream, audible again.
        upgradeResultCache[videoId] = nil
        await MainActor.run { PlayerController.shared.setVolumeOverride(targetVolume) }
        if let oldURL {
            await PlayerController.shared.play(
                url: oldURL,
                title: song?.title,
                artist: song?.artistNamesDisplay,
                videoId: videoId,
                duration: resolvedDuration,
                artists: song?.artists ?? [],
                thumbnailUrl: song?.thumbnailUrl,
                losslessLabel: oldLossless,
                qualityLabel: oldLabel ?? "Standard",
                startAt: position,
                intentGeneration: intentGeneration
            )
        }
        await MainActor.run { PlayerController.shared.setVolumeOverride(nil) }
        return false
    }

    /// Cheap reachability check: Range request, 200/206, audio-ish content type.
    /// Verifies the stream and returns the **final** URL (after redirects), so
    /// the renderer doesn't pay the 307/302 hop again when playback starts.
    private static func verifiedStreamURL(_ urlString: String) async -> URL? {
        guard let url = URL(string: urlString) else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 8
        request.setValue("bytes=0-1", forHTTPHeaderField: "Range")
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        guard let (_, response) = try? await session.bytes(for: request),
              let http = response as? HTTPURLResponse else {
            Log.player.info("CATALOGUE_AUDIO carrierProbeRejected reason=transport")
            return nil
        }
        guard http.statusCode == 200 || http.statusCode == 206 else {
            Log.player.info("CATALOGUE_AUDIO carrierProbeRejected reason=http status=\(http.statusCode)")
            return nil
        }
        if let type = http.value(forHTTPHeaderField: "Content-Type")?.lowercased(),
           !(type.contains("audio")
             || type.contains("flac")
             || type.split(separator: ";").first?.trimmingCharacters(in: .whitespacesAndNewlines) == "application/ogg"
             || type.contains("octet-stream")
             || type.contains("video/mp4")) {
            Log.player.info("CATALOGUE_AUDIO carrierProbeRejected reason=contentType")
            return nil
        }
        return response.url ?? url
    }

    private static func verifyStream(_ urlString: String) async -> Bool {
        await verifiedStreamURL(urlString) != nil
    }

    /// Starts listening for queue mutations (radio fill, shuffle, reorder) so
    /// the new next songs get warmed without waiting for a track change.
    func startQueueObserver() {
        guard queueObserver == nil else { return }
        queueObserver = NotificationCenter.default.addObserver(
            forName: .apolloQueueChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { await self?.handleQueueChanged() }
        }
    }

    private func handleQueueChanged() {
        queueChangeTask?.cancel()
        queueChangeTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            await self?.prefetchForCurrentTrack()
        }
    }

    private func prefetchForCurrentTrack() async {
        let lossyOnly = addonPreference == nil && prefers320Lossy
        guard addonPreference != nil || lossyOnly else { return }
        guard let current = await MainActor.run(body: { NowPlaying.shared.videoId }) else { return }
        await prefetchUpcomingUpgrades(after: current, count: 2)
    }

    /// Manually re-triggers quality upgrade for the active track, clearing stale
    /// cached results for `videoId` so a song stuck on Standard (or High) tries fresh.
    func retryUpgradeCurrentTrack() async {
        let state = await MainActor.run {
            (
                videoId: NowPlaying.shared.videoId,
                gen: NowPlaying.shared.playbackGeneration,
                kind: NowPlaying.shared.playbackKind,
                rank: Self.tierRank(NowPlaying.shared.qualityBadgeLabel)
            )
        }
        guard let videoId = state.videoId,
              state.kind == .music,
              !MusicPlaybackIdentity.isExternal(videoId) else { return }

        upgradeResultCache[videoId] = nil
        searchWarmLossyCache[videoId] = nil
        if DeezerPlaybackBoundary.trackID(videoId) != nil {
            await invalidateCanonicalJio(videoId: videoId)
        }
        catalogueFallbackCache = catalogueFallbackCache.filter { $0.value.result.videoId != videoId }
        recoverableLosslessMisses.remove(videoId)
        inflightLosslessTasks[videoId]?.cancel()
        clearInflightLossless(videoId: videoId)
        inflightLossyTasks[videoId]?.cancel()
        clearInflightLossy(videoId: videoId)
        upgradePrefetchTask?.cancel()
        upgradePrefetchTask = nil

        let mode = SettingsStore.shared.activeStreamingMode
        guard mode != .off else { return }

        await MainActor.run {
            if NowPlaying.shared.videoId == videoId,
               NowPlaying.shared.playbackGeneration == state.gen {
                NowPlaying.shared.isUpgradingQuality = true
            }
        }
        defer {
            Task { @MainActor in
                if NowPlaying.shared.videoId == videoId,
                   NowPlaying.shared.playbackGeneration == state.gen {
                    NowPlaying.shared.isUpgradingQuality = false
                }
            }
        }

        var swapped = false
        if self.addonPreference != nil {
            if let upgraded = await self.resolvePreferredUpgrade(
                videoId: videoId,
                interactive: true,
                budget: 24.0,
                ignoreCache: true,
                preferFullLosslessUpgrade: true
            ) {
                swapped = await self.applyUpgradeIfEnabled(upgraded, videoId: videoId, ignoreUpgradeSetting: true)
            }
        } else if allowsFastLossyStart, prefers320FastStart,
                  let lossy = await self.resolveLossyBestWithinBudget(videoId: videoId, seconds: 10.0) {
            cacheUpgradeResult(lossy, for: videoId)
            swapped = await self.applyUpgradeIfEnabled(lossy, videoId: videoId, ignoreUpgradeSetting: true)
        }
        if !swapped,
           mode != .cd,
           allowsFastLossyStart,
           prefers320FastStart,
           await MainActor.run(body: { Self.tierRank(NowPlaying.shared.qualityBadgeLabel) < 1 }),
           let lossy = await self.resolveLossyBestWithinBudget(videoId: videoId, seconds: 10.0) {
            cacheUpgradeResult(lossy, for: videoId)
            _ = await self.applyUpgradeIfEnabled(lossy, videoId: videoId, ignoreUpgradeSetting: true)
        }
    }

    /// Boundary-only upgrade: warm this track (for replays) and the next one
    /// so it *starts* in the better source. Never swaps mid-track.
    private func scheduleUpgradePrefetch(videoId: String) {
        upgradePrefetchTask?.cancel()
        upgradePrefetchTask = Task {
            let upgradesEnabled = SettingsStore.shared.upgradeDuringPlayback
            let mode = SettingsStore.shared.activeStreamingMode
            if upgradesEnabled, (self.addonPreference != nil || (self.allowsFastLossyStart && self.prefers320FastStart)) {
                let selection = await MainActor.run {
                    (NowPlaying.shared.videoId, NowPlaying.shared.playbackGeneration)
                }
                guard !Task.isCancelled, selection.0 == videoId else { return }
                let intentGen = selection.1
                let currentEntry = await self.currentUpgradeEntry(videoId: videoId)
                let cachedIsLossless = currentEntry.map { Self.isLosslessResult($0.result) } ?? false
                let needsFetch = (mode == .high || self.addonPreference == nil)
                    ? (currentEntry == nil)
                    : !cachedIsLossless
                if needsFetch {
                    await MainActor.run {
                        if !Task.isCancelled, NowPlaying.shared.videoId == videoId,
                           NowPlaying.shared.playbackGeneration == intentGen {
                            NowPlaying.shared.isUpgradingQuality = true
                        }
                    }
                }
                var swapped = false
                if self.addonPreference != nil {
                    if let upgraded = await self.resolvePreferredUpgrade(
                        videoId: videoId,
                        interactive: false,
                        budget: 24.0,
                        preferFullLosslessUpgrade: true
                    ) {
                        guard !Task.isCancelled else { return }
                        swapped = await self.applyUpgradeIfEnabled(upgraded, videoId: videoId)
                    }
                } else if let high = await self.resolveLossyBestWithinBudget(videoId: videoId, seconds: 10.0) {
                    self.cacheUpgradeResult(high, for: videoId)
                    guard !Task.isCancelled else { return }
                    swapped = await self.applyUpgradeIfEnabled(high, videoId: videoId)
                }
                guard !Task.isCancelled else { return }

                // Warm the upcoming queue tracks in parallel once the first upgrade pass completes.
                let queueWarmTask = Task {
                    guard !Task.isCancelled else { return }
                    await self.prefetchUpcomingUpgrades(after: videoId, count: 2)
                    let stillOwned = await MainActor.run {
                        NowPlaying.shared.videoId == videoId
                            && NowPlaying.shared.playbackGeneration == intentGen
                    }
                    guard !Task.isCancelled, stillOwned else { return }
                    await self.prefetchNextMetadata(after: videoId)
                }
                defer { queueWarmTask.cancel() }

                // If Lossless didn't land cleanly (or we're still stuck on Standard),
                // finish any in-flight tasks, upgrade to High (320) if available, and retry
                // lossless only when a recoverable miss occurred.
                if !swapped {
                    var currentRank = await MainActor.run {
                        Self.tierRank(NowPlaying.shared.qualityBadgeLabel)
                    }
                    if mode != .high,
                       self.addonPreference != nil,
                       currentRank < 2,
                       let inflight = self.inflightLosslessTasks[videoId],
                       let lateResult = await inflight.value {
                        guard !Task.isCancelled else {
                            queueWarmTask.cancel()
                            return
                        }
                        swapped = await self.applyUpgradeIfEnabled(lateResult, videoId: videoId)
                        if !swapped, Self.tierRank(Self.qualityLabel(lateResult)) >= 2 {
                            self.rememberRecoverableLosslessMiss(videoId)
                        }
                        currentRank = await MainActor.run {
                            Self.tierRank(NowPlaying.shared.qualityBadgeLabel)
                        }
                    }
                    // Still stuck on Standard: wait out any in-flight High (320) lookup
                    // so songs without Lossless never remain stranded on YouTube Standard.
                    if currentRank < 1,
                       self.allowsFastLossyStart,
                       self.prefers320FastStart {
                        var lossyResult: PlaybackResult?
                        if let inflightLossy = self.inflightLossyTasks[videoId] {
                            lossyResult = await inflightLossy.value
                        }
                        if lossyResult == nil, !Task.isCancelled {
                            lossyResult = await self.resolveLossyBestWithinBudget(videoId: videoId, seconds: 8.0)
                        }
                        guard !Task.isCancelled else {
                            queueWarmTask.cancel()
                            return
                        }
                        if let lossyResult {
                            self.cacheUpgradeResult(lossyResult, for: videoId)
                            _ = await self.applyUpgradeIfEnabled(lossyResult, videoId: videoId)
                            currentRank = await MainActor.run {
                                Self.tierRank(NowPlaying.shared.qualityBadgeLabel)
                            }
                        }
                    }
                    if mode != .high,
                       self.addonPreference != nil,
                       !swapped,
                       currentRank < 2,
                       self.recoverableLosslessMisses.contains(videoId) {
                        for delaySeconds in [3, 8, 15] {
                            try? await Task.sleep(for: .seconds(delaySeconds))
                            guard !Task.isCancelled else { break }
                            let shouldRetry = await MainActor.run {
                                NowPlaying.shared.videoId == videoId
                                    && NowPlaying.shared.playbackGeneration == intentGen
                                    && NowPlaying.shared.isPlaying
                                    && SettingsStore.shared.upgradeDuringPlayback
                                    && Self.tierRank(NowPlaying.shared.qualityBadgeLabel) < 2
                            }
                            guard shouldRetry else { break }
                            if let cached = await self.currentUpgradeEntry(videoId: videoId),
                               !Self.isLosslessResult(cached.result) {
                                self.upgradeResultCache[videoId] = nil
                            }
                            if let retryResult = await self.resolvePreferredUpgrade(
                                videoId: videoId,
                                interactive: false,
                                budget: 24.0,
                                ignoreCache: false,
                                preferFullLosslessUpgrade: true
                            ) {
                                guard !Task.isCancelled else { break }
                                let didSwap = await self.applyUpgradeIfEnabled(retryResult, videoId: videoId)
                                let newRank = await MainActor.run {
                                    Self.tierRank(NowPlaying.shared.qualityBadgeLabel)
                                }
                                if didSwap && newRank >= 2 { break }
                                if Self.tierRank(Self.qualityLabel(retryResult)) >= 2 {
                                    self.rememberRecoverableLosslessMiss(videoId)
                                }
                            }
                            if !self.recoverableLosslessMisses.contains(videoId) {
                                break
                            }
                        }
                    }
                }

                if !Task.isCancelled {
                    await MainActor.run {
                        if NowPlaying.shared.videoId == videoId,
                           NowPlaying.shared.playbackGeneration == intentGen {
                            NowPlaying.shared.isUpgradingQuality = false
                        }
                    }
                }
                await withTaskCancellationHandler {
                    await queueWarmTask.value
                } onCancel: {
                    queueWarmTask.cancel()
                }
                return
            }

            guard !Task.isCancelled else { return }
            await self.prefetchUpcomingUpgrades(after: videoId, count: 2)
            await self.prefetchNextMetadata(after: videoId)

            if self.addonPreference != nil, !upgradesEnabled,
               self.upgradeResultCache[videoId] == nil,
               !Task.isCancelled {
                // Replay cache for the current track, after the queue is warm.
                _ = await self.resolvePreferredUpgrade(videoId: videoId, budget: 20)
            }
        }
        schedulePrefetchRefresh(videoId: videoId)
    }

    /// Add-on URLs expire; re-warm the next songs when this track is about to
    /// end. Polls so it also works when the duration was unknown at start.
    private func schedulePrefetchRefresh(videoId: String) {
        prefetchRefreshTask?.cancel()
        prefetchRefreshTask = Task { [weak self] in
            let selection = await MainActor.run {
                (NowPlaying.shared.videoId, NowPlaying.shared.playbackGeneration)
            }
            guard !Task.isCancelled, selection.0 == videoId else { return }
            var refreshed = false
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                guard !Task.isCancelled, let self else { return }
                let state = await MainActor.run {
                    (NowPlaying.shared.videoId, NowPlaying.shared.duration, NowPlaying.shared.currentTime,
                     NowPlaying.shared.playbackGeneration)
                }
                guard !Task.isCancelled, state.0 == videoId, state.3 == selection.1 else { return }
                guard state.1 > 0 else { continue }
                if !refreshed, state.1 - state.2 <= 90 {
                    refreshed = true
                    await self.prefetchUpcomingUpgrades(
                        after: videoId,
                        count: 2,
                        refreshSoonExpiring: true
                    )
                }
                if state.2 >= state.1 { return }
            }
        }
    }

    /// Warms catalogue metadata + album cover for the next queue track.
    private func prefetchNextMetadata(after videoId: String) async {
        let snapshot = await MainActor.run {
            (NowPlaying.shared.videoId, NowPlaying.shared.queueSongs, NowPlaying.shared.queueIndex, NowPlaying.shared.playbackGeneration)
        }
        let queue = snapshot.1
        let index = snapshot.2
        guard snapshot.0 == videoId, queue.indices.contains(index),
              queue[index].videoId == videoId,
              queue.indices.contains(index + 1), !Task.isCancelled else { return }
        let next = queue[index + 1]
        guard !MusicPlaybackIdentity.isExternal(next.videoId) else { return }
        let artist = next.artists.first?.name ?? ""
        _ = await MetadataResolver.enrich(
            title: next.title,
            artist: artist,
            album: next.album,
            duration: next.duration
        )
        let stillNext = await MainActor.run {
            let now = NowPlaying.shared
            return now.videoId == videoId && now.playbackGeneration == snapshot.3
                && now.queueSongs.indices.contains(now.queueIndex)
                && now.queueSongs[now.queueIndex].videoId == videoId
                && now.queueSongs.indices.contains(now.queueIndex + 1)
                && now.queueSongs[now.queueIndex + 1].videoId == next.videoId
        }
        guard !Task.isCancelled, stillNext else { return }
        if let album = next.album, !album.isEmpty {
            _ = await AlbumCoverStore.shared.coverURL(album: album, artist: artist)
        }
    }

    /// Warms the next two queue tracks while the current one plays, so both
    /// start straight in the better source instead of waiting for the search.
    /// Runs off the play path, sequentially, with a longer budget for the cold
    /// addon lookups.
    private func isNextPrefetchTarget(
        after videoId: String, generation: Int, catalogID: String, sourceID: String
    ) async -> Bool {
        guard !Task.isCancelled else { return false }
        let matches = await MainActor.run {
            let now = NowPlaying.shared
            guard now.videoId == videoId, now.playbackGeneration == generation,
                  now.queueSongs.indices.contains(now.queueIndex),
                  now.queueSongs[now.queueIndex].videoId == videoId,
                  now.queueSongs.indices.contains(now.queueIndex + 1) else { return false }
            let next = now.queueSongs[now.queueIndex + 1]
            return next.videoId == catalogID || next.videoId == sourceID
                || next.catalogID == catalogID
        }
        return matches && !Task.isCancelled
    }

    private func prefetchUpcomingUpgrades(
        after videoId: String,
        count: Int = 2,
        refreshSoonExpiring: Bool = false
    ) async {
        let lossyOnly = addonPreference == nil && prefers320Lossy
        guard addonPreference != nil || lossyOnly else { return }
        let selection = await MainActor.run {
            (NowPlaying.shared.videoId, NowPlaying.shared.playbackGeneration, NowPlaying.shared.queueSongs, NowPlaying.shared.queueIndex)
        }
        guard !Task.isCancelled, selection.0 == videoId else { return }
        let queue = selection.2
        let index = selection.3
        guard queue.indices.contains(index), queue[index].videoId == videoId else { return }
        let upcomingSongs = Array(queue.dropFirst(index + 1).prefix(count))

        var targets: [(sourceID: String, catalogID: String)] = []
        defer { upgradePrefetchInFlight.subtract(targets.map { $0.sourceID }) }
        var firstUpcomingId: String?
        for (offsetIndex, song) in upcomingSongs.enumerated() {
            guard !Task.isCancelled else { return }
            if case .catalogueTrack = DeezerPlaybackBoundary.route(playbackID:song.videoId,catalogueID:song.catalogID) {
                // NowPlaying owns canonical queue preloads; gapless joins its
                // shared resolver. The legacy observer must not start a third.
                continue
            }
            guard !DeezerPlaybackBoundary.blocksLegacyPlayback(playbackID: song.videoId, catalogueID: song.catalogID) else { continue }
            let resolvedId = song.videoId
            let stillOwned = await MainActor.run {
                PlaybackPrefetchPolicy.ownsSelection(
                    expectedID: videoId, expectedGeneration: selection.1,
                    currentID: NowPlaying.shared.videoId,
                    currentGeneration: NowPlaying.shared.playbackGeneration,
                    cancelled: Task.isCancelled
                )
            }
            guard !Task.isCancelled, stillOwned else { return }
            if offsetIndex == 0 {
                firstUpcomingId = resolvedId
            }
            guard !MusicPlaybackIdentity.isExternal(resolvedId) else { continue }
            if let cached = await currentUpgradeEntry(videoId: resolvedId) {
                let maxAge = min(refreshSoonExpiring ? 90 : 240, upgradeTTL(for: cached.result))
                if PlaybackCachePolicy.isFresh(age: Date().timeIntervalSince(cached.at), ttl: maxAge),
                   acceptsCachedUpgrade(cached.result) {
                    if offsetIndex == 0,
                       await isNextPrefetchTarget(after: videoId, generation: selection.1,
                                                  catalogID: song.videoId, sourceID: resolvedId),
                       acceptsCachedUpgrade(cached.result) {
                        await StreamPrebuffer.shared.warm(videoId: resolvedId, result: cached.result)
                    }
                    continue
                }
            }
            guard upgradePrefetchInFlight.insert(resolvedId).inserted else { continue }
            targets.append((resolvedId, song.videoId))
        }

        for target in targets {
            let id = target.sourceID
            guard !Task.isCancelled else { break }
            // The queue may have moved on while the previous track was warmed.
            let stillUpcoming = await MainActor.run { () -> Bool in
                guard NowPlaying.shared.playbackGeneration == selection.1,
                      let current = NowPlaying.shared.videoId, current == videoId,
                      NowPlaying.shared.queueSongs.indices.contains(NowPlaying.shared.queueIndex),
                      NowPlaying.shared.queueSongs[NowPlaying.shared.queueIndex].videoId == current else {
                    return false
                }
                return PlaybackPrefetchPolicy.containsTarget(
                    upcomingIDs: NowPlaying.shared.queueSongs.dropFirst(NowPlaying.shared.queueIndex + 1).prefix(3).map { $0.videoId },
                    catalogID: target.catalogID, sourceID: id
                )
            }
            guard !Task.isCancelled else { return }
            guard stillUpcoming else { continue }
            await MainActor.run { SponsorBlockIntegration.shared.warm(for: id) }
            var warmedResult: PlaybackResult?
            if addonPreference != nil {
                warmedResult = await resolvePreferredUpgrade(
                    videoId: id,
                    budget: 30,
                    ignoreCache: refreshSoonExpiring,
                    backgroundPrefetch: true
                )
            } else if let lossy = await resolveLossyBest(videoId: id, priority: .background) {
                cacheUpgradeResult(lossy, for: id)
                warmedResult = lossy
            }
            let ownsWarm = await MainActor.run {
                PlaybackPrefetchPolicy.ownsSelection(
                    expectedID: videoId, expectedGeneration: selection.1,
                    currentID: NowPlaying.shared.videoId,
                    currentGeneration: NowPlaying.shared.playbackGeneration,
                    cancelled: Task.isCancelled
                )
            }
            guard !Task.isCancelled, ownsWarm else { return }
            if id == firstUpcomingId,
               await isNextPrefetchTarget(after: videoId, generation: selection.1,
                                          catalogID: target.catalogID, sourceID: id) {
                if let warmedResult, acceptsCachedUpgrade(warmedResult) {
                    await StreamPrebuffer.shared.warm(videoId: id, result: warmedResult)
                } else if let ytCached = await StreamCache.shared.get(videoId: id, context: StreamCache.Context(audioQuality: SettingsStore.shared.effectiveAudioQuality, sessionScope: await InnerTubeClient.apolloShared.streamSessionSnapshot().scope)) {
                    guard await isNextPrefetchTarget(after: videoId, generation: selection.1,
                                                     catalogID: target.catalogID, sourceID: id) else { continue }
                    await StreamPrebuffer.shared.warm(videoId: id, result: ytCached)
                }
            }
        }
    }

    private static func losslessLabel(_ result: PlaybackResult) -> String? {
        let mime = result.mimeType.lowercased()
        let quality = result.audioQuality.lowercased()
        if quality == "addon-hi-res" { return "FLAC · Hi-Res" }
        if quality == "addon-cd" { return "FLAC · CD" }
        if quality == "qobuz-cd" { return "FLAC · CD" }
        if quality.contains("hi-res") || quality.contains("hires") || quality.contains("24") {
            return "FLAC · Hi-Res"
        }
        if mime == "audio/flac" || quality.contains("lossless") { return "FLAC" }
        return nil
    }

    /// Lossless always beats lossy. Between lossy sources, the higher bitrate
    /// wins; if YouTube's bitrate is unknown, prefer a known upgrade.
    private static func shouldPreferUpgrade(
        _ upgrade: PlaybackResult,
        over current: PlaybackResult
    ) -> Bool {
        PlaybackQualityUpgradePolicy.prefersUpgrade(
            upgradeAtmos: upgrade.audioQuality.lowercased().contains("atmos"),
            currentAtmos: current.audioQuality.lowercased().contains("atmos"),
            upgradeLossless: isLosslessResult(upgrade),
            currentLossless: isLosslessResult(current),
            upgradeHiRes: isHiResResult(upgrade),
            currentHiRes: isHiResResult(current),
            upgradeRate: upgrade.bitrate, currentRate: current.bitrate,
            cdMode: SettingsStore.shared.activeStreamingMode == .cd,
            offMode: SettingsStore.shared.activeStreamingMode == .off,
            preferAtmos: SettingsStore.shared.preferAtmos,
            preferHiRes: SettingsStore.shared.activeStreamingPreferHiRes
        )
    }

    /// Badge text is a tier, not a codec: Standard / High / Lossless.
    private static func qualityLabel(_ result: PlaybackResult) -> String? {
        if result.audioQuality.lowercased().contains("atmos") { return "Dolby Atmos" }
        if losslessLabel(result) != nil { return "Lossless" }
        if result.bitrate >= 160_000 { return "High" }
        if result.audioQuality.lowercased().contains("jiosaavn") { return "High" }
        return "Standard"
    }

    /// A catalogue search is not evidence that its first title hit is the
    /// requested recording. Missing artist or duration must fail closed.
    private static func bestCatalogMatch(
        _ tracks: [MusicCatalogTrack],
        title: String,
        artist: String,
        duration: Int
    ) -> MusicCatalogTrack? {
        tracks.first { track in
            TextMatch.verifiedAudioSource(
                wantedTitle: title,
                wantedArtist: artist,
                wantedDuration: duration > 0 ? duration : nil,
                candidateTitle: track.title,
                candidateArtist: track.artist,
                candidateDuration: track.durationSeconds
            )
        }
    }

    /// Plays a downloaded copy if one exists, no matter which source it came
    /// from. Returns nil when the track isn't available offline.
    private func playLocalFile(
        videoId: String,
        intentGeneration: Int
    ) async -> PlaybackResult? {
        guard await isCurrentIntent(intentGeneration) else { return nil }
        guard let localPath = await DownloadManager.shared.localURL(for: videoId) else { return nil }
        guard let container = LocalAudioContainer.inspect(localPath),
              container.matchesExtension(localPath.pathExtension) else { return nil }
        let isFLAC = container == .flac
        let mime = container.mimeType
        let song = await MainActor.run { NowPlaying.shared.queueSongs.first { $0.videoId == videoId } }
        await PlayerController.shared.play(
            url: localPath.absoluteString,
            title: song?.title,
            artist: song?.artists.map(\.name).joined(separator: ", "),
            videoId: videoId,
            duration: song.map { TimeInterval($0.duration) },
            artists: song?.artists ?? [],
            thumbnailUrl: song?.thumbnailUrl,
            losslessLabel: isFLAC ? "FLAC" : nil,
            qualityLabel: isFLAC ? "Lossless" : "Standard",
            intentGeneration: intentGeneration,
            sourceMIMEType: mime
        )
        if await isCurrentIntent(intentGeneration) {
            await MainActor.run {
                guard !Task.isCancelled, NowPlaying.shared.playbackGeneration == intentGeneration else { return }
                NowPlaying.shared.currentSourceName = "Downloaded"
                NowPlaying.shared.updateVideoAvailability()
            }
        }
        if DeezerPlaybackBoundary.trackID(videoId) == nil { scheduleGaplessPrepare(after: videoId) }
        let localResult = PlaybackResult(
            streamUrl: localPath.absoluteString,
            itag: 0,
            mimeType: mime,
            bitrate: 0,
            audioQuality: "local",
            videoId: videoId,
            title: song?.title,
            author: song?.artists.map(\.name).joined(separator: ", "),
            duration: song?.duration,
            expiresInSeconds: Int.max,
            clientName: "local",
            musicVideoType: nil,
            hasVideoContent: false,
            muxedStreamUrl: nil,
            loudnessDb: nil
        )
        if await isCurrentIntent(intentGeneration) {
            await MainActor.run {
                guard !Task.isCancelled, NowPlaying.shared.playbackGeneration == intentGeneration else { return }
                NowPlaying.shared.currentResult = localResult
            }
        }
        return localResult
    }

    private func pauseOutgoingTrack(for incomingVideoId: String, intentGeneration: Int) async {
        await MainActor.run {
            guard !Task.isCancelled,
                  NowPlaying.shared.playbackGeneration == intentGeneration,
                  (NowPlaying.shared.isPlaying || (DeezerPlaybackBoundary.trackID(incomingVideoId) != nil && PlayerController.shared.playState.value == .playing)),
                  let previous = PlayerController.shared.currentVideoId,
                  previous != incomingVideoId else { return }
            // Internal cross-track pause must not impersonate an explicit user Pause.
            PlayerController.shared.setPaused(true, systemRecovery: true)
            PlayerController.shared.setVolumeOverride(nil)
        }
    }

    /// Renew a direct addon source without silently reducing its quality.
    private func resolveDirectAddonRecovery(videoId: String, quality: AddonRecoveryQuality) async throws -> PlaybackResult {
        guard MusicPlaybackIdentity.isAddon(videoId) else { throw MusicCatalogError.unavailableTrack }
        let result = try await resolveAddon(videoId: videoId, recoveryQuality: quality)
        try Task.checkCancellation()
        guard result.videoId == videoId,
              quality.accepts(badge: Self.qualityLabel(result), lossless: Self.losslessLabel(result), mime: result.mimeType),
              let url = URL(string: result.streamUrl),
              ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              url.host != nil, url.user == nil, url.password == nil else {
            throw MusicCatalogError.unavailableTrack
        }
        return result
    }

    /// Resolve a video and start playback. Returns the result used, or throws.
    @discardableResult
    func resolveAndPlay(
        videoId: String,
        intent: Int? = nil,
        addonRecoveryQuality: AddonRecoveryQuality? = nil,
        addonRecoveryTicket: AddonRecoveryTicket? = nil,
        failedCatalogueURL: String? = nil
    ) async throws -> PlaybackResult {
        let intentGeneration: Int
        if let intent {
            intentGeneration = intent
        } else {
            intentGeneration = await MainActor.run { NowPlaying.shared.playbackGeneration }
        }
        guard await isCurrentIntent(intentGeneration) else { throw CancellationError() }
        PlaybackPerf.ensureStarted(generation: intentGeneration, trigger: "resolveAndPlay", videoId: videoId)
        PlaybackPerf.step(generation: intentGeneration, "playbackManagerEnter", videoId: videoId)
        Log.player.info(
            "PLAY_INTENT begin gen=\(intentGeneration) videoId=\(videoId)"
        )
        if let ticket = addonRecoveryTicket {
            guard await MainActor.run(body: { NowPlaying.shared.ownsAddonRecovery(ticket) }) else {
                throw CancellationError()
            }
        }
        // A Deezer ID identifies the recording, not a provider URL. Resolve
        // the exact queue row then use the ordinary player and audio session.
        let selected = await MainActor.run { () -> SongItem? in
            let now = NowPlaying.shared
            guard now.videoId == videoId, now.queueSongs.indices.contains(now.queueIndex) else { return nil }
            let song = now.queueSongs[now.queueIndex]
            return song.videoId == videoId ? song : nil
        }
        switch DeezerPlaybackBoundary.route(playbackID:videoId,catalogueID:selected?.catalogID) {
        case .catalogueTrack:
            guard let selected, selected.catalogID == videoId,
                  await isCurrentIntent(intentGeneration) else { throw CancellationError() }
            gaplessPrepareTask?.cancel()
            gaplessPrepareTask = nil
            let recovery = CatalogueRecoveryContext.Attempt(videoId: videoId, failedURL: failedCatalogueURL)
            if recovery == nil, addonRecoveryTicket == nil,
               let local = await playLocalFile(videoId: videoId, intentGeneration: intentGeneration) {
                return local
            }
            if let recovery {
                try await invalidateCatalogueCarrier(recovery, intentGeneration: intentGeneration)
            }
            await pauseOutgoingTrack(for: videoId, intentGeneration: intentGeneration)
            let result = try await CatalogueRecoveryContext.$current.withValue(recovery) {
                try await resolve(videoId: videoId, song: selected)
            }
            guard await isCurrentIntent(intentGeneration) else { throw CancellationError() }
            return try await playNetworkResult(result, videoId: videoId, intentGeneration: intentGeneration)
        case .other: break
        default: throw MusicCatalogError.unavailableTrack
        }
        // Instant local downloads replace outgoing playback directly in `play()`.
        let localStart = PlaybackPerf.now()
        if addonRecoveryTicket == nil, let local = await playLocalFile(
            videoId: videoId,
            intentGeneration: intentGeneration
        ) {
            PlaybackPerf.step(
                generation: intentGeneration,
                "localHit",
                videoId: videoId,
                stepMs: PlaybackPerf.elapsedMs(since: localStart)
            )
            scheduleUpgradePrefetch(videoId: videoId)
            return local
        }
        guard await isCurrentIntent(intentGeneration) else {
            Log.player.info(
                "PLAY_INTENT drop after local gen=\(intentGeneration) videoId=\(videoId)"
            )
            throw CancellationError()
        }

        // Podcasts are finite audio, not music recordings. They must not
        // enter add-on FLAC/Atmos matching, JioSaavn music fallback or album
        // video/audio rematching, even when the music beta is enabled.
        if let episode = await queueSong(for: videoId),
           episode.contentKind == .episode || episode.contentKind == .podcast {
            await pauseOutgoingTrack(for: videoId, intentGeneration: intentGeneration)
            // RSS podcasts are already direct audio URLs; only true YouTube
            // episode carriers go through the YouTube stream resolver here.
            if MusicPlaybackIdentity.isPodcast(videoId) {
                let result = try await resolvePodcast(videoId: videoId, song: episode)
                guard await isCurrentIntent(intentGeneration) else {
                    throw CancellationError()
                }
                return try await playNetworkResult(
                    result, videoId: videoId, intentGeneration: intentGeneration
                )
            }
            guard MusicPlaybackIdentity.isYouTube(videoId) else {
                throw MusicCatalogError.unavailableTrack
            }
            var request = StreamResolveRequest.playback(videoId: videoId)
            request.options.audioQuality = SettingsStore.shared.effectiveAudioQuality
            let result = try await StreamFallback.resolveFirstValid(
                request,
                using: InnerTubeClient.apolloShared,
                providers: .apolloLive
            )
            guard await isCurrentIntent(intentGeneration) else {
                throw CancellationError()
            }
            return try await playNetworkResult(
                result, videoId: videoId, intentGeneration: intentGeneration
            )
        }
        if MusicPlaybackIdentity.isLegacyPencari(videoId) {
            await pauseOutgoingTrack(for: videoId, intentGeneration: intentGeneration)
            let result = try await resolveLegacyPencari(videoId: videoId)
            try await playNetworkResult(result, videoId: videoId, intentGeneration: intentGeneration)
            scheduleUpgradePrefetch(videoId: videoId)
            return result
        }
        if MusicPlaybackIdentity.isExternal(videoId) {
            await pauseOutgoingTrack(for: videoId, intentGeneration: intentGeneration)
            let result: PlaybackResult
            if MusicPlaybackIdentity.isQobuz(videoId) {
                result = try await resolveQobuz(videoId: videoId)
            } else if MusicPlaybackIdentity.isJioSaavn(videoId) {
                result = try await resolveJioSaavn(videoId: videoId)
            } else if MusicPlaybackIdentity.isAddon(videoId) {
                if let addonRecoveryQuality {
                    result = try await resolveDirectAddonRecovery(videoId: videoId, quality: addonRecoveryQuality)
                } else {
                    result = try await resolveAddon(videoId: videoId)
                }
            } else if MusicPlaybackIdentity.isPodcast(videoId) {
                result = try await resolvePodcast(videoId: videoId)
            } else {
                result = try await resolveAudius(videoId: videoId)
            }
            let song = await queueSong(for: videoId)
            guard await isCurrentIntent(intentGeneration) else { throw CancellationError() }
            try Task.checkCancellation()
            if let ticket = addonRecoveryTicket {
                guard await MainActor.run(body: {
                    NowPlaying.shared.ownsAddonRecovery(ticket)
                        && PlayerController.shared.canRecoverAfterSourceFailure
                }) else { throw CancellationError() }
            }
            await PlayerController.shared.play(
                url: result.streamUrl,
                title: song?.title,
                artist: song?.artistNamesDisplay,
                videoId: videoId,
                duration: song.map { TimeInterval($0.duration) },
                artists: song?.artists ?? [],
                thumbnailUrl: song?.thumbnailUrl,
                losslessLabel: Self.losslessLabel(result),
                qualityLabel: Self.qualityLabel(result),
                intentGeneration: intentGeneration,
                sourceMIMEType: result.mimeType,
                isAtmos: result.audioQuality.lowercased().contains("atmos"),
                addonRecoveryTicket: addonRecoveryTicket
            )
            try Task.checkCancellation()
            if let ticket = addonRecoveryTicket {
                guard await MainActor.run(body: { NowPlaying.shared.ownsAddonRecovery(ticket) }) else {
                    throw CancellationError()
                }
            }
            let externalSourceName = sourceName(for: result, videoId: videoId)
            if await isCurrentIntent(intentGeneration) {
                await MainActor.run {
                    guard !Task.isCancelled, NowPlaying.shared.playbackGeneration == intentGeneration else { return }
                    if let ticket = addonRecoveryTicket, !NowPlaying.shared.ownsAddonRecovery(ticket) { return }
                    NowPlaying.shared.currentSourceName = externalSourceName
                    NowPlaying.shared.currentResult = result
                }
            }
            scheduleUpgradePrefetch(videoId: videoId)
            return result
        }
        await MainActor.run { SponsorBlockIntegration.shared.warm(for: videoId) }

        // A prefetched lossless/high stream means the track can start right in
        // the better source instead of resolving YouTube first.
        if let cached = await cachedUpgrade(videoId: videoId) {
            let upgrade = cached.result
            // Prefetch already verified a fresh URL; skipping the extra Range
            // request removes the startup delay on cached lossless.
            var usable = cached.age < 90
            var verifyMs = 0
            if !usable {
                await pauseOutgoingTrack(for: videoId, intentGeneration: intentGeneration)
                let verifyStart = PlaybackPerf.now()
                usable = await Self.verifyStream(upgrade.streamUrl)
                verifyMs = PlaybackPerf.elapsedMs(since: verifyStart)
            }
            if usable {
                PlaybackPerf.step(
                    generation: intentGeneration,
                    "cachedUpgradeHit",
                    videoId: videoId,
                    stepMs: verifyMs,
                    detail: "client=\(upgrade.clientName) ageSec=\(Int(cached.age)) verified=\(cached.age >= 90)"
                )
                try await playNetworkResult(upgrade, videoId: videoId, intentGeneration: intentGeneration)
                scheduleUpgradePrefetch(videoId: videoId)
                return upgrade
            }
            upgradeResultCache[videoId] = nil
        }

        // Fast path: if YouTube's stream is already cached (and either no addon
        // cold probe is needed or mid-track upgrades can swap seamlessly later),
        // play immediately without pausing the outgoing track.
        let fastStartAllowed = addonPreference == nil
            || (SettingsStore.shared.upgradeDuringPlayback && allowsFastLossyStart)
        if fastStartAllowed, let cached = await StreamCache.shared.get(videoId: videoId, context: StreamCache.Context(audioQuality: SettingsStore.shared.effectiveAudioQuality, sessionScope: await InnerTubeClient.apolloShared.streamSessionSnapshot().scope)) {
            if let upgrade = await prefetchedUpgrade(videoId: videoId),
               Self.shouldPreferUpgrade(upgrade, over: cached) {
                await pauseOutgoingTrack(for: videoId, intentGeneration: intentGeneration)
                let verifyStart = PlaybackPerf.now()
                if await Self.verifyStream(upgrade.streamUrl) {
                    PlaybackPerf.step(
                        generation: intentGeneration,
                        "streamCacheUpgradeVerified",
                        videoId: videoId,
                        stepMs: PlaybackPerf.elapsedMs(since: verifyStart),
                        detail: "client=\(upgrade.clientName)"
                    )
                    try await playNetworkResult(upgrade, videoId: videoId, intentGeneration: intentGeneration)
                    scheduleUpgradePrefetch(videoId: videoId)
                    return upgrade
                }
                upgradeResultCache[videoId] = nil
            }
            if allowsFastLossyStart,
               prefers320FastStart,
               let warmedHigh = searchWarmLossyCache[videoId],
               PlaybackCachePolicy.isFresh(age: Date().timeIntervalSince(warmedHigh.at), ttl: upgradeTTL(for: warmedHigh.result)) {
                await pauseOutgoingTrack(for: videoId, intentGeneration: intentGeneration)
                PlaybackPerf.step(
                    generation: intentGeneration,
                    "warmLossyFastHit",
                    videoId: videoId,
                    detail: "client=\(warmedHigh.result.clientName) bitrate=\(warmedHigh.result.bitrate)"
                )
                let played = try await playNetworkResult(
                    warmedHigh.result, videoId: videoId, intentGeneration: intentGeneration
                )
                scheduleUpgradePrefetch(videoId: videoId)
                return played
            }
            PlaybackPerf.step(
                generation: intentGeneration,
                "streamCacheFastHit",
                videoId: videoId,
                detail: "client=\(cached.clientName) bitrate=\(cached.bitrate)"
            )
            let played = try await playNetworkResult(
                cached, videoId: videoId, intentGeneration: intentGeneration
            )
            scheduleUpgradePrefetch(videoId: videoId)
            return played
        }

        let pauseStart = PlaybackPerf.now()
        await pauseOutgoingTrack(for: videoId, intentGeneration: intentGeneration)
        PlaybackPerf.step(
            generation: intentGeneration,
            "pauseOutgoing",
            videoId: videoId,
            stepMs: PlaybackPerf.elapsedMs(since: pauseStart)
        )

        // Cold first play must honor the quality tier, not silently use a
        // YouTube music-video soundtrack because nothing was prefetched.
        // Explicitly requested video mode bypasses the music-source search.
        let selectedSong = await queueSong(for: videoId)
        let explicitlyVideo = selectedSong?.recordingPreference == .musicVideo
        let qualityMode = SettingsStore.shared.activeStreamingMode
        let probeFirst = MusicRecordingSelectionPolicy.shouldProbeSourcesBeforeYouTube(
            mode: qualityMode.rawValue,
            hasAddons: SettingsStore.shared.hasMusicAddons,
            prefers320: prefers320Lossy
        )
        if !explicitlyVideo, probeFirst, addonPreference != nil {
            let probeStart = PlaybackPerf.now()
            // Warm YouTube in parallel when fast-start + mid-track upgrade can
            // promote it later so a probe timeout never adds a second cold wait.
            var ytWarmTask: Task<Void, Never>?
            if allowsFastLossyStart, await StreamCache.shared.get(videoId: videoId, context: StreamCache.Context(audioQuality: SettingsStore.shared.effectiveAudioQuality, sessionScope: await InnerTubeClient.apolloShared.streamSessionSnapshot().scope)) == nil {
                ytWarmTask = Task { [self] in
                    _ = try? await self.resolve(videoId: videoId)
                }
            }
            let preferred: PlaybackResult?
            if qualityMode == .high {
                // With mid-track upgrades enabled, only wait briefly for a fast
                // JioSaavn/cached High hit so cold taps start immediately, while
                // the shared add-on task keeps resolving in the background.
                let budget: Double
                if SettingsStore.shared.upgradeDuringPlayback {
                    budget = 0.35
                } else {
                    let hasAddonAAC = await MainActor.run {
                        SettingsStore.shared.hasMusicAddons
                            && MusicAddonsStore.shared.availableAudioCapabilities.aac320
                    }
                    budget = hasAddonAAC ? 1.4 : 0.65
                }
                preferred = await resolveLossyBestWithinBudget(
                    videoId: videoId, seconds: budget, priority: .urgent
                )
            } else if SettingsStore.shared.upgradeDuringPlayback,
                      qualityMode == .auto || qualityMode == .lossless {
                preferred = await resolveFastStartCandidate(videoId: videoId)
            } else {
                let waitSeconds = qualityMode.prefersLossless ? 10.0 : 4.0
                preferred = await resolvePreferredUpgrade(
                    videoId: videoId, interactive: true, budget: waitSeconds
                )
            }
            PlaybackPerf.step(
                generation: intentGeneration,
                "sourceFirstProbe",
                videoId: videoId,
                stepMs: PlaybackPerf.elapsedMs(since: probeStart),
                detail: "tier=\(qualityMode.rawValue) hit=\(preferred?.clientName ?? "none")"
            )
            guard await isCurrentIntent(intentGeneration) else {
                ytWarmTask?.cancel()
                throw CancellationError()
            }
            if let preferred {
                ytWarmTask?.cancel()
                Log.player.info(
                    "SOURCE_FIRST accepted videoId=\(videoId) tier=\(qualityMode.rawValue) provider=\(preferred.clientName) quality=\(preferred.audioQuality)"
                )
                if Self.isLosslessResult(preferred)
                    || preferred.audioQuality.lowercased().contains("atmos")
                    || qualityMode == .high {
                    cacheUpgradeResult(preferred, for: videoId)
                }
                let played = try await playNetworkResult(
                    preferred, videoId: videoId, intentGeneration: intentGeneration
                )
                scheduleUpgradePrefetch(videoId: videoId)
                return played
            }
            _ = await withTaskCancellationHandler {
                await ytWarmTask?.value
            } onCancel: { [ytWarmTask] in
                ytWarmTask?.cancel()
            }
            guard await isCurrentIntent(intentGeneration) else { throw CancellationError() }
            Log.player.info(
                "SOURCE_FIRST unavailable videoId=\(videoId) tier=\(qualityMode.rawValue) tryingVerifiedYouTubeATV"
            )
        }

        // No addon preference: Auto/High still search the verified 320 pool
        // (JioSaavn / AAC 320) before YouTube, warming YouTube in parallel so
        // a JioSaavn miss doesn't pay a second full cold lookup afterwards.
        if addonPreference == nil, prefers320Lossy,
           await StreamCache.shared.get(videoId: videoId, context: StreamCache.Context(audioQuality: SettingsStore.shared.effectiveAudioQuality, sessionScope: await InnerTubeClient.apolloShared.streamSessionSnapshot().scope)) == nil {
            let raceStart = PlaybackPerf.now()
            let warmTask = Task { [self] in
                _ = try? await self.resolve(videoId: videoId)
            }
            if let lossy = await resolveLossyBestWithinBudget(videoId: videoId, seconds: 0.65, priority: .urgent) {
                warmTask.cancel()
                PlaybackPerf.step(
                    generation: intentGeneration,
                    "lossyRaceWin",
                    videoId: videoId,
                    stepMs: PlaybackPerf.elapsedMs(since: raceStart),
                    detail: "client=\(lossy.clientName) bitrate=\(lossy.bitrate)"
                )
                guard await isCurrentIntent(intentGeneration) else { throw CancellationError() }
                cacheUpgradeResult(lossy, for: videoId)
                try await playNetworkResult(lossy, videoId: videoId, intentGeneration: intentGeneration)
                scheduleUpgradePrefetch(videoId: videoId)
                return lossy
            }
            let raceMs = PlaybackPerf.elapsedMs(since: raceStart)
            guard await isCurrentIntent(intentGeneration) else {
                warmTask.cancel()
                throw CancellationError()
            }
            let warmWaitStart = PlaybackPerf.now()
            _ = await withTaskCancellationHandler {
                await warmTask.value
            } onCancel: {
                warmTask.cancel()
            }
            guard await isCurrentIntent(intentGeneration) else { throw CancellationError() }
            PlaybackPerf.step(
                generation: intentGeneration,
                "lossyMissAndWarmWait",
                videoId: videoId,
                stepMs: raceMs + PlaybackPerf.elapsedMs(since: warmWaitStart),
                detail: "raceMs=\(raceMs) extraWarmMs=\(PlaybackPerf.elapsedMs(since: warmWaitStart))"
            )
        }

        if let cached = await StreamCache.shared.get(videoId: videoId, context: StreamCache.Context(audioQuality: SettingsStore.shared.effectiveAudioQuality, sessionScope: await InnerTubeClient.apolloShared.streamSessionSnapshot().scope)) {
            // A prefetched upgrade can still be better than the cached stream.
            if let upgrade = await prefetchedUpgrade(videoId: videoId),
               Self.shouldPreferUpgrade(upgrade, over: cached) {
                if await Self.verifyStream(upgrade.streamUrl) {
                    try await playNetworkResult(upgrade, videoId: videoId, intentGeneration: intentGeneration)
                    scheduleUpgradePrefetch(videoId: videoId)
                    return upgrade
                }
                upgradeResultCache[videoId] = nil
            }
            // Cache can hold the video's transport response; still apply
            // album-audio verification when the selected row is a song.
            PlaybackPerf.step(
                generation: intentGeneration,
                "streamCacheHitPostWarm",
                videoId: videoId,
                detail: "client=\(cached.clientName) bitrate=\(cached.bitrate)"
            )
            let played = try await playNetworkResult(
                cached, videoId: videoId, intentGeneration: intentGeneration
            )
            scheduleUpgradePrefetch(videoId: videoId)
            return played
        }

        let audioQuality = SettingsStore.shared.effectiveAudioQuality
        let scope = await InnerTubeClient.apolloShared.streamSessionSnapshot().scope
        let key = playKey(
            videoId: videoId,
            intentGeneration: intentGeneration
        ) + ":\(audioQuality):\(scope.clientID):\(scope.revision)"
        let result = try await sharedResolution(key: key) { manager in
            do {
                return try await manager.resolveAndPlayFromNetwork(
                    videoId: videoId,
                    intentGeneration: intentGeneration,
                    audioQuality: audioQuality,
                    scope: scope
                )
            } catch {
                guard !(error is CancellationError), await manager.isCurrentIntent(intentGeneration),
                      await InnerTubeClient.apolloShared.streamSessionSnapshot().scope == scope else { throw CancellationError() }
                // YouTube has no stream: JioSaavn/AAC can still cover it, even
                // in Standard/Low (only when YouTube failed).
                if manager.lossySourcesAllowed,
                   let lossy = await manager.resolveLossyBest(videoId: videoId) {
                    guard await manager.isCurrentIntent(intentGeneration),
                          await InnerTubeClient.apolloShared.streamSessionSnapshot().scope == scope else { throw CancellationError() }
                    manager.cacheUpgradeResult(lossy, for: videoId)
                    try await manager.playNetworkResult(lossy, videoId: videoId, intentGeneration: intentGeneration, expectedScope: scope)
                    manager.scheduleUpgradePrefetch(videoId: videoId)
                    return lossy
                }
                throw error
            }
        }
        guard await isCurrentIntent(intentGeneration),
              await InnerTubeClient.apolloShared.streamSessionSnapshot().scope == scope else { throw CancellationError() }
        try Task.checkCancellation()
        return result
    }

    /// Runs the client fallback chain for playback. Only called once per
    /// videoId by `resolveAndPlay`, which owns the in-flight dedup entry.
    private func resolveAndPlayFromNetwork(
        videoId: String,
        intentGeneration: Int,
        audioQuality: AudioQuality,
        scope: StreamCache.SessionScope
    ) async throws -> PlaybackResult {
        guard await isCurrentIntent(intentGeneration),
              await InnerTubeClient.apolloShared.streamSessionSnapshot().scope == scope else { throw CancellationError() }
        let ytStart = PlaybackPerf.now()
        var request = StreamResolveRequest.playback(videoId: videoId)
        request.options.audioQuality = audioQuality
        let result = try await StreamFallback.resolveFirstValid(
            request,
            using: InnerTubeClient.apolloShared,
            providers: .apolloLive
        )
        guard await isCurrentIntent(intentGeneration),
              await InnerTubeClient.apolloShared.streamSessionSnapshot().scope == scope else { throw CancellationError() }
        PlaybackPerf.step(
            generation: intentGeneration,
            "youtubeStreamFallback",
            videoId: videoId,
            stepMs: PlaybackPerf.elapsedMs(since: ytStart),
            detail: "client=\(result.clientName) itag=\(result.itag) bitrate=\(result.bitrate)"
        )
        // If a better source was prefetched, use whichever is higher quality.
        // Lossless always wins; otherwise compare bitrate. The prefetched
        // result is local, so this comparison adds no wait.
        if let upgrade = await prefetchedUpgrade(videoId: videoId),
           Self.shouldPreferUpgrade(upgrade, over: result) {
            if await Self.verifyStream(upgrade.streamUrl) {
                try await playNetworkResult(upgrade, videoId: videoId, intentGeneration: intentGeneration, expectedScope: scope)
                scheduleUpgradePrefetch(videoId: videoId)
                return upgrade
            }
            // Dead cached URL (origin rotated/expired): drop it, use YouTube.
            upgradeResultCache[videoId] = nil
        }
        let played = try await playNetworkResult(
            result, videoId: videoId, intentGeneration: intentGeneration, expectedScope: scope
        )
        // Warm this track (for replays) and the next two while it plays. Off
        // the play path: never delays audio.
        scheduleUpgradePrefetch(videoId: videoId)
        return played
    }

    private func addonName(for key: String) async -> String? {
        await MainActor.run { MusicAddonsStore.shared.installation(key: key)?.manifest.name }
    }

    private func sourceName(for result: PlaybackResult, videoId: String) -> String {
        // Only credit the add-on when the stream that is actually playing came
        // from it; a cached prefetch name must not mislabel a YouTube stream.
        if result.clientName.lowercased() == "addon",
           let addon = resolvedSourceNames[videoId] {
            return addon
        }
        switch result.clientName.lowercased() {
        case "local": return "Downloaded"
        case "jiosaavn": return "JioSaavn"
        case "qobuz": return "Qobuz"
        case "audius": return "Audius"
        case "addon": return "Add-on"
        default: return "YouTube"
        }
    }

    /// When an old/ambiguous song entry resolves to a YouTube music VIDEO,
    /// look for an independently typed ATV album audio track. A video's
    /// audio-bearing stream is still the video's mix; codec selection alone
    /// cannot turn it into the album master.
    private func albumAudioVersion(
        of result: PlaybackResult,
        for videoId: String,
        song: SongItem?,
        intentGeneration: Int
    ) async -> PlaybackResult {
        guard MusicPlaybackIdentity.isYouTube(videoId),
              result.videoId == videoId,
              let song,
              song.contentKind != .episode,
              song.contentKind != .podcast,
              !["addon", "jiosaavn", "qobuz", "audius", "local"].contains(
                  result.clientName.lowercased()
              ),
              MusicRecordingSelectionPolicy.shouldFindAlbumAudio(
                  selectedVideo: song.recordingPreference == .musicVideo,
                  rowType: song.musicVideoType,
                  sourceType: result.musicVideoType,
                  rowIsVideo: song.isVideo == true,
                  albumKnown: !(song.album ?? "").isEmpty || song.albumId != nil,
                  expectedDuration: song.duration,
                  resolvedDuration: result.duration ?? 0
              ),
              let artist = song.artists.first?.name,
              !artist.isEmpty
        else { return result }

        let candidateID: String?
        if let cached = albumAudioMatchCache[videoId],
           PlaybackCachePolicy.isFresh(age: Date().timeIntervalSince(cached.at), ttl: cached.videoId == nil ? 600 : 3_600) {
            candidateID = cached.videoId
            if candidateID == nil {
                Log.player.info("MUSIC_MATCH negativeCacheHit selected=\(videoId)")
            }
        } else {
            let query = "\(artist) \(song.title)"
            let found: String?
            do {
                let data = try await InnerTubeClient.apolloShared.search(
                    query: query, client: .webRemix
                )
                guard await isCurrentIntent(intentGeneration) else { return result }
                let parsed = SearchParser.parseSearchResults(from: data.value)
                let creditAudit = SearchParser.creditAuditSummary(from: data.value)
                Log.player.info("MUSIC_MATCH creditAudit \(creditAudit)")
                let candidates = parsed.flatMap(\.items).compactMap { item -> SongItem? in
                    if case .song(let song) = item { return song }
                    return nil
                }
                let wanted = MusicRecordingSelectionPolicy.WantedRecording(
                    title: song.title,
                    artist: artist,
                    album: song.album,
                    duration: song.duration,
                    originalWasVideo: song.isMusicVideo
                        || MusicRecordingSelectionPolicy.isVideoRecording(result.musicVideoType)
                )
                var rejectionCounts: [String: Int] = [:]
                let valid = candidates.filter { candidate in
                    guard candidate.videoId != videoId else {
                        rejectionCounts["sameID", default: 0] += 1
                        return false
                    }
                    if let reason = MusicRecordingSelectionPolicy.albumAudioRejection(
                        wanted: wanted,
                        candidate: .init(
                            title: candidate.title,
                            artists: candidate.artists.map(\.name),
                            album: candidate.album,
                            duration: candidate.duration,
                            type: candidate.musicVideoType
                        )
                    ) {
                        rejectionCounts[reason.rawValue, default: 0] += 1
                        return false
                    }
                    return true
                }
                let typedATVCount = candidates.filter {
                    MusicRecordingSelectionPolicy.isStudioAudio($0.musicVideoType)
                }.count
                let rejectionSummary = rejectionCounts.keys.sorted().map {
                    "\($0):\(rejectionCounts[$0, default: 0])"
                }.joined(separator: ",")
                // Bounded categories only: no queries, titles, URLs or tokens.
                Log.player.info(
                    "MUSIC_MATCH candidateAudit selected=\(videoId) parsed=\(candidates.count) "
                        + "typedATV=\(typedATVCount) verified=\(valid.count) rejected=[\(rejectionSummary)]"
                )
                // De-duplicate top-card and shelf copies of the same ATV.
                // If no album metadata survives and distinct ATV releases
                // match, refuse an arbitrary selection: one might be a
                // clean/radio edit or an alternate official recording.
                let unique = Array(
                    Dictionary(valid.map { ($0.videoId, $0) },
                               uniquingKeysWith: { first, _ in first }).values
                )
                let releaseKeys = Set(unique.map {
                    TextMatch.normalize($0.album ?? "")
                })
                let ambiguous = (song.album ?? "").isEmpty
                    && unique.count > 1
                    && releaseKeys.count > 1
                // Prefer the same release first, then the closest duration.
                let sorted = unique.sorted { lhs, rhs in
                    let lhsAlbum = song.album != nil
                        && lhs.album != nil
                        && TextMatch.albumsMatch(lhs.album ?? "", song.album ?? "")
                    let rhsAlbum = song.album != nil
                        && rhs.album != nil
                        && TextMatch.albumsMatch(rhs.album ?? "", song.album ?? "")
                    if lhsAlbum != rhsAlbum { return lhsAlbum }
                    return abs(lhs.duration - song.duration)
                        < abs(rhs.duration - song.duration)
                }
                if ambiguous {
                    Log.player.info(
                        "MUSIC_MATCH ambiguous ATV candidates videoId=\(videoId) count=\(unique.count)"
                    )
                }
                found = ambiguous ? nil : sorted.first?.videoId
            } catch {
                // Search is optional. Network errors must not block music.
                Log.player.info("MUSIC_MATCH lookupUnavailable selected=\(videoId) kind=searchError")
                return result
            }
            guard await isCurrentIntent(intentGeneration), !Task.isCancelled else { return result }
            let now = Date()
            albumAudioMatchCache = albumAudioMatchCache.filter { entry in
                let age = now.timeIntervalSince(entry.value.at)
                return PlaybackCachePolicy.isFresh(age: age, ttl: entry.value.videoId == nil ? 600 : 3_600)
            }
            if albumAudioMatchCache[videoId] == nil, albumAudioMatchCache.count >= 100,
               let oldest = albumAudioMatchCache.min(by: { $0.value.at < $1.value.at })?.key {
                albumAudioMatchCache.removeValue(forKey: oldest)
            }
            albumAudioMatchCache[videoId] = (found, now)
            candidateID = found
        }

        guard let candidateID, await isCurrentIntent(intentGeneration) else {
            let preference = String(describing: song.recordingPreference)
            let rowType = song.musicVideoType ?? "unknown"
            let streamType = result.musicVideoType ?? "unknown"
            let duration = result.duration ?? 0
            Log.player.info(
                "MUSIC_MATCH no verified ATV source for selected=\(videoId) preference=\(preference) rowType=\(rowType) streamType=\(streamType) duration=\(duration)"
            )
            return result
        }
        var request = StreamResolveRequest.playback(videoId: candidateID)
        request.options.audioQuality = SettingsStore.shared.effectiveAudioQuality
        guard let albumAudio = try? await StreamFallback.resolveFirstValid(
            request,
            using: InnerTubeClient.apolloShared,
            providers: .apolloLive
        ), albumAudio.videoId == candidateID,
           !MusicRecordingSelectionPolicy.isVideoRecording(albumAudio.musicVideoType),
           await isCurrentIntent(intentGeneration)
        else { return result }

        Log.player.notice(
            "MUSIC_MATCH album audio selected original=\(videoId) audio=\(candidateID)"
        )
        return albumAudio
    }

    @discardableResult
    private func playNetworkResult(
        _ result: PlaybackResult,
        videoId: String,
        intentGeneration: Int,
        expectedScope: StreamCache.SessionScope? = nil
    ) async throws -> PlaybackResult {
        try Task.checkCancellation()
        let snapshot: (isCurrent: Bool, song: SongItem?) = await MainActor.run {
            let np = NowPlaying.shared
            guard !Task.isCancelled, np.playbackGeneration == intentGeneration else {
                return (false, nil)
            }
            if np.queueSongs.indices.contains(np.queueIndex), np.queueSongs[np.queueIndex].videoId == videoId {
                return (true, np.queueSongs[np.queueIndex])
            }
            return (true, np.queueSongs.first { $0.videoId == videoId })
        }
        guard snapshot.isCurrent else {
            Log.player.info(
                "PLAY_INTENT drop result gen=\(intentGeneration) videoId=\(videoId)"
            )
            throw CancellationError()
        }
        let queueSong = snapshot.song
        let matchStart = PlaybackPerf.now()
        let audioResult = await albumAudioVersion(
            of: result,
            for: videoId,
            song: queueSong,
            intentGeneration: intentGeneration
        )
        let matchMs = PlaybackPerf.elapsedMs(since: matchStart)
        if matchMs > 5 || audioResult.videoId != result.videoId {
            PlaybackPerf.step(
                generation: intentGeneration,
                "albumAudioVersion",
                videoId: videoId,
                stepMs: matchMs,
                detail: "substituted=\(audioResult.videoId != result.videoId) resolvedId=\(audioResult.videoId)"
            )
            guard await isCurrentIntent(intentGeneration) else { throw CancellationError() }
        }
        // A stream carrying audio may still be the soundtrack of an OMV/UGC.
        // Never disguise it as an album song unless video was requested.
        let externalSource = ["addon", "jiosaavn", "qobuz", "audius", "local"]
            .contains(audioResult.clientName.lowercased())
        let wrongVideoSource = !externalSource
            && audioResult.videoId == videoId
            && MusicRecordingSelectionPolicy.forbidsVideoSoundtrack(
                selectedVideo: queueSong?.recordingPreference == .musicVideo,
                rowType: queueSong?.musicVideoType,
                sourceType: audioResult.musicVideoType,
                rowIsVideo: queueSong?.isVideo == true
            )
        if wrongVideoSource {
            Log.player.error(
                "MUSIC_MATCH rejected video soundtrack as song selected=\(videoId) source=\(audioResult.clientName)"
            )
            throw MusicCatalogError.unavailableTrack
        }
        let queueArtistName = queueSong.map { artistDisplayString(from: $0.artists) } ?? ""
        let fallbackAuthor = result.author?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let artistName = !queueArtistName.isEmpty ? queueArtistName : fallbackAuthor
        let queueTitle = queueSong?.title.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let usableQueueTitle = (!queueTitle.isEmpty && queueTitle != videoId && queueTitle != "Unknown")
            ? queueSong?.title : nil
        let resultTitle = result.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let usableResultTitle = (!resultTitle.isEmpty && resultTitle != videoId)
            ? result.title : nil
        let rawTitle = usableQueueTitle ?? usableResultTitle ?? queueSong?.title ?? result.title ?? ""
        let canonical = DeezerPlaybackBoundary.trackID(videoId) != nil
        let localCheck: (url: URL?, required: Bool)
        if canonical {
            localCheck = await canonicalM4AURLIfRequired(for:videoId,result:audioResult,generation:intentGeneration)
        }
        else {
            localCheck = await localM4AURLIfRequired(for: videoId, result: audioResult,
                timeoutSeconds: 5.0, generation: intentGeneration)
        }
        let prebufferedURL = localCheck.url
        let needsLocalM4A = localCheck.required
        if prebufferedURL == nil, needsLocalM4A {
            guard await isCurrentIntent(intentGeneration) else {
                throw CancellationError()
            }
        }
        var proxyInfo: (url: URL, warmedChunk0: Bool)?
        if !canonical, prebufferedURL == nil,
           let remoteURL = URL(string: audioResult.streamUrl),
           LocalAudioProxy.shouldProxyChunks(mimeType: audioResult.mimeType, remoteURL: remoteURL) {
            proxyInfo = await LocalAudioProxy.shared.playbackURL(
                for: videoId,
                sourceURL: audioResult.streamUrl,
                mimeType: audioResult.mimeType
            )
        }
        guard await isCurrentIntent(intentGeneration) else { throw CancellationError() }
        if let expectedScope {
            guard await InnerTubeClient.apolloShared.streamSessionSnapshot().scope == expectedScope else { throw CancellationError() }
        }
        guard await isCurrentAddonResult(audioResult) else { throw CancellationError() }
        try Task.checkCancellation()
        let playbackURL = prebufferedURL?.absoluteString
            ?? proxyInfo?.url.absoluteString
            ?? audioResult.streamUrl
        // An extensionless source that requires staging must not be sent
        // to a different decoder when staging fails.
        if prebufferedURL == nil, needsLocalM4A, proxyInfo == nil {
            throw MusicCatalogError.unavailableTrack
        }
        PlaybackPerf.step(
            generation: intentGeneration,
            "dispatchToPlayerController",
            videoId: videoId,
            detail: "client=\(audioResult.clientName) quality=\(Self.qualityLabel(audioResult) ?? audioResult.audioQuality) prebuffered=\(prebufferedURL != nil) proxy=\(proxyInfo?.warmedChunk0 == true ? "warm" : (proxyInfo != nil ? "cold" : "off"))"
        )
        await PlayerController.shared.play(
            url: playbackURL,
            title: cleanedTitle(rawTitle, artist: artistName),
            artist: artistName,
            videoId: videoId,
            duration: audioResult.duration.flatMap {
                $0 > 0 ? TimeInterval($0) : nil
            } ?? queueSong.flatMap { $0.duration > 0
                ? TimeInterval($0.duration) : nil
            },
            artists: queueSong?.artists ?? [],
            loudnessDb: audioResult.loudnessDb,
            thumbnailUrl: queueSong?.thumbnailUrl,
            losslessLabel: Self.losslessLabel(audioResult),
            qualityLabel: Self.qualityLabel(audioResult),
            intentGeneration: intentGeneration,
            sourceMIMEType: audioResult.mimeType,
            isAtmos: audioResult.audioQuality.lowercased().contains("atmos"),
            bypassSponsorBlock: canonical || externalSource
                || !SponsorBlockSkipPolicy.allowsSource(clientName: audioResult.clientName)
                || audioResult.videoId != videoId
                || queueSong?.contentKind == .episode
                || queueSong?.contentKind == .podcast,
            expectedScope: expectedScope,
            canonicalSourceURL: canonical && prebufferedURL != nil ? audioResult.streamUrl : nil
        )
        if let expectedScope {
            guard await InnerTubeClient.apolloShared.streamSessionSnapshot().scope == expectedScope else { throw CancellationError() }
        }
        guard await isCurrentIntent(intentGeneration) else { throw CancellationError() }
        let sourceName = sourceName(for: audioResult, videoId: videoId)
        await MainActor.run {
            let np = NowPlaying.shared
            guard !Task.isCancelled, np.playbackGeneration == intentGeneration else { return }
            np.currentSourceName = sourceName
            np.currentResult = audioResult
        }
        if !canonical { scheduleGaplessPrepare(after: videoId) }
        await MainActor.run {
            guard NowPlaying.shared.playbackGeneration == intentGeneration else { return }
            NowPlaying.shared.updateVideoAvailability(musicVideoType: result.musicVideoType ?? queueSong?.musicVideoType)
        }
        return audioResult
    }

    /// Lightly warms top visible Search songs without hitting lossless add-on `/stream`
    /// endpoints (preserves TorBox/addon cache politeness while eliminating cold YouTube/JioSaavn delays on tap).
    func warmSearchCandidates(_ songs: [SongItem]) async {
        await warmCandidateList(songs, includeAddonAAC: false, warmAllStreams: false, maxStreamWarms: 3)
    }

    /// Warms up to 8 visible Home tracks and pre-warms 320 kbps sources
    /// (plus local `.m4a` pre-buffers)
    /// when High mode is active so first cold Home taps start directly in High.
    func warmHomeCandidates(_ songs: [SongItem]) async {
        let mode = SettingsStore.shared.activeStreamingMode
        let warmAddonAAC = mode == .high && lossySourcesAllowed
        let warmFastStart = mode != .off && (warmAddonAAC || (allowsFastLossyStart && SettingsStore.shared.upgradeDuringPlayback))
        await warmCandidateList(songs, includeAddonAAC: warmAddonAAC, warmAllStreams: warmFastStart, maxStreamWarms: 8)
    }

    private func warmCandidateList(
        _ songs: [SongItem],
        includeAddonAAC: Bool,
        warmAllStreams: Bool,
        maxStreamWarms: Int
    ) async {
        let topSongs = Array(songs.prefix(8))
        guard !topSongs.isEmpty else { return }

        let headSongs = Array(topSongs.prefix(4))
        let tailSongs = Array(topSongs.dropFirst(4))

        // Always warm #1-#4 first so top visible cards never wait behind #5-#8;
        // #5-#8 are warmed only when full stream warming is enabled.
        let tailTask = Task<[(String, PlaybackResult)?], Never> { [self] in
            guard !tailSongs.isEmpty else { return [] }
            guard warmAllStreams else { return [] }
            return await self.warmStreamSlice(tailSongs, includeAddonAAC: includeAddonAAC)
        }

        let headResults = await warmStreamSlice(headSongs, includeAddonAAC: includeAddonAAC)
        let tailResults = await tailTask.value

        let orderedTargets = (headResults + tailResults).compactMap { $0 }
        for target in orderedTargets.prefix(maxStreamWarms) {
            guard !Task.isCancelled else { break }
            await StreamPrebuffer.shared.warmAndWait(videoId: target.0, result: target.1)
        }
    }

    private func warmStreamSlice(
        _ songs: [SongItem],
        includeAddonAAC: Bool
    ) async -> [(String, PlaybackResult)?] {
        var results = Array<(String, PlaybackResult)?>(repeating: nil, count: songs.count)
        let allowLossyWarm = allowsFastLossyStart
        await withTaskGroup(of: (Int, (String, PlaybackResult)?).self) { group in
            for (index, song) in songs.enumerated() {
                group.addTask {
                    guard !Task.isCancelled, allowLossyWarm else { return (index,nil) }
                    if DeezerPlaybackBoundary.trackID(song.videoId) != nil {
                        // Visible Home/Search rows are not queued playback.
                        // Warm only Jio when allowed; do not run the entire
                        // FLAC/AAC/Tube chain or ask addons to prepare audio.
                        _ = await self.warmSearchJioSaavn(for:song,videoId:song.videoId)
                        return (index,nil)
                    }
                    guard !DeezerPlaybackBoundary.blocksLegacyPlayback(playbackID:song.videoId,catalogueID:song.catalogID) else { return (index,nil) }
                    let resolved = song
                    guard let lossy = await self.warmHeadStreams(
                        for: resolved,
                        includeAddonAAC: includeAddonAAC
                    ) else { return (index, nil) }
                    await StreamPrebuffer.shared.warmBackground(videoId: resolved.videoId, result: lossy)
                    return (index, (resolved.videoId, lossy))
                }
            }
            for await (index, entry) in group where index < results.count {
                results[index] = entry
            }
        }
        return results
    }

    // Stream warming accepts only existing carrier rows.

    private func warmHeadStreams(
        for song: SongItem,
        includeAddonAAC: Bool
    ) async -> PlaybackResult? {
        guard !Task.isCancelled else { return nil }
        guard !DeezerPlaybackBoundary.blocksLegacyPlayback(playbackID: song.videoId, catalogueID: song.catalogID) else { return nil }
        let id = song.videoId
        guard !MusicPlaybackIdentity.isExternal(id) else { return nil }
        if let cached = await cachedUpgrade(videoId: id), cached.age < 90 {
            return cached.result
        }
        async let _: () = warmSearchYouTube(for: song, videoId: id)
        if includeAddonAAC {
            return await resolveLossyBest(videoId: id, song: song, priority: .background)
        }
        return await warmSearchJioSaavn(for: song, videoId: id)
    }

    private func warmSearchJioSaavn(for song: SongItem, videoId: String) async -> PlaybackResult? {
        guard prefers320FastStart else { return nil }
        return await resolveJioSaavnFallback(videoId: videoId, song: song, backgroundWarm: true)
    }

    private func warmSearchYouTube(for song: SongItem, videoId: String) async {
        guard await StreamCache.shared.get(videoId: videoId, context: StreamCache.Context(audioQuality: SettingsStore.shared.effectiveAudioQuality, sessionScope: await InnerTubeClient.apolloShared.streamSessionSnapshot().scope)) == nil else { return }
        _ = try? await resolve(videoId: videoId, song: song)
    }

    /// Pre-buffers a resolved upcoming track into local temp cache when
    /// higher-tier upgrades aren't active (Standard / Low mode).
    func warmPrebufferIfPrimary(videoId: String, result: PlaybackResult) async {
        guard DeezerPlaybackBoundary.trackID(videoId) == nil,
              addonPreference == nil && !prefers320Lossy,
              upgradeResultCache[videoId] == nil else { return }
        await StreamPrebuffer.shared.warm(videoId: videoId, result: result)
    }

    /// Each caller owns its own continuation. Only the last cancellation
    /// cancels the underlying worker. Tokens fence late worker completions.
    private func sharedResolution(
        key: String,
        timeout: Duration? = nil,
        promoteExisting: Bool = false,
        onPromotion: (@Sendable () -> Void)? = nil,
        operation: @escaping @Sendable (isolated PlaybackManager) async throws -> PlaybackResult
    ) async throws -> PlaybackResult {
        try await resolutionRegistry.resolve(key: key, timeout: timeout,
                                             promoteExisting: promoteExisting, onPromotion: onPromotion) { [self] in
            try await operation(self)
        }
    }

    func expireCatalogueResolutionDeadlines() async {
        await resolutionRegistry.expireDue()
        await canonicalJioRegistry.expireDue()
        await catalogueEvidenceRegistry.expireDue()
        await catalogueSecondaryEvidenceRegistry.expireDue()
    }

    /// Queue song for resolve-time metadata (artists, artwork, video type).
    /// One MainActor hop instead of one per field, so the snapshot is
    /// consistent even if the queue changes mid-resolve.
    /// Strips a leading/trailing "Artist - " that YouTube titles often carry so
    /// the player shows just the song name.
    private func cleanedTitle(_ title: String, artist: String) -> String {
        var text = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return text }
        let lower = text.lowercased()
        let suffix = " - \(name)".lowercased()
        let prefix = "\(name) - ".lowercased()
        if lower.hasSuffix(suffix) {
            text = String(text.dropLast(suffix.count))
        } else if lower.hasPrefix(prefix) {
            text = String(text.dropFirst(prefix.count))
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func queueSong(for videoId: String) async -> SongItem? {
        await MainActor.run {
            NowPlaying.shared.queueSongs.first { $0.videoId == videoId }
        }
    }

    /// Combines the queue entry with any verified catalogue metadata resolved
    /// during playback so Home/history tracks missing album or artist fields
    /// search add-ons with the same clean metadata as Search tracks.
    private func enrichedLookupSong(
        for videoId: String,
        provided: SongItem? = nil
    ) async -> SongItem? {
        let base = if let provided { provided } else { await queueSong(for: videoId) }
        guard var song = base else { return nil }
        let snapshot = await MainActor.run { NowPlaying.shared.metadataSnapshot(for: videoId) }
        if let snapshot {
            let curTitle = song.title.trimmingCharacters(in: .whitespacesAndNewlines)
            if (curTitle.isEmpty || curTitle == videoId || curTitle == "Unknown"),
               !snapshot.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               snapshot.title != videoId {
                song.title = snapshot.title
            }
            if song.artists.isEmpty, !snapshot.artist.isEmpty {
                song.artists = [YTArtist(name: snapshot.artist)]
            }
            if (song.album ?? "").isEmpty, let album = snapshot.album, !album.isEmpty {
                song.album = album
            }
        }
        if provided == nil, DeezerPlaybackBoundary.trackID(videoId) != nil {
            return await enrichedCatalogueSelection(song)
        }
        return song
    }

    /// Missing Deezer detail is not permission to guess the recording. Only
    /// an exact, unique known-ISRC lookup may supplement sparse artist credits.
    /// The queue and its primary ID are never rewritten.
    private func corroborateSparseCatalogueSelection(
        _ selected: SongItem, allowNetwork: Bool,
        client: MusicBrainzClient = MusicBrainzClient()
    ) async -> SongItem {
        guard !Task.isCancelled, selected.catalogID == selected.videoId,
              DeezerPlaybackBoundary.trackID(selected.videoId) != nil,
              selected.artists.count == 1, let primary = selected.artists.first,
              !TextMatch.normalize(primary.name).isEmpty,
              !TextMatch.normalize(selected.title).isEmpty,
              let code = selected.isrc?.uppercased(),
              code.range(of: #"^[A-Z]{2}[A-Z0-9]{3}[0-9]{7}$"#, options:.regularExpression) != nil,
              selected.duration > 0, selected.duration <= Int.max / 1000 else { return selected }
        let durationMS = selected.duration * 1000
        let title = selected.title
        let artist = primary.name
        let cached = await client.cachedExactRecording(isrc:code,title:title,artist:artist,durationMS:durationMS)
        let recording: MusicBrainzRecording?
        if let cached {
            recording = cached
        } else if allowNetwork, !Task.isCancelled {
            // No background fan-out, no fuzzy fallback, one bounded consumer.
            // The existing MusicBrainz client remains the request/rate-limit owner.
            let key = catalogueMetadataKey(selected)
            do {
                recording = try await catalogueSecondaryEvidenceRegistry.resolve(
                    key: selected.videoId + "|" + key, timeout: .seconds(2)
                ) {
                    try await client.recording(isrc:code,title:title,artist:artist,durationMS:durationMS)
                }
            } catch {
                return selected
            }
        } else {
            return selected
        }
        guard !Task.isCancelled, let recording,
              UUID(uuidString:recording.id) != nil,
              recording.isrcs.contains(code),
              TextMatch.normalize(recording.title) == TextMatch.normalize(title),
              let length = recording.lengthMS, length > 0,
              abs(Double(length) - Double(durationMS)) <= 3000,
              recording.creditedPerformers.count > 1,
              recording.creditedPerformers.count <= 16,
              let first = recording.creditedPerformers.first,
              TextMatch.normalize(first) == TextMatch.normalize(artist) else { return selected }
        var names = Set([TextMatch.normalize(artist)])
        var additions: [YTArtist] = []
        for name in recording.creditedPerformers.dropFirst() {
            let clean = name.trimmingCharacters(in:.whitespacesAndNewlines)
            let normalized = TextMatch.normalize(clean)
            guard !normalized.isEmpty else { return selected }
            if names.insert(normalized).inserted {
                // MusicBrainz names are atomic; don't pretend the MBID is a
                // Deezer artist ID, or split names such as A & B.
                additions.append(YTArtist(name:clean,id:nil))
            }
        }
        guard !additions.isEmpty else { return selected }
        var matchingCopy = selected
        matchingCopy.artists += additions
        Log.player.info("CATALOGUE_AUDIO secondaryCredits id=\(selected.videoId) credits=\(matchingCopy.artists.count)")
        return matchingCopy
    }

    /// Pure projection onto a matching-only copy. Never publishes or rewrites a queue row.
    private func projectCatalogueEvidence(_ selected: SongItem, evidence: DeezerRecordingEvidence) -> SongItem {
        guard selected.videoId == evidence.catalogueID, selected.catalogID == evidence.catalogueID,
              DeezerPlaybackBoundary.trackID(selected.videoId) != nil,
              !evidence.performers.isEmpty else { return selected }
        var song = selected
        song.title = evidence.matchingTitle
        song.artists = evidence.performers.map { YTArtist(name: $0.name, id: $0.id) }
        if let album = evidence.album {
            song.album = album.title
            song.albumId = album.id
        }
        if let duration = evidence.durationSeconds, duration > 0 { song.duration = duration }
        if let code = evidence.isrc { song.isrc = code }
        if let explicit = evidence.explicit {
            song.isExplicit = explicit
            song.explicitClassification = explicit
        }
        return song
    }

    /// Coalesce exact track detail for playback/queue/download only. The
    /// native catalogue remains the single cache and admission owner.
    private func enrichedCatalogueSelection(
        _ selected: SongItem,
        fallback: (@Sendable (SongItem) async -> SongItem)? = nil
    ) async -> SongItem {
        guard !Task.isCancelled, selected.catalogID == selected.videoId,
              let trackID = DeezerPlaybackBoundary.trackID(selected.videoId),
              let catalogue = DeezerNativeTransport.sharedCatalogue else { return selected }
        do {
            let evidence = try await catalogueEvidenceRegistry.resolve(key: selected.videoId, timeout: .seconds(4)) {
                let loader = DeezerRecordingEvidenceLoader(catalogue: catalogue)
                // A concurrent catalogue screen may briefly occupy both slots.
                // Wait only for local admission, never retry an HTTP failure.
                for delay in [100, 200, 400, 800] {
                    try Task.checkCancellation()
                    do { return try await loader.load(trackID: trackID) }
                    catch let error as DeezerSearchCacheError where error == .busy || error == .duplicateInFlight {
                        try await Task.sleep(for: .milliseconds(delay))
                    }
                }
                return try await loader.load(trackID: trackID)
            }
            try Task.checkCancellation()
            let song = projectCatalogueEvidence(selected, evidence: evidence)
            Log.player.info("CATALOGUE_AUDIO detail id=\(selected.videoId) credits=\(song.artists.count)")
            // A missing contributors field is unknown, not an authoritative
            // empty credit list. Only the same exact-ISRC fallback may help.
            if evidence.contributors == nil, song.artists.count == 1 {
                return await fallback?(song) ?? song
            }
            return song
        } catch {
            guard !Task.isCancelled else { return selected }
            Log.player.info("CATALOGUE_AUDIO detailUnavailable id=\(selected.videoId)")
            return await fallback?(selected) ?? selected
        }
    }

    /// Stable per-launch session id for PoToken minting.
    static let sessionId: String = UUID().uuidString
    /// Resolve a video without playing. Useful for previews / testing.
    func resolve(
        videoId: String,
        preferredFormat: Format? = nil,
        forDownload: Bool = false,
        downloadQuality: DownloadQuality? = nil,
        song: SongItem? = nil,
        cataloguePriority: EclipseStreamGate.Priority = .urgent
    ) async throws -> PlaybackResult {
        switch DeezerPlaybackBoundary.route(playbackID:videoId,catalogueID:song?.catalogID) {
        case .catalogueTrack:
            guard let selected = await songForResolve(videoId, fallback:song),
                  selected.videoId == videoId, selected.catalogID == videoId else {
                throw MusicCatalogError.unavailableTrack
            }
            let verifiedSelection = await enrichedCatalogueSelection(selected) { [self] sparse in
                // Queue/gapless use cached evidence only; a foreground selection
                // may request exact MusicBrainz evidence after Deezer detail fails.
                await self.corroborateSparseCatalogueSelection(
                    sparse, allowNetwork: !forDownload && cataloguePriority == .urgent)
            }
            try Task.checkCancellation()
            return try await resolveCatalogueSong(verifiedSelection,forDownload:forDownload,downloadQuality:downloadQuality,priority:cataloguePriority)
        case .other:
            guard !DeezerPlaybackBoundary.reserves(song?.videoId) else { throw MusicCatalogError.unavailableTrack }
        default: throw MusicCatalogError.unavailableTrack
        }
        // Downloads/previews resolve through this entry point too. Without
        // this branch a podcast RSS enclosure was sent to the YouTube resolver.
        if MusicPlaybackIdentity.isPodcast(videoId) {
            return try await resolvePodcast(videoId: videoId, song: song)
        }
        if MusicPlaybackIdentity.isLegacyPencari(videoId) {
            return try await resolveLegacyPencari(videoId: videoId, song: song)
        }
        if MusicPlaybackIdentity.isExternal(videoId) {
            // Every external resolver returns a direct stream URL, so all of
            // them can also be saved for offline playback.
            if MusicPlaybackIdentity.isQobuz(videoId) {
                return try await resolveQobuz(videoId: videoId, song: song)
            }
            if MusicPlaybackIdentity.isJioSaavn(videoId) {
                return try await resolveJioSaavn(videoId: videoId, song: song)
            }
            if MusicPlaybackIdentity.isAddon(videoId) {
                return try await resolveAddon(videoId: videoId, song: song)
            }
            return try await resolveAudius(videoId: videoId, song: song)
        }
        // Unknown qualified IDs are not video IDs.
        guard MusicPlaybackIdentity.isYouTube(videoId) else { throw MusicCatalogError.unavailableTrack }
        if !forDownload, preferredFormat == nil, let cached = await StreamCache.shared.get(videoId: videoId, context: StreamCache.Context(audioQuality: SettingsStore.shared.effectiveAudioQuality, sessionScope: await InnerTubeClient.apolloShared.streamSessionSnapshot().scope)) {
            return cached
        }

        var quality = downloadQuality ?? SettingsStore.shared.downloadQuality
        // `.lossless` is for provider downloads (handled before this point);
        // YouTube itself must still resolve a lossy format.
        if quality == .lossless { quality = .high }
        let requestedQuality = quality
        let audioQuality = SettingsStore.shared.effectiveAudioQuality
        let scope = await InnerTubeClient.apolloShared.streamSessionSnapshot().scope
        // Explicit Format objects can carry distinct signed URLs even for the
        // same itag. Do not coalesce them or put their credentials in keys.
        let key = resolutionKey(videoId: videoId, forDownload: forDownload)
            + ":\(requestedQuality.rawValue):\(audioQuality):\(scope.clientID):\(scope.revision)"
            + (preferredFormat == nil ? "" : ":explicit:\(UUID())")
        let sharedResult = try await sharedResolution(key: key) { manager in
            guard await InnerTubeClient.apolloShared.streamSessionSnapshot().scope == scope else {
                throw CancellationError()
            }
            let result = try await manager.resolveFromNetwork(videoId: videoId, preferredFormat: preferredFormat, forDownload: forDownload, downloadQuality: requestedQuality, audioQuality: audioQuality)
            guard await InnerTubeClient.apolloShared.streamSessionSnapshot().scope == scope else {
                throw CancellationError()
            }
            return result
        }
        try Task.checkCancellation()
        guard await InnerTubeClient.apolloShared.streamSessionSnapshot().scope == scope else {
            throw CancellationError()
        }
        try Task.checkCancellation()
        return sharedResult
    }

    private func promoteCatalogueLossless(videoId: String, priority: EclipseStreamGate.Priority) {
        if case .urgent = priority { inflightLosslessPriority[videoId]?.promote() }
    }

    private func cachedCatalogueWitness(_ song: SongItem) -> CatalogueRecordingWitness? {
        let key = song.videoId + "|" + catalogueMetadataKey(song)
        guard let entry = playbackWitnessCache[key],
              PlaybackCachePolicy.isFresh(age:Date().timeIntervalSince(entry.at),ttl:600) else {
            playbackWitnessCache[key] = nil
            return nil
        }
        return entry.witness
    }

    /// One exact, rate-gated MusicBrainz request after the ordinary peer race
    /// missed, followed by at most one independently verified new carrier.
    private func resolveCatalogueWitnessFallback(song: SongItem, audioQuality: AudioQuality,
        downloadQuality: DownloadQuality?, context: StreamCache.Context,
        recovery: CatalogueRecoveryContext.Attempt?, attempts: CatalogueProviderAttempts) async -> PlaybackResult? {
        guard !Task.isCancelled, let track = DeezerPlaybackBoundary.trackID(song.videoId),
              let code = TextMatch.cataloguePlaybackISRC(song.isrc) else { return nil }
        let witness: CatalogueRecordingWitness?
        if let cached = cachedCatalogueWitness(song) { witness = cached }
        else {
            let title = song.title, artists = song.artists.map(\.name), duration = song.duration
            let lookupWitness: @Sendable () async -> CatalogueRecordingWitness? = {
                try? await MusicBrainzClient().playbackWitness(trackID:String(track),title:title,artists:artists,duration:duration,isrc:code)
            }
            witness = await FirstAvailablePlaybackRace.value(timeout:.seconds(3),operations:[lookupWitness])
            guard !Task.isCancelled else { return nil }
            if let witness {
                let key = song.videoId + "|" + catalogueMetadataKey(song)
                if playbackWitnessCache[key] == nil, playbackWitnessCache.count >= 40,
                   let oldest = playbackWitnessCache.min(by:{$0.value.at < $1.value.at})?.key {
                    playbackWitnessCache[oldest] = nil
                }
                playbackWitnessCache[key] = (witness,Date())
                Log.player.info("CATALOGUE_AUDIO recordingWitness verified id=\(song.videoId)")
            }
        }
        guard let witness, let providerID = witness.youtubeID, await attempts.insert(providerID),
              !Task.isCancelled else { return nil }
        let quality = downloadQuality ?? SettingsStore.shared.downloadQuality
        // Explicit Sendable function type is required by the Xcode 26
        // compiler when transferring the closure from this actor.
        let resolveCarrier: @Sendable () async -> PlaybackResult? = { [self] in
            try? await self.resolveFromNetwork(videoId:providerID,preferredFormat:nil,forDownload:false,
                downloadQuality:quality,audioQuality:audioQuality,bypassCache:recovery != nil)
        }
        let raw = await FirstAvailablePlaybackRace.value(timeout:.seconds(5),operations:[resolveCarrier])
        guard !Task.isCancelled, let raw,
              let bound = DeezerCarrierHandoff.bindWitnessYouTube(raw,selected:song,witness:witness),
              recovery?.rejects(bound.streamUrl) != true else {
            Log.player.info("CATALOGUE_AUDIO recordingWitness carrierRejected id=\(song.videoId)")
            return nil
        }
        await StreamCache.shared.set(videoId:song.videoId,result:bound,context:context)
        Log.player.info("CATALOGUE_AUDIO recordingWitness carrierVerified id=\(song.videoId)")
        return bound
    }

    // Keep recording evidence in the key: a sparse Home row must not reuse a
    // fallback verified against different credits or a different version.
    private func catalogueMetadataKey(_ song: SongItem) -> String {
        let fields = [song.title, song.album ?? "", String(song.duration), song.isrc ?? "", String(song.isExplicit)]
            + song.artists.map(\.name)
        return fields.map { "\($0.utf8.count):\($0)" }.joined(separator: "|")
    }

    private func cachedCatalogueFallback(key: String, videoId: String) -> PlaybackResult? {
        guard let cached = catalogueFallbackCache[key], cached.result.videoId == videoId,
              PlaybackCachePolicy.isFresh(age: Date().timeIntervalSince(cached.at), ttl: min(90, cached.result.expiresInSeconds > 0 ? max(0, Double(cached.result.expiresInSeconds) - 5) : upgradeTTL(for: cached.result))),
              DeezerCarrierHandoff.audioURL(cached.result) != nil else {
            catalogueFallbackCache.removeValue(forKey: key)
            return nil
        }
        return cached.result
    }

    private func cacheCatalogueFallback(_ result: PlaybackResult, key: String) {
        if catalogueFallbackCache[key] == nil, catalogueFallbackCache.count >= 100,
           let oldest = recentCatalogue.evictionKey(in: catalogueFallbackCache, id: { $0.result.videoId }, date: { $0.at }) {
            catalogueFallbackCache.removeValue(forKey: oldest)
        }
        catalogueFallbackCache[key] = (result, Date())
    }

    private func resolveCatalogueSong(_ song: SongItem, forDownload: Bool,
                                      downloadQuality: DownloadQuality?,
                                      priority: EclipseStreamGate.Priority = .urgent) async throws -> PlaybackResult {
        try Task.checkCancellation()
        let recovery = forDownload ? nil : CatalogueRecoveryContext.attempt(for: song.videoId)
        let mode = SettingsStore.shared.activeStreamingMode
        let hiRes = SettingsStore.shared.activeStreamingPreferHiRes
        let allowsLossless = SettingsStore.shared.activeStreamingAllowsLossless
        let atmos = SettingsStore.shared.preferAtmos
        let audioQuality = SettingsStore.shared.effectiveAudioQuality
        let scope = await InnerTubeClient.apolloShared.streamSessionSnapshot().scope
        let revision = await MainActor.run { MusicAddonsStore.shared.configurationRevision }
        let metadataKey = catalogueMetadataKey(song)
        let context = StreamCache.Context(audioQuality:audioQuality,sessionScope:scope,recordingEvidenceKey:metadataKey)
        let key = resolutionKey(videoId:song.videoId,forDownload:forDownload)
            + ":\(mode.rawValue):\(hiRes):\(allowsLossless):\(atmos):\(audioQuality):\(revision):\(scope.clientID):\(scope.revision)"
            + ":\((downloadQuality ?? SettingsStore.shared.downloadQuality).rawValue)"
            + ":metadata:" + metadataKey
        // A manual tap joining a queued FLAC lookup promotes the existing
        // gate waiter instead of spawning a duplicate provider operation.
        promoteCatalogueLossless(videoId:song.videoId, priority:priority)
        // Canonical High does not use sharedLossyTask. Its provider race must
        // carry the shared registry worker's own priority context, promoted by
        // an urgent join on the complete recording/configuration/recovery key.
        let lossyPriority = EclipseStreamGate.LookupPriority()
        let urgent = !forDownload && priority == .urgent
        if urgent { lossyPriority.promote() }
        let witness = forDownload ? nil : cachedCatalogueWitness(song)
        let attempts = CatalogueProviderAttempts()
        let result = try await CatalogueRecordingWitness.$current.withValue(witness) {
        try await sharedResolution(key:key + (recovery?.keySuffix ?? ""),
            timeout: forDownload ? nil : .seconds(45), promoteExisting:urgent,
            onPromotion:{ lossyPriority.promote() }) { manager in
            if !forDownload {
                if recovery == nil, let cached = await manager.cachedUpgrade(videoId:song.videoId,metadataKey:metadataKey)?.result,
                   cached.videoId == song.videoId,
                   (allowsLossless || !Self.isLosslessResult(cached)),
                   (hiRes || !Self.isHiResResult(cached)),
                   (!mode.prefersLossless || Self.isLosslessResult(cached) || (atmos && cached.audioQuality.contains("atmos"))),
                   DeezerCarrierHandoff.audioURL(cached) != nil {
                    Log.player.info("CATALOGUE_AUDIO upgradeCache hit")
                    return cached
                }
                if recovery == nil, mode.prefersLossless, let fallback = manager.cachedCatalogueFallback(key:key, videoId:song.videoId) {
                    Log.player.info("CATALOGUE_AUDIO fallbackCache hit id=\(song.videoId)")
                    return fallback
                }
                if mode.prefersLossless, let preference = manager.addonPreference {
                    let task = await manager.sharedAddonLosslessTask(videoId:song.videoId,song:song,preference:preference,priority:priority)
                    if let lossless = await manager.awaitWithBudget(task,seconds:mode.prefersLossless ? 12 : 3),
                       (Self.isLosslessResult(lossless) || (atmos && lossless.audioQuality.contains("atmos"))),
                       DeezerCarrierHandoff.audioURL(lossless) != nil,
                       recovery?.rejects(lossless.streamUrl) != true {
                        return lossless
                    }
                    if recovery != nil { task.cancel() }
                }
                // Prefer the selected FLAC tier; a miss must not silence the
                // recording when a verified lower-quality source exists.
                try Task.checkCancellation()
                guard mode == SettingsStore.shared.activeStreamingMode,
                      hiRes == SettingsStore.shared.activeStreamingPreferHiRes,
                      allowsLossless == SettingsStore.shared.activeStreamingAllowsLossless,
                      atmos == SettingsStore.shared.preferAtmos,
                      audioQuality == SettingsStore.shared.effectiveAudioQuality else { throw CancellationError() }
                if mode.prefersLossless {
                    Log.player.info("CATALOGUE_AUDIO losslessMiss tryingHigh mode=\(mode.rawValue)")
                }
                if mode != .off {
                    // Jio/addon preserve their existing 20s race. ApolloTube
                    // starts alongside, not after its failure. For High (and
                    // FLAC fallback), retain lower-quality audio until the
                    // preferred tier misses; Auto accepts the first verified.
                    let high: @Sendable () async -> PlaybackResult? = {
                        let candidate = await CatalogueRecoveryContext.$current.withValue(recovery) {
                            await EclipseStreamGate.$lookupPriority.withValue(lossyPriority) {
                                await manager.resolveLossyBest(videoId:song.videoId,song:song,priority:priority,
                                    losslessFallbackMode:mode.prefersLossless ? mode : nil)
                            }
                        }
                        guard let candidate, !Task.isCancelled, candidate.videoId == song.videoId,
                              DeezerCarrierHandoff.audioURL(candidate) != nil,
                              recovery?.rejects(candidate.streamUrl) != true else { return nil }
                        return candidate
                    }
                    let youtube: @Sendable () async -> PlaybackResult? = {
                        try? await manager.resolveCatalogueYouTube(
                            song:song,mode:mode,audioQuality:audioQuality,forDownload:false,
                            downloadQuality:downloadQuality,context:context,recovery:recovery,attempts:attempts)
                    }
                    var operations = [high,youtube]
                    if mode == .auto, let preference = manager.addonPreference {
                        operations.append {
                            let task = await manager.sharedAddonLosslessTask(videoId:song.videoId,song:song,preference:preference,priority:priority)
                            guard let candidate = await manager.awaitWithBudget(task,seconds:12),
                                  !Task.isCancelled, candidate.videoId == song.videoId,
                                  (allowsLossless || !Self.isLosslessResult(candidate)),
                                  (hiRes || !Self.isHiResResult(candidate)),
                                  DeezerCarrierHandoff.audioURL(candidate) != nil,
                                  recovery?.rejects(candidate.streamUrl) != true else { return nil }
                            return candidate
                        }
                    }
                    let resolved = await FirstAvailablePlaybackRace.value(
                        timeout:.seconds(45),operations:operations,preferred:{ result in
                            mode == .auto || Self.qualityLabel(result) == "High"
                                || Self.isLosslessResult(result) || result.audioQuality.lowercased().contains("atmos")
                        })
                    try Task.checkCancellation()
                    guard mode == SettingsStore.shared.activeStreamingMode,
                          hiRes == SettingsStore.shared.activeStreamingPreferHiRes,
                      allowsLossless == SettingsStore.shared.activeStreamingAllowsLossless,
                          atmos == SettingsStore.shared.preferAtmos,
                          audioQuality == SettingsStore.shared.effectiveAudioQuality else { throw CancellationError() }
                    if let resolved, resolved.videoId == song.videoId,
                       DeezerCarrierHandoff.audioURL(resolved) != nil,
                       recovery?.rejects(resolved.streamUrl) != true {
                        Log.player.info("CATALOGUE_AUDIO audioRaceSource client=\(resolved.clientName) quality=\(resolved.audioQuality)")
                        return resolved
                    }
                    if urgent, let rescued = await manager.resolveCatalogueWitnessFallback(
                        song:song,audioQuality:audioQuality,downloadQuality:downloadQuality,
                        context:context,recovery:recovery,attempts:attempts) {
                        return rescued
                    }
                    Log.player.info("CATALOGUE_AUDIO providerMiss mode=\(mode.rawValue)")
                    // Both branches have already been attempted; never repeat
                    // the identical YouTube lookup as a serial fallback.
                    if mode.prefersLossless { throw DeezerPlaybackUnavailableError.noSourceForSelectedQuality }
                    throw MusicCatalogError.unavailableTrack
                }
            }
            if let youtube = try await manager.resolveCatalogueYouTube(
                song:song,mode:mode,audioQuality:audioQuality,forDownload:forDownload,
                downloadQuality:downloadQuality,context:context,recovery:recovery) {
                return youtube
            }
            if !forDownload && mode.prefersLossless {
                throw DeezerPlaybackUnavailableError.noSourceForSelectedQuality
            }
            throw MusicCatalogError.unavailableTrack
        }
        }
        try Task.checkCancellation()
        guard await InnerTubeClient.apolloShared.streamSessionSnapshot().scope == scope,
              await MainActor.run(body:{ MusicAddonsStore.shared.configurationRevision }) == revision,
              forDownload || (mode == SettingsStore.shared.activeStreamingMode &&
                hiRes == SettingsStore.shared.activeStreamingPreferHiRes &&
                allowsLossless == SettingsStore.shared.activeStreamingAllowsLossless &&
                atmos == SettingsStore.shared.preferAtmos &&
                audioQuality == SettingsStore.shared.effectiveAudioQuality) else { throw CancellationError() }
        guard result.videoId == song.videoId, DeezerCarrierHandoff.audioURL(result) != nil,
              forDownload || ((allowsLossless || !Self.isLosslessResult(result)) &&
                  (hiRes || !Self.isHiResResult(result))),
              recovery?.rejects(result.streamUrl) != true else {
            throw MusicCatalogError.unavailableTrack
        }
        if !forDownload, mode.prefersLossless,
           !Self.isLosslessResult(result), !(atmos && result.audioQuality.contains("atmos")) {
            // Do not renew the age of a cache hit: expired URLs must miss.
            if recovery != nil || catalogueFallbackCache[key] == nil {
                cacheCatalogueFallback(result, key:key)
            }
        }
        return result
    }

    /// The same verified YouTube audio-only lookup for Off, downloads and the
    /// parallel canonical audio race. A cached hit does not renew its age.
    private func resolveCatalogueYouTube(
        song: SongItem, mode: MusicQualityMode, audioQuality: AudioQuality,
        forDownload: Bool, downloadQuality: DownloadQuality?,
        context: StreamCache.Context, recovery: CatalogueRecoveryContext.Attempt?,
        attempts: CatalogueProviderAttempts? = nil
    ) async throws -> PlaybackResult? {
        try Task.checkCancellation()
        if !forDownload, recovery == nil,
           let cached = await StreamCache.shared.get(videoId:song.videoId,context:context),
           cached.videoId == song.videoId, DeezerCarrierHandoff.audioURL(cached) != nil {
            Log.player.info("CATALOGUE_AUDIO youtubeCache hit")
            return cached
        }
        var attempted = Set<String>()
        for (queryIndex, query) in DeezerCarrierHandoff.searchQueries(for:song).enumerated() {
            // ytmusicapi's Songs filter (public metadata search), one optional
            // continuation and the existing mixed search as a compatibility fallback.
            var continuation: String?
            for (strategyIndex, strategy) in ["songs", "continuation", "mixed"].enumerated() {
                if strategyIndex == 1 && continuation == nil { continue }
#if PM01_CAPTURE
                let trace = PM01Capture.trace(song.videoId, .youtube, .search, queryIndex: queryIndex * 3 + strategyIndex)
#endif
                try Task.checkCancellation()
                guard attempted.count < 5 else { break }
                let response: TubeJSON
                do {
                    response = try await InnerTubeClient.apolloShared.search(
                        query: query, params: strategyIndex == 2 ? nil : "EgWKAQIIAWoMEA4QChADEAQQCRAF",
                        continuation: strategyIndex == 1 ? continuation : nil, client: .webRemix)
                } catch is CancellationError {
#if PM01_CAPTURE
                    PM01Capture.emit(trace, .outcome, .cancelled)
#endif
                    throw CancellationError()
                }
                catch {
#if PM01_CAPTURE
                    PM01Capture.emit(trace, .outcome, Task.isCancelled ? .cancelled : .requestFailed)
#endif
                    try Task.checkCancellation()
                    Log.player.info("CATALOGUE_AUDIO youtubeSearch id=\(song.videoId) strategy=\(strategy) requestFailed")
                    if case .some(.httpError(let status, _)) = error as? InnerTubeError, status == 429 { return nil }
                    continue
                }
                try Task.checkCancellation()
#if PM01_CAPTURE
                let page = PM01Capture.$current.withValue(trace) {
                    SearchParser.catalogueSearchPage(from: response.value)
                }
#else
                let page = SearchParser.catalogueSearchPage(from: response.value)
#endif
                if strategyIndex == 0 { continuation = page.continuation }
                let rows = page.sections.flatMap(\.items).compactMap { item -> SongItem? in
                    if case .song(let track) = item { return track }
                    return nil
                }
                let carriers = DeezerCarrierHandoff.candidates(for:song,rows:rows)
#if PM01_CAPTURE
                if let trace {
                    let observed = rows.prefix(24).enumerated().map { index, track in
                        let reason = DeezerCarrierHandoff.rejection(song, track)
                        return PM01Capture.Row(index, PM01Capture.song(track), reason: reason, eligible: reason == nil)
                    }
                    PM01Capture.emit(trace, .parsed, .returned, source: PM01Capture.song(song, source: true),
                                     rows: observed, totalRows: rows.count)
                }
#endif
                Log.player.info("CATALOGUE_AUDIO youtubeSearch id=\(song.videoId) rows=\(rows.count) verified=\(carriers.count) rejected=\(DeezerCarrierHandoff.rejectionSummary(for:song,rows:rows)) strategy=\(strategy)")
                for carrier in carriers where attempted.count < 5 && attempted.insert(carrier.videoId).inserted {
                    try Task.checkCancellation()
                    if let attempts, !(await attempts.insert(carrier.videoId)) { continue }
                    do {
                        // Preserve the existing YouTube-only audio quality selection.
                        // The race can retain a lower-quality verified result as fallback.
                        let carrierQuality: AudioQuality = !forDownload && mode.prefersLossless ? .auto : audioQuality
                        let resolved = try await resolveFromNetwork(videoId:carrier.videoId,
                            preferredFormat:nil,forDownload:forDownload,
                            downloadQuality:downloadQuality ?? SettingsStore.shared.downloadQuality,audioQuality:carrierQuality,bypassCache:recovery != nil)
                        if let bound = DeezerCarrierHandoff.bindYouTube(resolved,carrier:carrier,selected:song),
                           recovery?.rejects(bound.streamUrl) != true {
                            try Task.checkCancellation()
                            if !forDownload {
                                await StreamCache.shared.set(videoId:song.videoId,result:bound,context:context)
                            }
#if PM01_CAPTURE
                            if let trace { PM01Capture.emit(trace, .outcome, .bound, rows: [.init(0, PM01Capture.song(carrier))]) }
#endif
                            return bound
                        }
#if PM01_CAPTURE
                        if let trace { PM01Capture.emit(trace, .outcome, .rejected, rows: [.init(0, PM01Capture.song(carrier))]) }
#endif
                        let reason = DeezerCarrierHandoff.youtubeBindingRejection(resolved, carrier: carrier, selected: song) ?? "recoveryURL"
                        Log.player.info("CATALOGUE_AUDIO youtubeCarrier rejected reason=\(reason)")
                    } catch is CancellationError {
#if PM01_CAPTURE
                        if let trace { PM01Capture.emit(trace, .outcome, .cancelled, rows: [.init(0, PM01Capture.song(carrier))]) }
#endif
                        throw CancellationError()
                    }
                    catch {
#if PM01_CAPTURE
                        if let trace { PM01Capture.emit(trace, .outcome, Task.isCancelled ? .cancelled : .requestFailed, rows: [.init(0, PM01Capture.song(carrier))]) }
#endif
                        Log.player.info("CATALOGUE_AUDIO youtubeCarrier failed"); continue
                    }
                }
            }
        }
        Log.player.info("CATALOGUE_AUDIO youtubeNoVerifiedSource attempted=\(attempted.count)")
        return nil
    }

    private func resolveFromNetwork(videoId: String, preferredFormat: Format?, forDownload: Bool, downloadQuality: DownloadQuality, audioQuality: AudioQuality, bypassCache: Bool = false) async throws -> PlaybackResult {
        var request = forDownload ? StreamResolveRequest.download(videoId: videoId) : .playback(videoId: videoId)
        request.options.preferredFormat = preferredFormat
        request.options.audioQuality = audioQuality
        request.options.downloadQuality = downloadQuality
        if bypassCache {
            request.policy.useCache = false
            request.policy.expiredCacheFallback = false
        }
        return try await StreamFallback.resolveFirstValid(
            request,
            using: InnerTubeClient.apolloShared,
            providers: .apolloLive
        )
    }
}

// MARK: - One canonical recovery attempt (no persistent failure blacklist)
/// Bounded in-memory priority only; nothing is downloaded or persisted.
actor CatalogueProviderAttempts {
    private var ids = Set<String>()
    func insert(_ id: String) -> Bool { ids.insert(id).inserted }
}

struct RecentCataloguePlayback {
    private(set) var ids: [String] = []
    mutating func record(_ id: String) {
        ids.removeAll { $0 == id }
        ids.insert(id, at: 0)
        if ids.count > 10 { ids.removeLast(ids.count - 10) }
    }

    func evictionKey<Value>(in entries: [String: Value], id: (Value) -> String, date: (Value) -> Date) -> String? {
        entries.min { lhs, rhs in
            let leftRecent = ids.contains(id(lhs.value))
            let rightRecent = ids.contains(id(rhs.value))
            if leftRecent != rightRecent { return !leftRecent }
            return date(lhs.value) < date(rhs.value)
        }?.key
    }

    func canRevalidate(_ result: PlaybackResult, age: TimeInterval) -> Bool {
        ids.contains(result.videoId) && result.clientName == "jiosaavn"
            && result.expiresInSeconds == 0 && age >= 0 && age < 1800
            && Self.hasUsableExpiry(result.streamUrl)
    }

    static func hasUsableExpiry(_ raw: String, now: Date = Date()) -> Bool {
        // Only recognize explicit Unix expiry parameters, never infer a lifetime.
        let items = URLComponents(string: raw)?.queryItems ?? []
        for item in items where ["expire", "expires"].contains(item.name.lowercased()) {
            if let value = item.value, let epoch = Double(value), epoch >= 1_000_000_000,
               epoch < 10_000_000_000, epoch <= now.timeIntervalSince1970 + 5 { return false }
        }
        return true
    }
}

enum CatalogueRecoveryContext {
    struct Attempt: Sendable {
        let videoId: String
        let failedURL: String
        private let token = UUID()
        var keySuffix: String { ":recovery:" + token.uuidString }
        init?(videoId: String, failedURL: String?) {
            guard let failedURL, let url = URL(string: failedURL),
                  ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
                  let host = url.host, !host.isEmpty else { return nil }
            self.videoId = videoId
            self.failedURL = failedURL
        }
        func rejects(_ url: String) -> Bool { URL(string: url)?.absoluteString == URL(string: failedURL)?.absoluteString }
    }
    @TaskLocal static var current: Attempt?
    static func attempt(for videoId: String) -> Attempt? {
        guard current?.videoId == videoId else { return nil }
        return current
    }
}

// MARK: - Shared resolution lifecycle (Foundation-only regression target)
actor SharedPlaybackResolution<Value: Sendable> {
    enum DeadlineError: Error, Sendable { case expired }

    private struct Consumer {
        let continuation: CheckedContinuation<Value, Error>
        let deadline: ContinuousClock.Instant?
        let timer: Task<Void, Never>?
    }
    private struct SharedResolution {
        let token: UUID
        let worker: Task<Void, Never>
        let onPromotion: (@Sendable () -> Void)?
        var consumers: [UUID: Consumer]
    }
    private var inflightResolutions: [String: SharedResolution] = [:]

    func consumerCount(for key: String) -> Int { inflightResolutions[key]?.consumers.count ?? 0 }

    func currentWorker(for key: String) -> Task<Void, Never>? {
        inflightResolutions[key]?.worker
    }

    func resolve(
        key: String,
        timeout: Duration? = nil,
        promoteExisting: Bool = false,
        onPromotion: (@Sendable () -> Void)? = nil,
        operation: @escaping @Sendable () async throws -> Value
    ) async throws -> Value {
        let consumer = UUID()
        let deadline = timeout.map { ContinuousClock.now + $0 }
        let result = try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Value, Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                if let deadline, deadline <= .now {
                    continuation.resume(throwing: DeadlineError.expired)
                    return
                }
                let timer = deadline.map { deadline in
                    Task<Void, Never> { [weak self] in
                        do { try await ContinuousClock().sleep(until: deadline) }
                        catch { return }
                        await self?.expireConsumer(key: key, consumer: consumer, now: .now)
                    }
                }
                let pending = Consumer(continuation: continuation, deadline: deadline, timer: timer)
                if var existing = inflightResolutions[key] {
                    // Promotion belongs to the registered worker, never the
                    // joining caller's unused context or another key/epoch.
                    if promoteExisting { existing.onPromotion?() }
                    existing.consumers[consumer] = pending
                    inflightResolutions[key] = existing
                    return
                }
                let token = UUID()
                let worker = Task { [self] in
                    let outcome: Result<Value, Error>
                    do { outcome = .success(try await operation()) }
                    catch { outcome = .failure(error) }
                    self.finishSharedResolution(key: key, token: token, outcome: outcome)
                }
                inflightResolutions[key] = SharedResolution(
                    token: token, worker: worker, onPromotion: onPromotion, consumers: [consumer: pending]
                )
            }
        } onCancel: {
            Task { await self.finishConsumer(key: key, consumer: consumer, error: CancellationError()) }
        }
        try Task.checkCancellation()
        return result
    }

    func cancelMatching(prefix: String) {
        let keys = inflightResolutions.keys.filter { $0.hasPrefix(prefix) }
        for key in keys {
            guard let entry = inflightResolutions[key] else { continue }
            for consumer in Array(entry.consumers.keys) { finishConsumer(key: key, consumer: consumer, error: CancellationError()) }
        }
    }

    // ContinuousClock includes time spent suspended. Recheck on foreground,
    // because the timer cannot execute while iOS suspends the process.
    func expireDue(now: ContinuousClock.Instant = .now) {
        let expired = inflightResolutions.flatMap { key, entry in
            entry.consumers.compactMap { id, consumer -> (String, UUID)? in
                guard let deadline = consumer.deadline, deadline <= now else { return nil }
                return (key, id)
            }
        }
        for (key, id) in expired { expireConsumer(key: key, consumer: id, now: now) }
    }

    private func expireConsumer(key: String, consumer: UUID, now: ContinuousClock.Instant) {
        guard let deadline = inflightResolutions[key]?.consumers[consumer]?.deadline,
              deadline <= now else { return }
        finishConsumer(key: key, consumer: consumer, error: DeadlineError.expired)
    }

    private func finishConsumer(key: String, consumer: UUID, error: Error) {
        guard var entry = inflightResolutions[key],
              let pending = entry.consumers.removeValue(forKey: consumer) else { return }
        if entry.consumers.isEmpty {
            inflightResolutions.removeValue(forKey: key)
            entry.worker.cancel()
        } else {
            inflightResolutions[key] = entry
        }
        pending.timer?.cancel()
        pending.continuation.resume(throwing: error)
    }

    private func finishSharedResolution(key: String, token: UUID, outcome: Result<Value, Error>) {
        guard let entry = inflightResolutions[key], entry.token == token else { return }
        inflightResolutions.removeValue(forKey: key)
        let now = ContinuousClock.now
        for pending in entry.consumers.values {
            pending.timer?.cancel()
            if let deadline = pending.deadline, deadline <= now {
                pending.continuation.resume(throwing: DeadlineError.expired)
            } else {
                pending.continuation.resume(with: outcome)
            }
        }
    }
}
