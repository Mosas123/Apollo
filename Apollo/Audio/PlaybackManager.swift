//
//  PlaybackManager.swift
//  Apollo
//
//  Created by 686udjie on 29/06/2026.
//

import Foundation

/// Resolves streams and hands off to PlayerController, trying the client fallback chain.
actor PlaybackManager {
    static let shared = PlaybackManager()

    private var inflightResolutions: [String: Task<PlaybackResult, Error>] = [:]
    private var albumAudioMatchCache: [String: (videoId: String?, at: Date)] = [:]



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
        await MainActor.run {
            NowPlaying.shared.playbackGeneration == intentGeneration
        }
    }

    private func requirePlaybackIntent(_ generation: Int, videoId: String) async throws {
        let owns = await MainActor.run {
            PlaybackIntentGuard.owns(expectedGeneration: generation, expectedVideoId: videoId,
                generation: NowPlaying.shared.playbackGeneration, videoId: NowPlaying.shared.videoId)
        }
        guard owns, !Task.isCancelled else { throw CancellationError() }
    }

    // Experimental receipt issuance. Not yet used to authorize playback.
    private var sourceCandidateOwner = SourceCandidateOwner()
    private var recallDispatchPermit: RecallDispatchPermit?

    private func verifyOwnedCandidate(entry: ConfirmedSourceHistory.Entry, url: String,
                                      intent: Int) async -> ConfirmedSourceHistory.CandidateReceipt? {
        guard await isCurrentIntent(intent), !Task.isCancelled,
              let candidate = sourceCandidateOwner.issue(entry: entry, url: url) else { return nil }
        let reachable = await StrictSourceProbe.reachable(url)
        let checkedAt = ProcessInfo.processInfo.systemUptime
        let current = await isCurrentIntent(intent)
        guard current else { return nil }
        return sourceCandidateOwner.receipt(for: candidate, intent: intent, currentIntent: intent,
                                            checkedAt: checkedAt, reachable: reachable,
                                            cancelled: Task.isCancelled)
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
            resolvedSourceNames[videoId] = name
        }
        let policy = AddonStreamQualityPolicy(mode: preference.mode,
            preferHiRes: preference.preferHiRes, preferAtmos: preference.preferAtmos)
        guard !Task.isCancelled, addonPreference == preference,
              !match.stream.isEncrypted, policy.accepts(match.stream) else {
            throw MusicCatalogError.unavailableTrack
        }
        let quality: String
        if AddonStreamQualityPolicy.isAtmos(match.stream) {
            quality = "addon-atmos"
        } else if match.stream.qualityTier == "Lossless" {
            quality = AddonStreamQualityPolicy.isHiRes(match.stream) ? "addon-hi-res" : "addon-cd"
        } else {
            quality = "addon-\(match.stream.qualityTier.lowercased())"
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
            expiresInSeconds: 0,
            clientName: "addon",
            musicVideoType: nil,
            hasVideoContent: false,
            muxedStreamUrl: nil,
            loudnessDb: nil
        )
    }

    /// Podcast RSS enclosures are already direct, public audio URLs.
    private func resolvePodcast(videoId: String, song fallbackSong: SongItem? = nil) async throws -> PlaybackResult {
        guard let identifier = MusicCatalogID(storageKey: videoId),
              identifier.source == .podcast,
              let url = URL(string: identifier.rawValue) else {
            throw MusicCatalogError.unavailableTrack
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
            mimeType: mime,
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

    private func currentAddonPolicyMatches(_ policy: AddonStreamQualityPolicy) -> Bool {
        let current = AddonStreamQualityPolicy(mode: SettingsStore.shared.activeStreamingMode,
            preferHiRes: SettingsStore.shared.activeStreamingPreferHiRes,
            preferAtmos: SettingsStore.shared.preferAtmos)
        return current.mode == policy.mode && current.allowAtmos == policy.allowAtmos
            && current.allowHiRes == policy.allowHiRes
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
            preferAtmos: SettingsStore.shared.preferAtmos
        )
        let stream = try await client.resolveStream(
            type: ref.t,
            id: ref.i,
            preferAtmos: policy.allowAtmos,
            quality: policy.requestedQuality,
            allowHiRes: policy.allowHiRes,
            requireLossless: policy.mode == .cd || policy.mode == .lossless
                || recoveryQuality?.requiresLossless == true
        )
        guard !Task.isCancelled, currentAddonPolicyMatches(policy) else { throw CancellationError() }
        guard !stream.isEncrypted, policy.accepts(stream) else {
            let reason = stream.isEncrypted ? "encrypted" : (policy.rejection(stream)?.rawValue ?? "unknown")
            Log.player.info(
                "ADDON_QUALITY_REJECT reason=\(reason) mode=\(policy.mode.rawValue) " +
                "hiresAllowed=\(policy.allowHiRes) atmosAllowed=\(policy.allowAtmos) " +
                "isHiRes=\(AddonStreamQualityPolicy.isHiRes(stream)) " +
                "isAtmos=\(AddonStreamQualityPolicy.isAtmos(stream)) " +
                "bitDepth=\(stream.bitDepth ?? 0) sampleRate=\(stream.sampleRateHz ?? 0)"
            )
            throw MusicCatalogError.unavailableTrack
        }
        let isAtmosStream = AddonStreamQualityPolicy.isAtmos(stream)
        Log.player.info(
            AddonAcceptedStreamDiagnostic.message(stream, atmos: isAtmosStream, requested: policy.allowAtmos)
        )
        resolvedSourceNames[videoId] = installation.manifest.name

        if case .youtube(let youTubeId) = stream.kind {
            var request = StreamResolveRequest.playback(videoId: youTubeId)
            request.options.audioQuality = SettingsStore.shared.effectiveAudioQuality
            let resolved = try await StreamFallback.resolveFirstValid(
                request, using: InnerTubeClient.apolloShared, providers: .apolloLive
            )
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
                loudnessDb: nil
            )
        }

        guard case .url(let url) = stream.kind else {
            throw MusicCatalogError.unavailableTrack
        }
        let quality: String
        if isAtmosStream {
            quality = "atmos"
        } else if stream.qualityTier == "Lossless" {
            quality = AddonStreamQualityPolicy.isHiRes(stream) ? "hi-res" : "cd"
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
            expiresInSeconds: 0,
            clientName: "addon",
            musicVideoType: nil,
            hasVideoContent: false,
            muxedStreamUrl: nil,
            loudnessDb: nil
        )
    }

    // MARK: - Automatic lossless upgrade

    /// Prefetched FLAC resolutions keyed by the YouTube videoId they upgrade.
    // Conservative epoch: any mutation of either resolver cache invalidates
    // an outstanding recall, including replacement with identical fields.
    private var recallCacheEpoch: UInt64 = 0
    private func advanceRecallCacheEpoch() {
        recallDispatchPermit?.revoke()
        recallDispatchPermit = nil
        if recallCacheEpoch < UInt64.max { recallCacheEpoch += 1 }
    }
    private var upgradeResultCache: [String: (result: PlaybackResult, at: Date)] = [:] {
        didSet { advanceRecallCacheEpoch() }
    }
    private var searchWarmLossyCache: [String: (result: PlaybackResult, at: Date)] = [:] {
        didSet { advanceRecallCacheEpoch() }
    }
    private var upgradePrefetchInFlight: Set<String> = []
    private var inflightLosslessTasks: [String: (token: UUID, preference: AddonQualityPreference, task: Task<PlaybackResult?, Never>)] = [:]
    private var inflightLossyTasks: [String: Task<PlaybackResult?, Never>] = [:]
    private var recoverableLosslessMisses: Set<String> = []
    private var resolvedSourceNames: [String: String] = [:]
    private var queueObserver: NSObjectProtocol?
    private var queueChangeTask: Task<Void, Never>?
    private var upgradePrefetchTask: Task<Void, Never>?
    private var prefetchRefreshTask: Task<Void, Never>?
    private var activeUpgradeSwaps: Set<String> = []

    /// Lossy sources (YouTube/JioSaavn/AAC) are allowed unless the user asked
    /// for FLAC explicitly (CD or Best FLAC).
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
        let mode: MusicQualityMode
        let requireCD: Bool
        let preferHiRes: Bool
        let preferAtmos: Bool
    }

    /// What the add-ons should look for. Nil means no add-ons (or no upgrade).
    private var addonPreference: AddonQualityPreference? {
        guard SettingsStore.shared.hasMusicAddons else { return nil }
        switch SettingsStore.shared.activeStreamingMode {
        case .off:
            return nil
        case .cd:
            return AddonQualityPreference(
                mode: .cd,
                requireCD: true,
                preferHiRes: false,
                preferAtmos: false
            )
        case .lossless:
            return AddonQualityPreference(
                mode: .lossless,
                requireCD: false,
                preferHiRes: SettingsStore.shared.activeStreamingPreferHiRes,
                preferAtmos: SettingsStore.shared.preferAtmos
            )
        case .auto, .high:
            return AddonQualityPreference(
                mode: SettingsStore.shared.activeStreamingMode,
                requireCD: false,
                preferHiRes: SettingsStore.shared.activeStreamingPreferHiRes,
                preferAtmos: SettingsStore.shared.preferAtmos
            )
        }
    }

    /// Only ever returns an *already prefetched* FLAC, so the play path never
    /// touches the network for lossless. Misses go straight to YouTube.
    private func cachedUpgrade(videoId: String) -> (result: PlaybackResult, age: TimeInterval)? {
        guard !MusicPlaybackIdentity.isExternal(videoId) else { return nil }
        let lossyWarmAllowed = prefers320FastStart
        guard let cached = upgradeResultCache[videoId]
            ?? (lossyWarmAllowed ? searchWarmLossyCache[videoId] : nil),
              cached.result.videoId == videoId else { return nil }
        let age = Date().timeIntervalSince(cached.at)
        guard age.isFinite, age >= 0, age < upgradeTTL(for: cached.result) else { return nil }
        let acceptable: Bool
        if let preference = addonPreference {
            acceptable = Self.resultMatches(cached.result, preference: preference)
        } else {
            let quality = cached.result.audioQuality.lowercased()
            acceptable = prefers320Lossy
                && (quality.contains("jiosaavn") || quality.contains("addon-aac"))
        }
        guard acceptable else { return nil }
        return (cached.result, age)
    }

    // Recall is intentionally restricted to the same cached resolver result.
    // A generic addon provider is not a stable source identity.
    private struct RecallProbeRejected: Error {}
    private func recallCandidate(videoId: String, intent: Int) async throws -> (result: PlaybackResult, permit: RecallDispatchPermit)? {
        guard let previous = await PlayerController.shared.confirmedRecallEntry(for: videoId, intent: intent),
              let cached = cachedUpgrade(videoId: videoId),
              cached.result.videoId == videoId,
              cached.result.clientName == previous.provider,
              ConfirmedSourceHistory.Quality.declared(cached.result.audioQuality).preserves(previous.quality),
              cached.age.isFinite, cached.age >= 0 else { return nil }
        // The strict recall experiment only authorizes an unchanged remote
        // URL. Preserve the ordinary prebuffer/proxy path before probing,
        // rather than rejecting a legitimate transformed result afterwards.
        guard cached.result.clientName.lowercased() == "qobuz",
              let remoteURL = StrictSourceProbe.validURL(cached.result.streamUrl),
              !MusicRecordingSelectionPolicy.requiresLocalM4APrebuffer(
                  url: remoteURL, mimeType: cached.result.mimeType, clientName: cached.result.clientName),
              !LocalAudioProxy.shouldProxyChunks(mimeType: cached.result.mimeType, remoteURL: remoteURL) else {
            return nil
        }
        guard recallCacheEpoch < UInt64.max else { throw RecallProbeRejected() }
        recallDispatchPermit?.revoke()
        recallDispatchPermit = nil
        let epoch = recallCacheEpoch
        let entry = ConfirmedSourceHistory.Entry(identity: videoId, provider: cached.result.clientName,
                                               quality: .declared(cached.result.audioQuality))
        let receipt = await verifyOwnedCandidate(entry: entry, url: cached.result.streamUrl, intent: intent)
        guard await isCurrentIntent(intent), !Task.isCancelled else { throw CancellationError() }
        // A failed attempted recall must not become a legacy fast-cache hit.
        // Fail closed for this experimental attempt; ordinary non-recall misses
        // remain unchanged. Recovery policy is deliberately a separate gate.
        guard let receipt, recallCacheEpoch == epoch,
              let current = sourceCandidateOwner.current,
              let latest = cachedUpgrade(videoId: videoId),
              latest.result.videoId == videoId,
              latest.result.clientName == entry.provider,
              latest.result.streamUrl == current.url,
              latest.result.audioQuality == cached.result.audioQuality,
              latest.age.isFinite, latest.age >= 0,
              receipt.authorizes(current, intent: intent, currentIntent: intent,
                                 now: ProcessInfo.processInfo.systemUptime, maxAge: 2,
                                 cancelled: Task.isCancelled) else { throw RecallProbeRejected() }
        sourceCandidateOwner.invalidate()
        let remaining = upgradeTTL(for: latest.result) - latest.age
        let permit = RecallDispatchPermit(receipt: receipt, deadline: ProcessInfo.processInfo.systemUptime + remaining)
        recallDispatchPermit = permit
        return (latest.result, permit)
    }

    private func prefetchedUpgrade(videoId: String) -> PlaybackResult? {
        cachedUpgrade(videoId: videoId)?.result
    }

    private static func resultMatches(
        _ result: PlaybackResult,
        preference: AddonQualityPreference
    ) -> Bool {
        let quality = result.audioQuality.lowercased()
        let mode = SettingsStore.shared.activeStreamingMode
        guard mode == preference.mode else { return false }
        if quality.contains("atmos") {
            return AddonStreamQualityPolicy(mode: mode, preferHiRes: preference.preferHiRes,
                preferAtmos: preference.preferAtmos).allowAtmos
        }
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
        guard isLosslessResult(result) else { return false }
        if isHiResResult(result), !preference.preferHiRes { return false }
        if preference.requireCD, isHiResResult(result) { return false }
        return true
    }

    /// Add-on URLs are minted per request and expire quickly.
    private func upgradeTTL(for result: PlaybackResult) -> TimeInterval { 240 }

    /// Dispatches resolution by the user's quality mode. Background mid-track
    /// upgrades wait for the full Lossless add-on lookup before falling back
    /// to High (Auto mode) so slow FLAC origins are never timed out at 0.42 s.
    private func resolvePreferredUpgrade(
        videoId: String,
        interactive: Bool = false,
        budget: Double? = nil,
        ignoreCache: Bool = false,
        preferFullLosslessUpgrade: Bool = false
    ) async -> PlaybackResult? {
        guard let preference = addonPreference else { return nil }
        let cached = ignoreCache ? nil : upgradeResultCache[videoId].flatMap {
            Date().timeIntervalSince($0.at) < upgradeTTL(for: $0.result) ? $0.result : nil
        }
        if let cached,
           Self.resultMatches(cached, preference: preference),
           (!preference.preferAtmos || cached.audioQuality.lowercased().contains("atmos")),
           (!preferFullLosslessUpgrade
               || preference.mode == .high
               || Self.isLosslessResult(cached)
               || cached.audioQuality.lowercased().contains("atmos")) {
            return cached
        }
        if preference.mode == .high {
            let seconds = budget ?? (interactive ? 6 : 12)
            let started = PlaybackPerf.now()
            let lossyTask = sharedLossyTask(videoId: videoId)
            if preference.preferAtmos {
                let atmosTask = sharedAddonLosslessTask(videoId: videoId, preference: preference)
                let grace = Self.highAtmosGrace(seconds: seconds, interactive: interactive, fullUpgrade: preferFullLosslessUpgrade)
                if let atmos = await awaitWithBudget(atmosTask, seconds: grace),
                   !Task.isCancelled, addonPreference == preference,
                   Self.resultMatches(atmos, preference: preference) {
                    return atmos
                }
            }
            let remaining = max(0, seconds - Double(PlaybackPerf.elapsedMs(since: started)) / 1000)
            guard remaining > 0,
                  let fallback = await awaitWithBudget(lossyTask, seconds: remaining),
                  !Task.isCancelled, addonPreference == preference,
                  Self.resultMatches(fallback, preference: preference) else { return nil }
            cacheUpgradeResult(fallback, for: videoId)
            return fallback
        }

        let losslessTask = sharedAddonLosslessTask(videoId: videoId, preference: preference)

        if preferFullLosslessUpgrade || !lossySourcesAllowed || !prefers320Lossy {
            let lossless = await awaitWithBudget(
                losslessTask,
                seconds: budget ?? (interactive ? 10 : 12)
            )
            guard !Task.isCancelled, addonPreference == preference else { return nil }
            if let lossless, Self.resultMatches(lossless, preference: preference) { return lossless }
            if preferFullLosslessUpgrade, allowsFastLossyStart, prefers320FastStart {
                let fallback = await resolveLossyBestWithinBudget(
                    videoId: videoId,
                    seconds: min(budget ?? 10.0, 10.0)
                )
                guard let fallback, !Task.isCancelled, addonPreference == preference,
                      Self.resultMatches(fallback, preference: preference) else { return nil }
                cacheUpgradeResult(fallback, for: videoId)
                return fallback
            }
            return nil
        }

        // In Auto mode with add-ons, start lossless and verified 320 kbps lossy
        // at the same time so slow lossless add-ons never force long cold waits.
        let raceStart = PlaybackPerf.now()
        let lossyTask = sharedLossyTask(videoId: videoId)
        let losslessGrace = interactive ? min(budget ?? 4.0, 0.42) : min(budget ?? 8.0, 1.2)
        if let lossless = await awaitWithBudget(losslessTask, seconds: losslessGrace),
           !Task.isCancelled, addonPreference == preference,
           Self.resultMatches(lossless, preference: preference) {
            return lossless
        }
        guard !Task.isCancelled, addonPreference == preference else { return nil }

        let elapsed = Double(PlaybackPerf.elapsedMs(since: raceStart)) / 1000.0
        let totalCap = interactive ? 1.20 : 3.0
        let lossyBudget = max(0.20, totalCap - elapsed)
        if let fallback = await awaitWithBudget(lossyTask, seconds: lossyBudget),
           !Task.isCancelled, addonPreference == preference,
           Self.resultMatches(fallback, preference: preference) {
            cacheUpgradeResult(fallback, for: videoId)
            return fallback
        }
        return nil
    }

    // Reserve part of the existing deadline for the already-running stereo lookup.
    nonisolated static func highAtmosGrace(seconds: Double, interactive: Bool, fullUpgrade: Bool) -> Double {
        let total = max(0, seconds)
        let reserve = min(0.25, total / 2)
        return min(total - reserve, fullUpgrade ? total : (interactive ? 0.42 : 1.2))
    }

    /// Cold-tap fast start for Lossless / Hi-Res when mid-track upgrades are on:
    /// starts lossless within 0.42 s if ready, else fast JioSaavn 320 within 0.48 s
    /// without cancelling the background `sharedAddonLosslessTask`.
    private func resolveFastStartCandidate(videoId: String) async -> PlaybackResult? {
        guard let preference = addonPreference else { return nil }
        if let cached = upgradeResultCache[videoId],
           Date().timeIntervalSince(cached.at) < upgradeTTL(for: cached.result),
           Self.resultMatches(cached.result, preference: preference) {
            return cached.result
        }
        let raceStart = PlaybackPerf.now()
        let losslessTask = sharedAddonLosslessTask(videoId: videoId, preference: preference)
        let fastLossyTask = Task { [self] () -> PlaybackResult? in
            await self.resolveJioSaavnFallback(videoId: videoId)
        }
        if let lossless = await awaitWithBudget(losslessTask, seconds: 0.42),
           !Task.isCancelled, addonPreference == preference,
           Self.resultMatches(lossless, preference: preference) {
            fastLossyTask.cancel()
            return lossless
        }
        let elapsed = Double(PlaybackPerf.elapsedMs(since: raceStart)) / 1000.0
        let lossyBudget = max(0.06, 0.48 - elapsed)
        if let fastHigh = await awaitWithBudget(fastLossyTask, seconds: lossyBudget),
           !Task.isCancelled, addonPreference == preference,
           Self.resultMatches(fastHigh, preference: preference) {
            return fastHigh
        }
        fastLossyTask.cancel()
        return nil
    }

    private func sharedAddonLosslessTask(
        videoId: String,
        preference: AddonQualityPreference
    ) -> Task<PlaybackResult?, Never> {
        if let existing = inflightLosslessTasks[videoId], existing.preference == preference {
            return existing.task
        }
        inflightLosslessTasks[videoId]?.task.cancel()
        let token = UUID()
        let task = Task { [self] () -> PlaybackResult? in
            let result = await self.resolveAddonLossless(videoId: videoId, preference: preference)
            self.clearInflightLossless(videoId: videoId, token: token)
            return result
        }
        inflightLosslessTasks[videoId] = (token, preference, task)
        return task
    }

    private func clearInflightLossless(videoId: String, token: UUID) {
        guard inflightLosslessTasks[videoId]?.token == token else { return }
        inflightLosslessTasks.removeValue(forKey: videoId)
    }

    private func sharedLossyTask(
        videoId: String,
        song: SongItem? = nil
    ) -> Task<PlaybackResult?, Never> {
        if let existing = inflightLossyTasks[videoId] {
            return existing
        }
        let task = Task { [self] () -> PlaybackResult? in
            let result = await self.resolveLossyBest(videoId: videoId, song: song)
            self.clearInflightLossy(videoId: videoId)
            return result
        }
        inflightLossyTasks[videoId] = task
        return task
    }

    private func clearInflightLossy(videoId: String) {
        inflightLossyTasks.removeValue(forKey: videoId)
    }

    /// Enforces a hard wall-clock budget even if an underlying network provider ignores Task cancellation.
    private func awaitWithBudget(
        _ task: Task<PlaybackResult?, Never>,
        seconds: Double
    ) async -> PlaybackResult? {
        await withCheckedContinuation { continuation in
            let race = LossyRace(continuation)
            Task {
                let result = await task.value
                await race.finish(result)
            }
            Task {
                try? await Task.sleep(for: .seconds(seconds))
                await race.finish(nil)
            }
        }
    }

    /// JioSaavn 320 fallback: best match by metadata. Callers decide when the
    /// lossy pool is allowed (everything except CD / Best FLAC).
    private func resolveJioSaavnFallback(
        videoId: String,
        song providedSong: SongItem? = nil
    ) async -> PlaybackResult? {
        guard !MusicPlaybackIdentity.isExternal(videoId),
              !MusicPlaybackIdentity.isLegacyPencari(videoId) else { return nil }
        if let warmed = searchWarmLossyCache[videoId],
           Date().timeIntervalSince(warmed.at) < 300 {
            return warmed.result
        }
        guard let song = await enrichedLookupSong(for: videoId, provided: providedSong) else {
            return nil
        }
        let title = song.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }
        let artist = song.artists.first?.name ?? ""
        let query = artist.isEmpty ? title : "\(artist) \(title)"
        let client = JioSaavnClient()
        guard let tracks = try? await client.search(query: query, limit: 8),
              let best = Self.bestCatalogMatch(
                   tracks, title: title, artist: artist, duration: song.duration
               ),
              best.isStreamable,
              let url = try? await client.resolveStreamURL(for: best.id.rawValue),
              let finalURL = await Self.verifiedStreamURL(url.absoluteString) else {
            return nil
        }
        resolvedSourceNames[videoId] = "JioSaavn"
        let result = PlaybackResult(
            streamUrl: finalURL.absoluteString,
            itag: 0,
            mimeType: "audio/mp4",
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
        if searchWarmLossyCache.count >= 40 {
            searchWarmLossyCache.removeAll(keepingCapacity: true)
        }
        searchWarmLossyCache[videoId] = (result, Date())
        return result
    }

    /// JioSaavn and the add-on AAC 320 copy race each other.
    private func resolveLossyBest(
        videoId: String,
        song providedSong: SongItem? = nil
    ) async -> PlaybackResult? {
        if let warmed = searchWarmLossyCache[videoId],
           Date().timeIntervalSince(warmed.at) < 300 {
            return warmed.result
        }
        let hasAddonAAC = await MainActor.run {
            SettingsStore.shared.hasMusicAddons
                && MusicAddonsStore.shared.availableAudioCapabilities.aac320
        }
        if !hasAddonAAC {
            return await resolveJioSaavnFallback(videoId: videoId, song: providedSong)
        }
        return await withTaskGroup(of: PlaybackResult?.self) { group in
            group.addTask { await self.resolveAddonAAC(videoId: videoId, song: providedSong) }
            group.addTask { await self.resolveJioSaavnFallback(videoId: videoId, song: providedSong) }
            var best: PlaybackResult?
            for await candidate in group {
                guard let candidate else { continue }
                best = candidate
                break
            }
            group.cancelAll()
            return best
        }
    }

    /// Race source discovery against a deadline: never wait indefinitely
    /// for an unavailable provider when the user requested High quality.
    private actor LossyRace {
        private var continuation: CheckedContinuation<PlaybackResult?, Never>?

        init(_ continuation: CheckedContinuation<PlaybackResult?, Never>) {
            self.continuation = continuation
        }

        func finish(_ value: PlaybackResult?) {
            guard let continuation else { return }
            self.continuation = nil
            continuation.resume(returning: value)
        }
    }

    /// Returns the first add-on/JioSaavn result or nil after the budget. Uses
    /// a shared task so an immediate background upgrade after a fast timeout
    /// reuses the same in-flight lookup instead of duplicating requests.
    private func resolveLossyBestWithinBudget(
        videoId: String,
        seconds: Double
    ) async -> PlaybackResult? {
        let task = sharedLossyTask(videoId: videoId)
        return await awaitWithBudget(task, seconds: seconds)
    }

    /// AAC 320 fallback from the add-ons.
    private func resolveAddonAAC(
        videoId: String,
        song providedSong: SongItem? = nil
    ) async -> PlaybackResult? {
        guard SettingsStore.shared.hasMusicAddons, allowsFastLossyStart, prefers320FastStart else { return nil }
        guard !MusicPlaybackIdentity.isExternal(videoId),
              !MusicPlaybackIdentity.isLegacyPencari(videoId) else { return nil }
        guard let song = await enrichedLookupSong(for: videoId, provided: providedSong) else {
            return nil
        }
        guard let match = await AddonSourceResolver.bestLossyMatch(for: song),
              case .url(let url) = match.stream.kind,
              let finalURL = await Self.verifiedStreamURL(url.absoluteString) else {
            return nil
        }
        if let name = await addonName(for: match.track.installationKey) {
            if resolvedSourceNames.count >= 200 { resolvedSourceNames.removeAll(keepingCapacity: true) }
            resolvedSourceNames[videoId] = name
        }
        let duration = song.duration > 0 ? song.duration : (match.track.durationSeconds ?? 0)
        let result = PlaybackResult(
            streamUrl: finalURL.absoluteString,
            itag: 0,
            mimeType: match.stream.mimeType,
            bitrate: match.stream.bitrate > 0 ? match.stream.bitrate : 320_000,
            audioQuality: "addon-aac-320",
            videoId: videoId,
            title: song.title,
            author: song.artistNamesDisplay,
            duration: duration,
            expiresInSeconds: 0,
            clientName: "addon",
            musicVideoType: nil,
            hasVideoContent: false,
            muxedStreamUrl: nil,
            loudnessDb: nil
        )
        cacheUpgradeResult(result, for: videoId)
        if MusicRecordingSelectionPolicy.requiresLocalM4APrebuffer(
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

    // A delayed failure must not evict another source resolved for the same track.
    nonisolated static func ownsFailedCandidate(
        selectedID: String, failedID: String, failedURL: String, failedClient: String,
        failedQuality: String, cachedID: String, cachedURL: String,
        cachedClient: String, cachedQuality: String
    ) -> Bool {
        selectedID == failedID && failedID == cachedID
            && !failedURL.isEmpty && failedURL == cachedURL
            && failedClient == cachedClient && failedQuality == cachedQuality
    }

    private func invalidateFailedUpgrade(_ result: PlaybackResult, for videoId: String) {
        guard !Task.isCancelled else { return }
        if let cached = upgradeResultCache[videoId]?.result,
           Self.ownsFailedCandidate(selectedID: videoId, failedID: result.videoId,
               failedURL: result.streamUrl, failedClient: result.clientName,
               failedQuality: result.audioQuality, cachedID: cached.videoId,
               cachedURL: cached.streamUrl, cachedClient: cached.clientName,
               cachedQuality: cached.audioQuality) {
            upgradeResultCache[videoId] = nil
        }
        if let cached = searchWarmLossyCache[videoId]?.result,
           Self.ownsFailedCandidate(selectedID: videoId, failedID: result.videoId,
               failedURL: result.streamUrl, failedClient: result.clientName,
               failedQuality: result.audioQuality, cachedID: cached.videoId,
               cachedURL: cached.streamUrl, cachedClient: cached.clientName,
               cachedQuality: cached.audioQuality) {
            searchWarmLossyCache[videoId] = nil
        }
    }

    private func cacheUpgradeResult(_ result: PlaybackResult, for videoId: String) {
        if upgradeResultCache.count >= 100 {
            upgradeResultCache.removeAll(keepingCapacity: true)
        }
        upgradeResultCache[videoId] = (result, Date())
    }

    /// Same track as a lossless stream on one of the installed add-ons.
    private func resolveAddonLossless(
        videoId: String,
        preference: AddonQualityPreference
    ) async -> PlaybackResult? {
        guard !Task.isCancelled, addonPreference == preference else { return nil }
        guard !MusicPlaybackIdentity.isExternal(videoId),
              preference.mode != .high || preference.preferAtmos else { return nil }
        recoverableLosslessMisses.remove(videoId)
        guard let song = await enrichedLookupSong(for: videoId) else {
            recoverableLosslessMisses.insert(videoId)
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
                  atmosOnly: preference.mode == .high
              ) else {
            // Only retry a clean empty response if track metadata wasn't complete yet.
            if !hadCompleteMetadata {
                recoverableLosslessMisses.insert(videoId)
            }
            return nil
        }
        let policy = AddonStreamQualityPolicy(mode: preference.mode,
            preferHiRes: preference.preferHiRes, preferAtmos: preference.preferAtmos)
        guard !Task.isCancelled, addonPreference == preference, policy.accepts(match.stream) else { return nil }
        let atmos = AddonStreamQualityPolicy.isAtmos(match.stream)
        guard atmos || match.stream.qualityTier == "Lossless" else { return nil }
        guard case .url(let url) = match.stream.kind,
              let finalURL = await Self.verifiedStreamURL(url.absoluteString) else {
            // Add-on matched a lossless stream, but the link isn't readable yet (e.g. warming).
            recoverableLosslessMisses.insert(videoId)
            return nil
        }
        if let name = await addonName(for: match.track.installationKey) {
            if resolvedSourceNames.count >= 200 { resolvedSourceNames.removeAll(keepingCapacity: true) }
            resolvedSourceNames[videoId] = name
        }
        let result = PlaybackResult(
            streamUrl: finalURL.absoluteString,
            itag: 0,
            mimeType: match.stream.mimeType,
            bitrate: match.stream.bitrate,
            audioQuality: atmos
                ? "addon-atmos"
                : (AddonStreamQualityPolicy.isHiRes(match.stream) ? "addon-hi-res" : "addon-cd"),
            videoId: videoId,
            title: song.title,
            author: song.artistNamesDisplay,
            duration: song.duration,
            expiresInSeconds: 0,
            clientName: "addon",
            musicVideoType: nil,
            hasVideoContent: false,
            muxedStreamUrl: nil,
            loudnessDb: nil
        )
        guard !Task.isCancelled, addonPreference == preference,
              Self.resultMatches(result, preference: preference) else { return nil }
        cacheUpgradeResult(result, for: videoId)
        return result
    }

    private static func isLosslessResult(_ result: PlaybackResult) -> Bool {
        losslessLabel(result) != nil
    }

    private static func isHiResResult(_ result: PlaybackResult) -> Bool {
        result.audioQuality.lowercased().contains("hi-res")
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
        if !required,
           CompletedPrebufferPolicy.mayJoin(
               client: result.clientName, quality: result.audioQuality,
               duration: Double(result.duration ?? 0)
           ) {
            let started = PlaybackPerf.now()
            let local = await StreamPrebuffer.shared.waitForExistingLocalURL(
                for: videoId, result: result, timeoutSeconds: CompletedPrebufferPolicy.waitSeconds
            )
            if let generation {
                PlaybackPerf.step(
                    generation: generation, "localFileWait", videoId: videoId,
                    stepMs: PlaybackPerf.elapsedMs(since: started), detail: "hit=\(local != nil) joinOnly=true"
                )
            }
            return (local, false)
        }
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

    /// Optional mid-track upgrade (user setting). Pre-buffers and verifies the
    /// better stream before fading out, reloads at the live position, and
    /// fades back in smoothly.
    @discardableResult
    private func acceptsCurrentUpgrade(_ result: PlaybackResult) -> Bool {
        if let preference = addonPreference {
            return Self.resultMatches(result, preference: preference)
        }
        let quality = result.audioQuality.lowercased()
        return prefers320FastStart && (quality.contains("jiosaavn") || quality.contains("addon-aac"))
    }

    private func applyUpgradeIfEnabled(
        _ result: PlaybackResult,
        videoId: String,
        ignoreUpgradeSetting: Bool = false
    ) async -> Bool {
        guard !Task.isCancelled, acceptsCurrentUpgrade(result),
              ignoreUpgradeSetting || SettingsStore.shared.upgradeDuringPlayback else { return false }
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
                    invalidateFailedUpgrade(result, for: videoId)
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
                invalidateFailedUpgrade(result, for: videoId)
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
        guard !Task.isCancelled, acceptsCurrentUpgrade(result),
              ignoreUpgradeSetting || SettingsStore.shared.upgradeDuringPlayback else { return false }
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
        invalidateFailedUpgrade(result, for: videoId)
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
    /// mpv doesn't pay the 307/302 hop again when playback starts.
    private static func verifiedStreamURL(_ urlString: String) async -> URL? {
        guard let url = URL(string: urlString) else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 8
        request.setValue("bytes=0-1", forHTTPHeaderField: "Range")
        guard let (_, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse else { return nil }
        guard http.statusCode == 200 || http.statusCode == 206 else { return nil }
        if let type = http.value(forHTTPHeaderField: "Content-Type")?.lowercased(),
           !(type.contains("audio")
             || type.contains("flac")
             || type.contains("octet-stream")
             || type.contains("video/mp4")) {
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
        recoverableLosslessMisses.remove(videoId)
        inflightLosslessTasks[videoId]?.task.cancel()
        inflightLosslessTasks[videoId] = nil
        inflightLossyTasks[videoId] = nil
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
                let intentGen = await MainActor.run { NowPlaying.shared.playbackGeneration }
                let cachedIsLossless = self.upgradeResultCache[videoId].map { Self.isLosslessResult($0.result) } ?? false
                let needsFetch = (mode == .high || self.addonPreference == nil)
                    ? (self.upgradeResultCache[videoId] == nil)
                    : !cachedIsLossless
                if needsFetch {
                    await MainActor.run {
                        if NowPlaying.shared.videoId == videoId {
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
                    await self.prefetchUpcomingUpgrades(after: videoId, count: 2)
                    await self.prefetchNextMetadata(after: videoId)
                }

                // If Lossless didn't land cleanly (or we're still stuck on Standard),
                // finish any in-flight tasks, upgrade to High (320) if available, and retry
                // lossless only when a recoverable miss occurred.
                if !swapped {
                    var currentRank = await MainActor.run {
                        Self.tierRank(NowPlaying.shared.qualityBadgeLabel)
                    }
                    if mode != .high || self.addonPreference?.preferAtmos == true,
                       self.addonPreference != nil,
                       currentRank < (self.addonPreference?.preferAtmos == true ? 3 : 2),
                       let inflight = self.inflightLosslessTasks[videoId],
                       inflight.preference == self.addonPreference,
                       let lateResult = await inflight.task.value {
                        guard !Task.isCancelled else {
                            queueWarmTask.cancel()
                            return
                        }
                        swapped = await self.applyUpgradeIfEnabled(lateResult, videoId: videoId)
                        if !swapped, Self.tierRank(Self.qualityLabel(lateResult)) >= 2 {
                            self.recoverableLosslessMisses.insert(videoId)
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
                            if let cached = self.upgradeResultCache[videoId],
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
                                    self.recoverableLosslessMisses.insert(videoId)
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
                await queueWarmTask.value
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
            var refreshed = false
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                guard !Task.isCancelled, let self else { return }
                let state = await MainActor.run {
                    (NowPlaying.shared.videoId, NowPlaying.shared.duration, NowPlaying.shared.currentTime)
                }
                guard state.0 == videoId else { return }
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
        let queue = await MainActor.run { NowPlaying.shared.queueSongs }
        guard let index = queue.firstIndex(where: { $0.videoId == videoId }),
              queue.indices.contains(index + 1) else { return }
        let next = queue[index + 1]
        guard !MusicPlaybackIdentity.isExternal(next.videoId) else { return }
        let artist = next.artists.first?.name ?? ""
        _ = await MetadataResolver.enrich(
            title: next.title,
            artist: artist,
            album: next.album,
            duration: next.duration
        )
        if let album = next.album, !album.isEmpty {
            _ = await AlbumCoverStore.shared.coverURL(album: album, artist: artist)
        }
    }

    /// Warms the next two queue tracks while the current one plays, so both
    /// start straight in the better source instead of waiting for the search.
    /// Runs off the play path, sequentially, with a longer budget for the cold
    /// addon lookups.
    private func prefetchUpcomingUpgrades(
        after videoId: String,
        count: Int = 2,
        refreshSoonExpiring: Bool = false
    ) async {
        let lossyOnly = addonPreference == nil && prefers320Lossy
        guard addonPreference != nil || lossyOnly else { return }
        let queue = await MainActor.run { NowPlaying.shared.queueSongs }
        guard let index = queue.firstIndex(where: { $0.videoId == videoId }) else { return }
        let upcomingSongs = Array(queue.dropFirst(index + 1).prefix(count))

        var targets: [String] = []
        var firstUpcomingId: String?
        for (offsetIndex, song) in upcomingSongs.enumerated() {
            let resolvedId: String
            if SpotifyCatalogID.isSpotify(song.videoId) {
                let cached = await MainActor.run { SpotifyAudioResolver.shared.cached(song.videoId) }
                if let cached {
                    resolvedId = cached.videoId
                } else {
                    guard let resolved = await SpotifyAudioResolver.shared.resolve(song) else {
                        continue
                    }
                    resolvedId = resolved.videoId
                }
            } else {
                resolvedId = song.videoId
            }
            if offsetIndex == 0 {
                firstUpcomingId = resolvedId
            }
            guard !MusicPlaybackIdentity.isExternal(resolvedId) else { continue }
            if let cached = upgradeResultCache[resolvedId] {
                let maxAge = refreshSoonExpiring ? 90 : upgradeTTL(for: cached.result)
                if Date().timeIntervalSince(cached.at) < maxAge,
                   self.cachedUpgrade(videoId: resolvedId) != nil,
                   (self.addonPreference?.preferAtmos != true || cached.result.audioQuality.lowercased().contains("atmos")) {
                    if offsetIndex == 0 {
                        await StreamPrebuffer.shared.warm(videoId: resolvedId, result: cached.result)
                    }
                    continue
                }
            }
            guard upgradePrefetchInFlight.insert(resolvedId).inserted else { continue }
            targets.append(resolvedId)
        }

        for id in targets {
            guard !Task.isCancelled else { break }
            // The queue may have moved on while the previous track was warmed.
            let stillUpcoming = await MainActor.run { () -> Bool in
                guard let current = NowPlaying.shared.videoId,
                      let position = NowPlaying.shared.queueSongs.firstIndex(where: { $0.videoId == current }) else {
                    return false
                }
                return NowPlaying.shared.queueSongs
                    .dropFirst(position + 1)
                    .prefix(3)
                    .contains { $0.videoId == id }
            }
            guard stillUpcoming else { continue }
            await MainActor.run { SponsorBlockIntegration.shared.warm(for: id) }
            var warmedResult: PlaybackResult?
            if addonPreference != nil {
                warmedResult = await resolvePreferredUpgrade(
                    videoId: id,
                    budget: 30,
                    ignoreCache: refreshSoonExpiring
                )
            } else if let lossy = await resolveLossyBest(videoId: id) {
                if upgradeResultCache.count >= 100 {
                    upgradeResultCache.removeAll(keepingCapacity: true)
                }
                upgradeResultCache[id] = (lossy, Date())
                warmedResult = lossy
            }
            if id == firstUpcomingId {
                if let warmedResult, !Task.isCancelled,
                   self.cachedUpgrade(videoId: id)?.result.streamUrl == warmedResult.streamUrl {
                    await StreamPrebuffer.shared.warm(videoId: id, result: warmedResult)
                } else if let ytCached = await StreamCache.shared.get(videoId: id) {
                    await StreamPrebuffer.shared.warm(videoId: id, result: ytCached)
                }
            }
        }
        upgradePrefetchInFlight.subtract(targets)
    }

    private static func losslessLabel(_ result: PlaybackResult) -> String? {
        let mime = result.mimeType.lowercased()
        let quality = result.audioQuality.lowercased()
        if quality == "addon-hi-res" { return "FLAC · Hi-Res" }
        if quality == "addon-cd" { return "FLAC · CD" }
        if mime == "audio/flac" { return "FLAC" }
        if quality == "qobuz-cd" { return "FLAC · CD" }
        if quality.contains("hi-res") || quality.contains("hires") || quality.contains("24") {
            return "FLAC · Hi-Res"
        }
        if quality.contains("lossless") { return "FLAC" }
        return nil
    }

    /// Lossless always beats lossy. Between lossy sources, the higher bitrate
    /// wins; if YouTube's bitrate is unknown, prefer a known upgrade.
    private static func shouldPreferUpgrade(
        _ upgrade: PlaybackResult,
        over current: PlaybackResult
    ) -> Bool {
        if losslessLabel(upgrade) != nil { return true }
        if losslessLabel(current) != nil { return false }
        let upgradeRate = upgrade.bitrate
        let currentRate = current.bitrate
        if currentRate <= 0 { return upgradeRate > 0 }
        return upgradeRate > currentRate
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
        let isFLAC = localPath.pathExtension.lowercased() == "flac"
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
            sourceMIMEType: isFLAC ? "audio/flac" : "audio/mp4"
        )
        if await isCurrentIntent(intentGeneration) {
            await MainActor.run {
                NowPlaying.shared.currentSourceName = "Downloaded"
                NowPlaying.shared.updateVideoAvailability()
            }
        }
        let localResult = PlaybackResult(
            streamUrl: localPath.absoluteString,
            itag: 0,
            mimeType: isFLAC ? "audio/flac" : "audio/mp4",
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
                NowPlaying.shared.currentResult = localResult
            }
        }
        return localResult
    }

    private func pauseOutgoingTrack(for incomingVideoId: String, intentGeneration: Int) async {
        await MainActor.run {
            // UI playing state is not evidence that the outgoing backend is silent.
            // A stale resolver must never pause a newer selection.
            guard NowPlaying.shared.playbackGeneration == intentGeneration,
                  NowPlaying.shared.videoId == incomingVideoId,
                  let previous = PlayerController.shared.currentVideoId,
                  previous != incomingVideoId else { return }
            // Force the actual pause even if the published state is already paused.
            PlayerController.shared.setPaused(true, forceBackendCommand: true, systemRecovery: true)
            PlayerController.shared.setVolumeOverride(nil)
        }
    }

    /// A direct add-on ID already identifies the chosen provider/recording.
    /// Re-resolve it rather than reusing cached upgrade or stream URLs. Keep the
    /// existing add-on opt-ins, and independently reject a lower quality result.
    func recoverDirectAddon(ticket: AddonRecoveryTicket, position: TimeInterval?,
                            expectedDuration: TimeInterval) async throws -> Bool {
        guard MusicPlaybackIdentity.isAddon(ticket.videoId),
              await MainActor.run(body: { NowPlaying.shared.ownsAddonRecovery(ticket) }) else {
            throw CancellationError()
        }
        let result = try await resolveAddon(videoId: ticket.videoId, recoveryQuality: ticket.quality)
        let lossless = Self.losslessLabel(result)
        let badge = Self.qualityLabel(result)
        guard result.videoId == ticket.videoId,
              ticket.quality.accepts(badge: badge, lossless: lossless, mime: result.mimeType),
              let url = URL(string: result.streamUrl),
              ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
            throw MusicCatalogError.unavailableTrack
        }
        let song = await queueSong(for: ticket.videoId)
        let resolvedDuration = result.duration.flatMap { $0 > 0 ? TimeInterval($0) : nil }
            ?? (expectedDuration > 0 ? expectedDuration : nil)
        if let position, !InterruptedPlaybackPosition.valid(position, duration: resolvedDuration ?? 0) {
            throw MusicCatalogError.unavailableTrack
        }
        guard await MainActor.run(body: {
            NowPlaying.shared.ownsAddonRecovery(ticket)
                && PlayerController.shared.canRecoverAfterSourceFailure
        }) else { throw CancellationError() }
        await PlayerController.shared.play(
            url: result.streamUrl,
            title: song?.title,
            artist: song?.artistNamesDisplay,
            videoId: ticket.videoId,
            duration: resolvedDuration,
            artists: song?.artists ?? [],
            thumbnailUrl: song?.thumbnailUrl,
            losslessLabel: lossless,
            qualityLabel: badge,
            startAt: position ?? 0,
            intentGeneration: ticket.generation,
            sourceMIMEType: result.mimeType,
            isAtmos: result.audioQuality.lowercased().contains("atmos"),
            bypassSponsorBlock: true,
            addonRecoveryToken: ticket.token,
            confirmedSourceProvider: result.clientName,
            confirmedSourceQuality: result.audioQuality
        )
        let name = sourceName(for: result, videoId: ticket.videoId)
        return await MainActor.run {
            let np = NowPlaying.shared
            guard np.ownsAddonRecovery(ticket), PlayerController.shared.isApoloActive,
                  PlayerController.shared.currentVideoId == ticket.videoId else { return false }
            np.currentSourceName = name
            np.currentResult = result
            return true
        }
    }

    /// Resolve a video and start playback. Returns the result used, or throws.
    @discardableResult
    func resolveAndPlay(
        videoId: String,
        intent: Int? = nil
    ) async throws -> PlaybackResult {
        let intentGeneration: Int
        if let intent {
            intentGeneration = intent
        } else {
            intentGeneration = await MainActor.run { NowPlaying.shared.playbackGeneration }
        }
        try await requirePlaybackIntent(intentGeneration, videoId: videoId)
        PlaybackPerf.ensureStarted(generation: intentGeneration, trigger: "resolveAndPlay", videoId: videoId)
        PlaybackPerf.step(generation: intentGeneration, "playbackManagerEnter", videoId: videoId)
        Log.player.info(
            "PLAY_INTENT begin gen=\(intentGeneration) videoId=\(videoId)"
        )
        // Instant local downloads replace outgoing playback directly in `play()`.
        let localStart = PlaybackPerf.now()
        if let local = await playLocalFile(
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
                result = try await resolveAddon(videoId: videoId)
            } else if MusicPlaybackIdentity.isPodcast(videoId) {
                result = try await resolvePodcast(videoId: videoId)
            } else {
                result = try await resolveAudius(videoId: videoId)
            }
            let song = await queueSong(for: videoId)
            try await requirePlaybackIntent(intentGeneration, videoId: videoId)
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
                confirmedSourceProvider: result.clientName,
                confirmedSourceQuality: result.audioQuality
            )
            try await requirePlaybackIntent(intentGeneration, videoId: videoId)
            let externalSourceName = sourceName(for: result, videoId: videoId)
            await MainActor.run {
                guard PlaybackIntentGuard.owns(expectedGeneration: intentGeneration, expectedVideoId: videoId,
                    generation: NowPlaying.shared.playbackGeneration, videoId: NowPlaying.shared.videoId),
                    !Task.isCancelled else { return }
                NowPlaying.shared.currentSourceName = externalSourceName
                NowPlaying.shared.currentResult = result
            }
            scheduleUpgradePrefetch(videoId: videoId)
            return result
        }
        await MainActor.run { SponsorBlockIntegration.shared.warm(for: videoId) }

        // A prefetched lossless/high stream means the track can start right in
        // the better source instead of resolving YouTube first.
        if let recalled = try await recallCandidate(videoId: videoId, intent: intentGeneration) {
            guard await isCurrentIntent(intentGeneration), !Task.isCancelled else { throw CancellationError() }
            PlaybackPerf.step(generation: intentGeneration, "confirmedSourceRecall", videoId: videoId)
            defer { recalled.permit.revoke() }
            let played = try await playNetworkResult(recalled.result, videoId: videoId, intentGeneration: intentGeneration, recallPermit: recalled.permit)
            scheduleUpgradePrefetch(videoId: videoId)
            return played
        }
        guard await isCurrentIntent(intentGeneration), !Task.isCancelled else { throw CancellationError() }
        if let cached = cachedUpgrade(videoId: videoId) {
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
            if usable, cachedUpgrade(videoId: videoId)?.result.streamUrl == upgrade.streamUrl {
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
            invalidateFailedUpgrade(upgrade, for: videoId)
        }

        // Claude ed59c3d: a completed file is still useful after its URL expires.
        // E6.5.1a is deliberately limited to the existing High/Auto JioSaavn
        // policy; never replace a requested lossless/Atmos lookup with this.
        let preparedSong = await queueSong(for: videoId)
        if let song = preparedSong,
           song.contentKind != .episode, song.contentKind != .podcast,
           song.recordingPreference != .musicVideo, song.isVideo != true,
           !MusicPlaybackIdentity.isExternal(videoId),
           let local = await StreamPrebuffer.shared.completedResult(for: videoId),
           CompletedPrebufferPolicy.mayReuse(
               mode: SettingsStore.shared.activeStreamingMode.rawValue,
               hasAddonPreference: addonPreference != nil,
               prefers320: prefers320Lossy,
               client: local.result.clientName,
               quality: local.result.audioQuality,
               age: local.age
           ),
           let file = await StreamPrebuffer.shared.localURL(for: videoId, expectedSourceURL: local.result.streamUrl) {
            guard await isCurrentIntent(intentGeneration), !Task.isCancelled else { throw CancellationError() }
            if CompletedPrebufferPolicy.mayReuse(
                mode: SettingsStore.shared.activeStreamingMode.rawValue,
                hasAddonPreference: addonPreference != nil,
                prefers320: prefers320Lossy,
                client: local.result.clientName,
                quality: local.result.audioQuality,
                age: local.age
            ), FileManager.default.fileExists(atPath: file.path) {
                PlaybackPerf.step(
                    generation: intentGeneration, "prebufferedHit", videoId: videoId,
                    stepMs: 0, detail: "client=jiosaavn ageSec=\(Int(local.age))"
                )
                do {
                    try await playNetworkResult(local.result, videoId: videoId,
                                                intentGeneration: intentGeneration, completedLocalURL: file)
                    scheduleUpgradePrefetch(videoId: videoId)
                    return local.result
                } catch is CompletedPrebufferUnavailable {
                    // Cache changed before dispatch; resolve a fresh source below.
                }
            }
        }

        // Fast path: if YouTube's stream is already cached (and either no addon
        // cold probe is needed or mid-track upgrades can swap seamlessly later),
        // play immediately without pausing the outgoing track.
        let fastStartAllowed = addonPreference == nil
            || (SettingsStore.shared.upgradeDuringPlayback && allowsFastLossyStart)
        if fastStartAllowed, let cached = await StreamCache.shared.get(videoId: videoId) {
            if let upgrade = prefetchedUpgrade(videoId: videoId),
               Self.shouldPreferUpgrade(upgrade, over: cached) {
                await pauseOutgoingTrack(for: videoId, intentGeneration: intentGeneration)
                let verifyStart = PlaybackPerf.now()
                if await Self.verifyStream(upgrade.streamUrl),
                   cachedUpgrade(videoId: videoId)?.result.streamUrl == upgrade.streamUrl {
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
                invalidateFailedUpgrade(upgrade, for: videoId)
            }
            if allowsFastLossyStart,
               prefers320FastStart,
               let warmedHigh = searchWarmLossyCache[videoId],
               Date().timeIntervalSince(warmedHigh.at) < 240 {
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
            if allowsFastLossyStart, await StreamCache.shared.get(videoId: videoId) == nil {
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
                    videoId: videoId, seconds: budget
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
            _ = await ytWarmTask?.value
            Log.player.info(
                "SOURCE_FIRST unavailable videoId=\(videoId) tier=\(qualityMode.rawValue) tryingVerifiedYouTubeATV"
            )
        }

        // No addon preference: Auto/High still search the verified 320 pool
        // (JioSaavn / AAC 320) before YouTube, warming YouTube in parallel so
        // a JioSaavn miss doesn't pay a second full cold lookup afterwards.
        if addonPreference == nil, prefers320Lossy,
           await StreamCache.shared.get(videoId: videoId) == nil {
            let raceStart = PlaybackPerf.now()
            let warmTask = Task { [self] in
                _ = try? await self.resolve(videoId: videoId)
            }
            if let lossy = await resolveLossyBestWithinBudget(videoId: videoId, seconds: 0.65) {
                warmTask.cancel()
                PlaybackPerf.step(
                    generation: intentGeneration,
                    "lossyRaceWin",
                    videoId: videoId,
                    stepMs: PlaybackPerf.elapsedMs(since: raceStart),
                    detail: "client=\(lossy.clientName) bitrate=\(lossy.bitrate)"
                )
                guard await isCurrentIntent(intentGeneration) else { throw CancellationError() }
                if upgradeResultCache.count >= 100 {
                    upgradeResultCache.removeAll(keepingCapacity: true)
                }
                upgradeResultCache[videoId] = (lossy, Date())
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
            _ = await warmTask.value
            PlaybackPerf.step(
                generation: intentGeneration,
                "lossyMissAndWarmWait",
                videoId: videoId,
                stepMs: raceMs + PlaybackPerf.elapsedMs(since: warmWaitStart),
                detail: "raceMs=\(raceMs) extraWarmMs=\(PlaybackPerf.elapsedMs(since: warmWaitStart))"
            )
        }

        if let cached = await StreamCache.shared.get(videoId: videoId) {
            // A prefetched upgrade can still be better than the cached stream.
            if let upgrade = prefetchedUpgrade(videoId: videoId),
               Self.shouldPreferUpgrade(upgrade, over: cached) {
                if await Self.verifyStream(upgrade.streamUrl),
                   cachedUpgrade(videoId: videoId)?.result.streamUrl == upgrade.streamUrl {
                    try await playNetworkResult(upgrade, videoId: videoId, intentGeneration: intentGeneration)
                    scheduleUpgradePrefetch(videoId: videoId)
                    return upgrade
                }
                invalidateFailedUpgrade(upgrade, for: videoId)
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

        let key = playKey(
            videoId: videoId,
            intentGeneration: intentGeneration
        )
        if let existing = inflightResolutions[key] {
            let waitStart = PlaybackPerf.now()
            let result = try await existing.value
            PlaybackPerf.step(
                generation: intentGeneration,
                "joinedInflightResolve",
                videoId: videoId,
                stepMs: PlaybackPerf.elapsedMs(since: waitStart)
            )
            return result
        }

        let task = Task { [self] in
            do {
                return try await resolveAndPlayFromNetwork(
                    videoId: videoId,
                    intentGeneration: intentGeneration
                )
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try await self.requirePlaybackIntent(intentGeneration, videoId: videoId)
                // YouTube has no stream: JioSaavn/AAC can still cover it, even
                // in Standard/Low (only when YouTube failed).
                if self.lossySourcesAllowed,
                   let lossy = await self.resolveLossyBest(videoId: videoId) {
                    try await self.requirePlaybackIntent(intentGeneration, videoId: videoId)
                    guard self.lossySourcesAllowed, lossy.videoId == videoId else { throw error }
                    if self.upgradeResultCache.count >= 100 {
                        self.upgradeResultCache.removeAll(keepingCapacity: true)
                    }
                    self.upgradeResultCache[videoId] = (lossy, Date())
                    try await self.playNetworkResult(lossy, videoId: videoId, intentGeneration: intentGeneration)
                    self.scheduleUpgradePrefetch(videoId: videoId)
                    return lossy
                }
                throw error
            }
        }
        inflightResolutions[key] = task
        defer { clearInflight(key: key) }
        return try await task.value
    }

    /// Runs the client fallback chain for playback. Only called once per
    /// videoId by `resolveAndPlay`, which owns the in-flight dedup entry.
    private func resolveAndPlayFromNetwork(
        videoId: String,
        intentGeneration: Int
    ) async throws -> PlaybackResult {
        let ytStart = PlaybackPerf.now()
        var request = StreamResolveRequest.playback(videoId: videoId)
        request.options.audioQuality = SettingsStore.shared.effectiveAudioQuality
        let result = try await StreamFallback.resolveFirstValid(
            request,
            using: InnerTubeClient.apolloShared,
            providers: .apolloLive
        )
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
        if let upgrade = prefetchedUpgrade(videoId: videoId),
           Self.shouldPreferUpgrade(upgrade, over: result) {
            if await Self.verifyStream(upgrade.streamUrl),
                   cachedUpgrade(videoId: videoId)?.result.streamUrl == upgrade.streamUrl {
                try await playNetworkResult(upgrade, videoId: videoId, intentGeneration: intentGeneration)
                scheduleUpgradePrefetch(videoId: videoId)
                return upgrade
            }
            // Drop only the failed candidate, not a newer resolution.
            invalidateFailedUpgrade(upgrade, for: videoId)
        }
        let played = try await playNetworkResult(
            result, videoId: videoId, intentGeneration: intentGeneration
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
           Date().timeIntervalSince(cached.at) < (cached.videoId == nil ? 600 : 3_600) {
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
                let candidates = parsed.flatMap(\.items).compactMap { item -> SongItem? in
                    if case .song(let song) = item { return song }
                    return nil
                }
                let valid = candidates.filter { candidate in
                    candidate.videoId != videoId
                        && MusicRecordingSelectionPolicy.verifiedAlbumAudio(
                            wanted: .init(
                                title: song.title,
                                artist: artist,
                                album: song.album,
                                duration: song.duration,
                                originalWasVideo: song.isMusicVideo
                                    || MusicRecordingSelectionPolicy.isVideoRecording(
                                        result.musicVideoType
                                    )
                            ),
                            candidate: .init(
                                title: candidate.title,
                                artists: candidate.artists.map(\.name),
                                album: candidate.album,
                                duration: candidate.duration,
                                type: candidate.musicVideoType
                            )
                        )
                }
                // Sanitized lookup provenance: explain whether the source
                // failed to return song rows, ATV typing or identity checks.
                // Never log the search query, URLs, tokens or album titles.
                let typedATVCount = candidates.filter {
                    MusicRecordingSelectionPolicy.isStudioAudio($0.musicVideoType)
                }.count
                Log.player.info(
                    "MUSIC_MATCH candidateAudit selected=\(videoId) parsed=\(candidates.count) "
                        + "typedATV=\(typedATVCount) verified=\(valid.count)"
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
            if albumAudioMatchCache.count >= 100 {
                albumAudioMatchCache.removeAll(keepingCapacity: true)
            }
            albumAudioMatchCache[videoId] = (found, Date())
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
        completedLocalURL: URL? = nil,
        recallPermit: RecallDispatchPermit? = nil
    ) async throws -> PlaybackResult {
        let snapshot: (isCurrent: Bool, song: SongItem?) = await MainActor.run {
            let np = NowPlaying.shared
            guard np.playbackGeneration == intentGeneration else {
                return (false, nil)
            }
            return (true, np.queueSongs.first { $0.videoId == videoId })
        }
        guard snapshot.isCurrent, !Task.isCancelled else { throw CancellationError() }
        try await requirePlaybackIntent(intentGeneration, videoId: videoId)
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
        let localCheck: (url: URL?, required: Bool)
        if recallPermit != nil {
            // Only direct remote Qobuz enters strict recall. Do not discover
            // or wait for a local representation after a remote-only receipt.
            // Ordinary playback retains all existing prebuffer behavior.
            guard completedLocalURL == nil,
                  audioResult.clientName.lowercased() == "qobuz",
                  let remoteURL = StrictSourceProbe.validURL(audioResult.streamUrl),
                  !MusicRecordingSelectionPolicy.requiresLocalM4APrebuffer(
                      url: remoteURL, mimeType: audioResult.mimeType, clientName: audioResult.clientName),
                  !LocalAudioProxy.shouldProxyChunks(mimeType: audioResult.mimeType, remoteURL: remoteURL)
            else { throw RecallProbeRejected() }
            localCheck = (nil, false)
        } else if let completedLocalURL {
            // Never fall through to the expired remote URL from this path.
            guard completedLocalURL.isFileURL,
                  FileManager.default.fileExists(atPath: completedLocalURL.path),
                  audioResult.streamUrl == result.streamUrl,
                  CompletedPrebufferPolicy.mayReuse(
                      mode: SettingsStore.shared.activeStreamingMode.rawValue,
                      hasAddonPreference: addonPreference != nil,
                      prefers320: prefers320Lossy,
                      client: result.clientName, quality: result.audioQuality, age: 0
                  ) else { throw CompletedPrebufferUnavailable() }
            localCheck = (completedLocalURL, false)
        } else {
            localCheck = await localM4AURLIfRequired(
                for: videoId, result: audioResult, timeoutSeconds: 5.0, generation: intentGeneration
            )
        }
        guard await isCurrentIntent(intentGeneration), !Task.isCancelled else { throw CancellationError() }
        let prebufferedURL = localCheck.url
        let needsLocalM4A = localCheck.required
        if prebufferedURL == nil, needsLocalM4A {
            guard await isCurrentIntent(intentGeneration) else {
                throw CancellationError()
            }
        }
        var proxyInfo: (url: URL, warmedChunk0: Bool)?
        if prebufferedURL == nil,
           let remoteURL = URL(string: audioResult.streamUrl),
           LocalAudioProxy.shouldProxyChunks(mimeType: audioResult.mimeType, remoteURL: remoteURL) {
            proxyInfo = await LocalAudioProxy.shared.playbackURL(
                for: videoId,
                sourceURL: audioResult.streamUrl,
                mimeType: audioResult.mimeType
            )
        }
        let playbackURL = prebufferedURL?.absoluteString
            ?? proxyInfo?.url.absoluteString
            ?? audioResult.streamUrl
        let bypassApoloForExtensionlessM4A = prebufferedURL == nil && needsLocalM4A
        if recallPermit != nil {
            guard playbackURL == result.streamUrl, !bypassApoloForExtensionlessM4A,
                  audioResult.videoId == result.videoId,
                  audioResult.clientName == result.clientName,
                  audioResult.audioQuality == result.audioQuality,
                  let latest = cachedUpgrade(videoId: videoId), latest.age.isFinite, latest.age >= 0,
                  latest.result.streamUrl == result.streamUrl,
                  latest.result.clientName == result.clientName,
                  latest.result.audioQuality == result.audioQuality else { throw RecallProbeRejected() }
        }
        PlaybackPerf.step(
            generation: intentGeneration,
            "dispatchToPlayerController",
            videoId: videoId,
            detail: "client=\(audioResult.clientName) quality=\(Self.qualityLabel(audioResult) ?? audioResult.audioQuality) prebuffered=\(prebufferedURL != nil) proxy=\(proxyInfo?.warmedChunk0 == true ? "warm" : (proxyInfo != nil ? "cold" : "off"))"
        )
        try await requirePlaybackIntent(intentGeneration, videoId: videoId)
        let recallAccepted = await PlayerController.shared.play(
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
            bypassApolo: bypassApoloForExtensionlessM4A,
            intentGeneration: intentGeneration,
            sourceMIMEType: audioResult.mimeType,
            isAtmos: audioResult.audioQuality.lowercased().contains("atmos"),
            bypassSponsorBlock: externalSource
                || !SponsorBlockSkipPolicy.allowsSource(clientName: audioResult.clientName)
                || audioResult.videoId != videoId
                || queueSong?.contentKind == .episode
                || queueSong?.contentKind == .podcast,
            confirmedSourceProvider: audioResult.clientName,
            confirmedSourceQuality: audioResult.audioQuality,
            recallPermit: recallPermit
        )
        if recallPermit != nil {
            switch recallAccepted.recallAction {
            case .publish: break
            case .reject: throw RecallProbeRejected()
            case .stop: throw CancellationError()
            }
        }
        try await requirePlaybackIntent(intentGeneration, videoId: videoId)
        let sourceName = sourceName(for: audioResult, videoId: videoId)
        await MainActor.run {
            let np = NowPlaying.shared
            guard PlaybackIntentGuard.owns(expectedGeneration: intentGeneration, expectedVideoId: videoId,
                generation: np.playbackGeneration, videoId: np.videoId), !Task.isCancelled else { return }
            np.currentSourceName = sourceName
            np.currentResult = audioResult
        }
        let rowType = queueSong?.musicVideoType
        Task {
            await publishVideoAvailability(
                // Video mode still belongs to the user's original YouTube ID.
                // Only the audio stream is substituted with its album recording.
                result: result,
                videoId: videoId,
                rowType: rowType,
                intentGeneration: intentGeneration
            )
        }
        return audioResult
    }

    /// Lightly warms top visible Search songs without hitting lossless add-on `/stream`
    /// endpoints (preserves TorBox/addon cache politeness while eliminating cold Spotify/YouTube/JioSaavn delays on tap).
    func warmSearchCandidates(_ songs: [SongItem]) async {
        await warmCandidateList(songs, includeAddonAAC: false, warmAllStreams: false, maxStreamWarms: 3)
    }

    /// Warms top visible Home screen songs: resolves Spotify IDs for the first
    /// 8 tracks and pre-warms 320 kbps sources (plus local `.m4a` pre-buffers)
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
        // #5-#8 run Spotify ID lookup only (Search) or full stream warm (Home High).
        let tailTask = Task<[(String, PlaybackResult)?], Never> { [self] in
            guard !tailSongs.isEmpty else { return [] }
            if !warmAllStreams {
                await self.warmSpotifyOnly(tailSongs)
                return []
            }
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
                    guard let resolved = await Self.resolveSpotifyCandidate(song),
                          !Task.isCancelled,
                          allowLossyWarm else { return (index, nil) }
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

    private func warmSpotifyOnly(_ songs: [SongItem]) async {
        guard !songs.isEmpty else { return }
        await withTaskGroup(of: Void.self) { group in
            for song in songs {
                group.addTask {
                    _ = await Self.resolveSpotifyCandidate(song)
                }
            }
        }
    }

    private nonisolated static func resolveSpotifyCandidate(_ song: SongItem) async -> SongItem? {
        guard SpotifyCatalogID.isSpotify(song.videoId) else { return song }
        if let cached = await MainActor.run(body: {
            SpotifyAudioResolver.shared.cached(song.videoId)
        }) {
            return cached
        }
        return await SpotifyAudioResolver.shared.resolve(song)
    }

    private func warmHeadStreams(
        for song: SongItem,
        includeAddonAAC: Bool
    ) async -> PlaybackResult? {
        guard !Task.isCancelled else { return nil }
        let id = song.videoId
        guard !MusicPlaybackIdentity.isExternal(id) else { return nil }
        if let cached = cachedUpgrade(videoId: id), cached.age < 90 {
            return cached.result
        }
        async let _: () = warmSearchYouTube(for: song, videoId: id)
        if includeAddonAAC {
            return await resolveLossyBest(videoId: id, song: song)
        }
        return await warmSearchJioSaavn(for: song, videoId: id)
    }

    private func warmSearchJioSaavn(for song: SongItem, videoId: String) async -> PlaybackResult? {
        guard prefers320FastStart else { return nil }
        return await resolveJioSaavnFallback(videoId: videoId, song: song)
    }

    private func warmSearchYouTube(for song: SongItem, videoId: String) async {
        guard await StreamCache.shared.get(videoId: videoId) == nil else { return }
        _ = try? await resolve(videoId: videoId, song: song)
    }

    /// Pre-buffers a resolved upcoming track into local temp cache when
    /// higher-tier upgrades aren't active (Standard / Low mode).
    func warmPrebufferIfPrimary(videoId: String, result: PlaybackResult) async {
        guard addonPreference == nil && !prefers320Lossy,
              upgradeResultCache[videoId] == nil else { return }
        await StreamPrebuffer.shared.warm(videoId: videoId, result: result)
    }

    private func clearInflight(key: String) {
        inflightResolutions.removeValue(forKey: key)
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
        return song
    }

    /// Publishes video availability for a resolve result. The row type wins
    /// (resolve responses often omit it); unknown rows fall back to an
    /// authoritative lookup inside the shared availability check.
    private func publishVideoAvailability(
        result: PlaybackResult,
        videoId: String,
        rowType: String?,
        intentGeneration: Int
    ) async {
        guard await isCurrentIntent(intentGeneration) else { return }
        let type = result.musicVideoType ?? rowType
        let hasVideo = await VideoAvailability.shared.hasVideo(
            videoId: videoId, rowType: rowType, result: result, using: InnerTubeClient.apolloShared
        )
        await MainActor.run {
            guard NowPlaying.shared.playbackGeneration == intentGeneration else { return }
            NowPlaying.shared.updateVideoAvailability(musicVideoType: type, hasVideo: hasVideo)
        }
    }

    /// Resolves a playable video stream URL for video mode. Prefers a muxed
    /// (audio+video) stream; when the video offers none, falls back to an EDL
    /// that combines a DASH video-only stream with a separate audio stream.
    func resolveVideoStream(videoId: String) async throws -> String {
        var request = StreamResolveRequest(videoId: videoId)
        request.options.audioQuality = SettingsStore.shared.effectiveAudioQuality
        switch try await StreamFallback.resolveVideo(
            request,
            using: InnerTubeClient.apolloShared,
            providers: .apolloLive
        ) {
        case .muxed(let url):
            return url
        case .split(let videoURL, let audioURL, let duration):
            return StreamFallback.combineVideoAndAudio(
                videoURL: videoURL,
                audioURL: audioURL,
                duration: duration
            )
        case .hls(let url):
            return url
        }
    }

    /// Returns the muxed/video stream URL for video mode, preferring the cached one.
    func resolveMuxedURL(videoId: String) async throws -> String {
        if let cached = await StreamCache.shared.get(videoId: videoId),
           let muxed = cached.muxedStreamUrl {
            return muxed
        }
        return try await resolveVideoStream(videoId: videoId)
    }

    func resolveVideoOnlyURL(videoId: String) async throws -> String {
        let request = StreamResolveRequest(videoId: videoId)
        switch try await StreamFallback.resolveVideo(
            request,
            using: InnerTubeClient.apolloShared,
            providers: .apolloLive
        ) {
        case .muxed(let url):
            return url
        case .split(let videoURL, _, _):
            return videoURL
        case .hls(let url):
            return url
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
        song: SongItem? = nil
    ) async throws -> PlaybackResult {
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
        if SpotifyCatalogID.isSpotify(videoId) {
            guard let sourceSong = await songForResolve(videoId, fallback: song),
                  let resolved = await SpotifyAudioResolver.shared.resolve(sourceSong) else {
                throw MusicCatalogError.unavailableTrack
            }
            return try await resolve(
                videoId: resolved.videoId,
                preferredFormat: preferredFormat,
                forDownload: forDownload,
                downloadQuality: downloadQuality,
                song: resolved
            )
        }
        if !forDownload, let cached = await StreamCache.shared.get(videoId: videoId) {
            return cached
        }

        var quality = downloadQuality ?? SettingsStore.shared.downloadQuality
        // `.lossless` is for provider downloads (handled before this point);
        // YouTube itself must still resolve a lossy format.
        if quality == .lossless { quality = .high }
        let key = resolutionKey(videoId: videoId, forDownload: forDownload)
            + (forDownload ? ":\(quality.rawValue)" : "")
        if let existing = inflightResolutions[key] {
            return try await existing.value
        }

        let task = Task { [self] in
            try await resolveFromNetwork(videoId: videoId, preferredFormat: preferredFormat, forDownload: forDownload, downloadQuality: quality)
        }
        inflightResolutions[key] = task
        defer { clearInflight(key: key) }
        return try await task.value
    }

    private func resolveFromNetwork(videoId: String, preferredFormat: Format?, forDownload: Bool, downloadQuality: DownloadQuality) async throws -> PlaybackResult {
        var request = forDownload ? StreamResolveRequest.download(videoId: videoId) : .playback(videoId: videoId)
        request.options.preferredFormat = preferredFormat
        request.options.audioQuality = SettingsStore.shared.effectiveAudioQuality
        request.options.downloadQuality = downloadQuality
        return try await StreamFallback.resolveFirstValid(
            request,
            using: InnerTubeClient.apolloShared,
            providers: .apolloLive
        )
    }
}

// Keep provider-controlled text out of accepted-stream diagnostics.
enum AddonAcceptedStreamDiagnostic {
    static func message(_ stream: AddonStream, atmos: Bool, requested: Bool) -> String {
        "ADDON_STREAM lossless=\(stream.qualityTier.caseInsensitiveCompare("Lossless") == .orderedSame) hires=\(AddonStreamQualityPolicy.isHiRes(stream)) atmos=\(atmos) requested=\(requested)"
    }
}
