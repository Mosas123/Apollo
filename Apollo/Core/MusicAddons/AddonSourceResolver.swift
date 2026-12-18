import Foundation

/// Finds the best addon stream for a song from its metadata. Shared by playback
/// upgrades and lossless downloads, so both use identical matching.
enum AddonSourceResolver {
    struct Match: Sendable {
        let track: AddonTrack
        let stream: AddonStream
        // Only the lossy playback route sets this after validating the exact
        // media URL. Keep the original offer for expiry and recovery ownership.
        let verifiedURL: URL?

        init(track: AddonTrack, stream: AddonStream, verifiedURL: URL? = nil) {
            self.track = track
            self.stream = stream
            self.verifiedURL = verifiedURL
        }
    }

    private static func cacheKey(
        title: String,
        artist: String,
        album: String?,
        duration: Int?,
        isrc: String?,
        requireCD: Bool,
        preferAtmos: Bool,
        preferHiRes: Bool
    ) -> String {
        // Duration bucket: copies differ by a second or two, versions don't.
        let bucket = (duration ?? 0) / 5
        // Full labels and album edition go in the key; a cached
        // instrumental copy must NEVER be served to a vocal track.
        let components = [
            TextMatch.normalize(title),
            TextMatch.normalize(artist),
            TextMatch.normalize(album ?? ""),
            String(bucket),
            EclipseRecordingIdentity.cacheComponent(isrc),
            requireCD ? "cd" : "any",
            preferAtmos ? "atmos" : "",
            preferHiRes ? "hires" : ""
        ]
        return components.joined(separator: "|")
    }

    // A changed manifest, permission or enablement must not reuse a
    // previous resolved URL. Compare the full value, not just its stable key.
    @MainActor
    private static func configurationIsCurrent(_ snapshot: [MusicAddonInstallation], lossy: Bool) -> Bool {
        let current = Array(MusicAddonsStore.shared.enabledStremioInstallations.prefix(4))
        return snapshot == (lossy ? current.filter(\.audioCapabilities.aac320) : current)
    }

    private struct Criteria: Sendable {
        let title: String
        let artist: String
        let album: String?
        let duration: Int?
        let isExplicit: Bool
        let isrc: String?
        let queries: [String]
        let canonicalArtists: [String]?
        let canonicalID: String?
    }

#if PM01_CAPTURE
    private static func captureAddon(_ trace: PM01Capture.Trace?, criteria: Criteria,
        tracks: [AddonTrack], preferAtmos: Bool = true, preferHiRes: Bool = true,
        status: PM01Capture.Status = .returned) {
        guard let trace else { return }
        let source = PM01Capture.Metadata(id: trace.canonicalID, title: criteria.title,
            artists: criteria.canonicalArtists ?? [], creditForm: "parsedStructured",
            album: criteria.album, duration: criteria.duration, isrc: criteria.isrc, explicit: criteria.isExplicit)
        let rows = tracks.prefix(24).enumerated().map { index, track in
            let identity = Self.canonicalRejection(track, for: criteria)
            let quality = track.isAtmosOnly && !preferAtmos ? "atmosOnlyDisabled"
                : (track.isHiRes && !preferHiRes ? "hiResDisabled" : nil)
            let reason = criteria.canonicalArtists != nil ? identity : Self.candidateRejection(track, criteria: criteria,
                preferAtmos: preferAtmos, preferHiRes: preferHiRes)
            return PM01Capture.Row(index, PM01Capture.addon(track), reason: reason, eligible: reason == nil,
                                   identityEligible: identity == nil, identityReason: identity, qualityReason: quality)
        }
        PM01Capture.emit(trace, .parsed, status, source: source, rows: rows, totalRows: tracks.count)
    }
#endif

    private static func canonicalCreditCacheScope(_ criteria: Criteria) -> String {
        guard let artists = criteria.canonicalArtists else { return "" }
        // Length-prefixed components prevent joined-credit collisions.
        return "|canonical-v6:" + artists.map { name in
            "\(name.utf8.count):\(name)"
        }.joined(separator: "|")
    }

    /// Every addon entry point (search, album cache, lossless and AAC) must
    /// pass the same identity test before a URL or quality tier is considered.
    private static func canonicalRejection(_ track: AddonTrack, for criteria: Criteria) -> String? {
        guard MusicVersionPolicy.isCompatible(candidateTitle: track.title, requestedExplicit: criteria.isExplicit) else { return "explicit" }
        guard let artists = criteria.canonicalArtists else { return "identity" }
        return TextMatch.cataloguePlaybackRejection(
            wantedTitle:criteria.title,wantedArtists:artists,wantedAlbum:criteria.album,
            wantedDuration:criteria.duration,wantedISRC:criteria.isrc,candidateTitle:track.title,
            candidateArtists:[track.artist ?? ""],candidateAlbum:track.album,
            candidateDuration:track.durationSeconds,candidateISRC:track.isrc)
    }

    private static func verified(_ track: AddonTrack, for criteria: Criteria) -> Bool {
        if criteria.canonicalArtists != nil { return canonicalRejection(track, for: criteria) == nil }
        guard EclipseRecordingIdentity.allowsCandidate(wanted: criteria.isrc, candidate: track.isrc),
              MusicVersionPolicy.isCompatible(
            candidateTitle: track.title,
            requestedExplicit: criteria.isExplicit
        ) else { return false }
        return TextMatch.verifiedAudioSource(
            wantedTitle: criteria.title,
            wantedArtist: criteria.artist,
            wantedAlbum: criteria.album,
            wantedDuration: criteria.duration,
            candidateTitle: track.title,
            candidateArtist: track.artist,
            candidateAlbum: track.album,
            candidateDuration: track.durationSeconds
        )
    }

    private static func matchesEditionHint(_ track: AddonTrack, preferAtmos: Bool, preferHiRes: Bool) -> Bool {
        !(track.isAtmosOnly && !preferAtmos) && !(track.isHiRes && !preferHiRes)
    }

    private static func candidateRejection(
        _ track: AddonTrack, criteria: Criteria, preferAtmos: Bool, preferHiRes: Bool
    ) -> String? {
        if criteria.canonicalArtists != nil {
            return canonicalRejection(track, for: criteria)
        }
        // Noncanonical paths retain their previous metadata gate.
        if !matchesEditionHint(track, preferAtmos: preferAtmos, preferHiRes: preferHiRes) { return "quality" }
        return verified(track, for: criteria) ? nil : "identity"
    }

    /// Tries the healthiest addons first, two at a time, and only falls back to
    /// the rest when the first batch has no lossless answer. This keeps a single
    /// lookup to a handful of requests instead of querying every addon.
    @MainActor
    static func bestMatch(
        for song: SongItem,
        requireCD: Bool = false,
        preferAtmos: Bool = false,
        preferHiRes: Bool = false,
        priority: EclipseStreamGate.Priority = .normal
    ) async -> Match? {
        let installations = Array(MusicAddonsStore.shared.enabledStremioInstallations.prefix(4))
        guard !installations.isEmpty else { return nil }

        let revision = MusicAddonsStore.shared.configurationRevision
        let criteria = makeCriteria(for: song)
        let cacheKey = Self.cacheKey(
            title: song.title,
            artist: criteria.artist,
            album: song.album,
            duration: criteria.duration,
            isrc: criteria.isrc,
            requireCD: requireCD,
            preferAtmos: preferAtmos,
            preferHiRes: preferHiRes
        ) + "|config:" + String(revision) + Self.canonicalCreditCacheScope(criteria)
        let policy = AddonStreamQualityPolicy(
            mode: requireCD ? .cd : .lossless,
            preferHiRes: preferHiRes, preferAtmos: preferAtmos
        )
        if CatalogueRecoveryContext.attempt(for: song.videoId) == nil,
           let cached = await AddonMatchCache.shared.get(cacheKey),
           installations.contains(where: { $0.key == cached.track.installationKey }),
           Self.verified(cached.track, for: criteria),
           !cached.stream.isEncrypted,
           policy.accepts(cached.stream),
           !Task.isCancelled,
           revision == MusicAddonsStore.shared.configurationRevision,
           configurationIsCurrent(installations, lossy: false) {
            return cached
        }

        // Manual return to a recent canonical recording: the prior URL can
        // be expired, but its independently verified provider ID is still
        // usable to request a NEW stream. Never extend the URL's lifetime.
        if song.videoId.hasPrefix("deezer:track:"), song.catalogID == song.videoId,
           let track = await AddonMatchCache.shared.recentTrack(cacheKey),
           let installation = installations.first(where: { $0.key == track.installationKey }),
           Self.verified(track, for: criteria), !Task.isCancelled,
           configurationIsCurrent(installations, lossy: false),
           let client = try? MusicAddonClient(installation: installation),
           let (refreshed, _) = await resolveBest([track], in: client, requireCD: requireCD,
                preferAtmos: preferAtmos, preferHiRes: preferHiRes, priority: priority),
           refreshed.stream.isFresh(at: Date().addingTimeInterval(5)), !Task.isCancelled,
           revision == MusicAddonsStore.shared.configurationRevision,
           configurationIsCurrent(installations, lossy: false) {
            await AddonMatchCache.shared.store(refreshed, for: cacheKey)
            guard !Task.isCancelled, revision == MusicAddonsStore.shared.configurationRevision else { return nil }
            Log.player.info("CATALOGUE_AUDIO refreshedVerifiedAddonTrack")
#if PM01_CAPTURE
            Self.captureAddon(PM01Capture.trace(criteria.canonicalID, .addon, .carrier),
                criteria: criteria, tracks: [refreshed.track], status: .selected)
#endif
            return refreshed
        }
        guard !Task.isCancelled, revision == MusicAddonsStore.shared.configurationRevision,
              configurationIsCurrent(installations, lossy: false) else { return nil }
        let sorted = await orderedAvailableInstallations(from: installations)

        for start in stride(from: 0, to: sorted.count, by: 2) {
            let batch = Array(sorted[start..<min(start + 2, sorted.count)])
            if let match = await race(
                batch,
                criteria: criteria,
                requireCD: requireCD,
                preferAtmos: preferAtmos,
                preferHiRes: preferHiRes,
                priority: priority
            ) {
                guard !Task.isCancelled,
                      revision == MusicAddonsStore.shared.configurationRevision,
                      configurationIsCurrent(installations, lossy: false) else { return nil }
                await AddonMatchCache.shared.store(match, for: cacheKey)
                guard !Task.isCancelled,
                      revision == MusicAddonsStore.shared.configurationRevision else { return nil }
#if PM01_CAPTURE
                Self.captureAddon(PM01Capture.trace(criteria.canonicalID, .addon, .carrier),
                    criteria: criteria, tracks: [match.track], status: .selected)
#endif
                return match
            }
        }
        return nil
    }

    private static func makeCriteria(for song: SongItem) -> Criteria {
        // Keep explicit collaboration credits in one of the existing two
        // searches; a normalized title alone can surface only a solo version.
        let title = TextMatch.queryTitle(song.title)
        let exactTitle = song.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let artist = TextMatch.queryArtist(song.artists.first?.name ?? "")
        // Two searches race per addon: the specific one (artist + album +
        // title) and the fallback (artist + title) for addons whose search
        // chokes on the extra album words.
        let album = TextMatch.queryTitle(song.album ?? "")
        var queries: [String] = []
        let withAlbum = [artist, album, title].filter { !$0.isEmpty }.joined(separator: " ")
        let credited = exactTitle.range(of: #"(?i)\s*[\[(]\s*with\s+"#, options: .regularExpression) != nil
        let canonical = song.videoId.hasPrefix("deezer:track:") && song.catalogID == song.videoId
        let collaboration = canonical ? TextMatch.catalogueCollaborationQuery(title:song.title,artists:song.artists.map(\.name)) : nil
        let withoutAlbum = collaboration ?? [artist, credited ? exactTitle : title].filter { !$0.isEmpty }.joined(separator: " ")
        if !withAlbum.isEmpty { queries.append(withAlbum) }
        if !withoutAlbum.isEmpty, !queries.contains(withoutAlbum) { queries.append(withoutAlbum) }
        return Criteria(
            title: song.title,
            artist: artist,
            album: song.album,
            duration: song.duration > 0 ? song.duration : nil,
            isExplicit: song.isExplicit,
            isrc: EclipseRecordingIdentity.normalizedISRC(song.isrc),
            queries: queries,
            canonicalArtists: song.videoId.hasPrefix("deezer:track:") && song.catalogID == song.videoId
                ? song.artists.map(\.name) : nil,
            canonicalID: song.videoId.hasPrefix("deezer:track:") && song.catalogID == song.videoId ? song.videoId : nil
        )
    }

    private static func orderedAvailableInstallations(
        from installations: [MusicAddonInstallation]
    ) async -> [MusicAddonInstallation] {
        var available: [MusicAddonInstallation] = []
        var notRateLimited: [MusicAddonInstallation] = []
        for installation in installations {
            if await AddonHealth.shared.isRateLimited(installation.key) { continue }
            notRateLimited.append(installation)
            if await AddonHealth.shared.isCoolingDown(installation.key) { continue }
            available.append(installation)
        }
        // Soft health cooldown can be probed if everything is parked, but
        // never bypass a server's active 429 cooldown.
        if available.isEmpty { available = notRateLimited }
        let order = await AddonHealth.shared.ordered(available.map(\.key))
        return order.compactMap { key in available.first { $0.key == key } }
    }

    private static func race(
        _ installations: [MusicAddonInstallation],
        criteria: Criteria,
        requireCD: Bool,
        preferAtmos: Bool,
        preferHiRes: Bool,
        priority: EclipseStreamGate.Priority
    ) async -> Match? {
        let maxRank = preferAtmos ? 5 : (preferHiRes ? 4 : 3)
        guard !installations.isEmpty else { return nil }
        return await withTaskGroup(of: (String, (Match, Int)?, Double).self) { group in
            for installation in installations {
                group.addTask {
                    let started = CFAbsoluteTimeGetCurrent()
#if PM01_CAPTURE
                    let attemptTrace = PM01Capture.trace(criteria.canonicalID, .addon, .carrier)
                    let result = await PM01Capture.$current.withValue(attemptTrace) {
                        await bestMatch(in: installation, criteria: criteria, requireCD: requireCD,
                            preferAtmos: preferAtmos, preferHiRes: preferHiRes, priority: priority)
                    }
#else
                    let result = await bestMatch(
                        in: installation,
                        criteria: criteria,
                        requireCD: requireCD,
                        preferAtmos: preferAtmos,
                        preferHiRes: preferHiRes,
                        priority: priority
                    )
#endif
                    return (installation.key, result, CFAbsoluteTimeGetCurrent() - started)
                }
            }
            var best: (Match, Int)?
            for await (key, candidate, latency) in group {
                if let candidate {
                    await AddonHealth.shared.recordSuccess(key, latency: latency)
                    if best == nil || candidate.1 > best!.1 {
                        best = candidate
                    }
                    if candidate.1 == maxRank {
                        group.cancelAll()
                        break
                    }
                } else {
                    await AddonHealth.shared.recordMiss(key, latency: latency)
                }
            }
            return best?.0
        }
    }

    /// AAC 320 fallback: same metadata matching, but asks the addon for its
    /// lossy 320 copy. Used when no FLAC worked and JioSaavn may not have it.
    @MainActor
    static func bestLossyMatch(for song: SongItem, priority: EclipseStreamGate.Priority = .normal,
                               allowAnyLossy: Bool = false, verifyURL: @escaping @Sendable (URL) async -> URL?) async -> Match? {
        let installations = Array(MusicAddonsStore.shared.enabledStremioInstallations.prefix(4))
            .filter(\.audioCapabilities.aac320)
        guard !installations.isEmpty else { return nil }

        let revision = MusicAddonsStore.shared.configurationRevision
        let criteria = makeCriteria(for: song)
        let cacheKey = Self.cacheKey(
            title: song.title,
            artist: criteria.artist,
            album: song.album,
            duration: criteria.duration,
            isrc: criteria.isrc,
            requireCD: false,
            preferAtmos: false,
            preferHiRes: false
        ) + (allowAnyLossy ? "|auto-lossy|config:" : "|aac320|config:") + String(revision) + Self.canonicalCreditCacheScope(criteria)
        if CatalogueRecoveryContext.attempt(for: song.videoId) == nil,
           let cached = await AddonMatchCache.shared.get(cacheKey),
           installations.contains(where: { $0.key == cached.track.installationKey }),
           Self.verified(cached.track, for: criteria),
           (allowAnyLossy ? AddonStreamQualityPolicy.acceptsAutoLossy(cached.stream) :
                AddonStreamQualityPolicy.acceptsHighFallback(cached.stream)),
           !Task.isCancelled,
           revision == MusicAddonsStore.shared.configurationRevision,
           configurationIsCurrent(installations, lossy: true) {
            if let checked = await verifyLossyMatch(cached, verifyURL: verifyURL) {
                guard !Task.isCancelled, revision == MusicAddonsStore.shared.configurationRevision,
                      configurationIsCurrent(installations, lossy: true) else { return nil }
                return checked
            }
        }
        guard !Task.isCancelled, revision == MusicAddonsStore.shared.configurationRevision,
              configurationIsCurrent(installations, lossy: true) else { return nil }

        let sorted = await orderedAvailableInstallations(from: installations)
        return await withTaskGroup(of: (String, Match?, Double).self) { group in
            for installation in sorted {
                group.addTask {
                    let started = CFAbsoluteTimeGetCurrent()
#if PM01_CAPTURE
                    let attemptTrace = PM01Capture.trace(criteria.canonicalID, .addon, .carrier)
                    let match = await PM01Capture.$current.withValue(attemptTrace) {
                        await bestLossyMatch(in: installation, criteria: criteria, priority: priority, allowAnyLossy:allowAnyLossy, verifyURL: verifyURL)
                    }
#else
                    let match = await bestLossyMatch(in: installation, criteria: criteria, priority: priority, allowAnyLossy:allowAnyLossy, verifyURL: verifyURL)
#endif
                    return (installation.key, match, CFAbsoluteTimeGetCurrent() - started)
                }
            }
            for await (key, candidate, latency) in group {
                if let candidate {
                    await AddonHealth.shared.recordSuccess(key, latency: latency)
                    guard !Task.isCancelled,
                          revision == MusicAddonsStore.shared.configurationRevision,
                          configurationIsCurrent(installations, lossy: true) else {
                        group.cancelAll()
                        return nil
                    }
                    await AddonMatchCache.shared.store(candidate, for: cacheKey)
                    group.cancelAll()
                    guard !Task.isCancelled,
                          revision == MusicAddonsStore.shared.configurationRevision else { return nil }
#if PM01_CAPTURE
                    Self.captureAddon(PM01Capture.trace(criteria.canonicalID, .addon, .carrier),
                        criteria: criteria, tracks: [candidate.track], status: .selected)
#endif
                    return candidate
                }
                await AddonHealth.shared.recordMiss(key, latency: latency)
            }
            return nil
        }
    }

    private static func bestLossyMatch(
        in installation: MusicAddonInstallation,
        criteria: Criteria,
        priority: EclipseStreamGate.Priority,
        allowAnyLossy: Bool = false,
        verifyURL: @escaping @Sendable (URL) async -> URL?
    ) async -> Match? {
        guard !Task.isCancelled,
              let client = try? MusicAddonClient(installation: installation) else { return nil }
        // Use the same verified recording identity route as lossless playback.
        // Legacy Stremio and Eclipse search-only addons keep the text fallback.
#if PM01_CAPTURE
        let identityTrace = PM01Capture.trace(criteria.canonicalID, .addon, .identity)
        let resolved = await PM01Capture.$current.withValue(identityTrace) {
            await client.resolveIdentity(title: criteria.title, artist: criteria.artist,
                durationSeconds: criteria.duration, isrc: criteria.isrc)
        }
        Self.captureAddon(identityTrace, criteria: criteria, tracks: resolved.map { [$0] } ?? [],
                          status: Task.isCancelled ? .cancelled : (resolved == nil ? .noResult : .returned))
#else
        let resolved = await client.resolveIdentity(
            title: criteria.title,
            artist: criteria.artist,
            durationSeconds: criteria.duration,
            isrc: criteria.isrc
        )
#endif
        guard !Task.isCancelled else { return nil }
        if let resolved, Self.verified(resolved, for: criteria),
           TextMatch.cataloguePlaybackCodeRank(wanted:criteria.isrc,candidate:resolved.isrc) >= 0,
           let exact = await resolveLossy(resolved, in: client, priority: priority, allowAnyLossy:allowAnyLossy, verifyURL: verifyURL) {
            return exact
        }
        guard !Task.isCancelled else { return nil }
        var collected: [AddonTrack] = []
        await withTaskGroup(of: [AddonTrack].self) { group in
            for query in criteria.queries {
                group.addTask {
                    await candidates(
                        in: client,
                        query: query,
                        criteria: criteria,
                        preferAtmos: false,
                        preferHiRes: false,
                        requestedQuality: criteria.canonicalArtists == nil ? nil : .high
                    )
                }
            }
            for await list in group { collected.append(contentsOf: list) }
        }
        let deferred: AddonTrack? = resolved.flatMap { track in
            Self.verified(track, for: criteria) &&
                TextMatch.cataloguePlaybackCodeRank(wanted:criteria.isrc,candidate:track.isrc) < 0 ? track : nil
        }
        let remaining = collected.filter { track in
            guard let resolved, deferred == nil, Self.verified(resolved, for: criteria) else { return true }
            // resolveIdentity returns a candidate only for Eclipse, whose
            // /stream route is keyed by ID alone, not by type.
            return track.id != resolved.id
        }
        guard !Task.isCancelled else { return nil }
        var fallback = remaining + (deferred.map { [$0] } ?? [])
        if let preferred = await corroboratedLookupCandidate(fallback, in: client, criteria: criteria) {
            if let match = await resolveLossy(preferred, in: client, priority: priority, allowAnyLossy:allowAnyLossy, verifyURL: verifyURL) { return match }
            fallback.removeAll { $0.id == preferred.id }
        }
        guard !Task.isCancelled else { return nil }
        let unique = dedupe(fallback, preferAtmos: false, preferHiRes: false, wantedISRC: criteria.isrc, preserveProviderAlternates: criteria.canonicalArtists != nil)
        if criteria.canonicalArtists == nil {
            guard let top = unique.max(by: {
                score($0, criteria: criteria, preferAtmos: false, preferHiRes: false)
                    < score($1, criteria: criteria, preferAtmos: false, preferHiRes: false)
            }) else { return nil }
            return await resolveLossy(top, in: client, priority: priority, allowAnyLossy:allowAnyLossy, verifyURL: verifyURL)
        }
        let ranked = unique.sorted {
            score($0, criteria: criteria, preferAtmos: false, preferHiRes: false)
                > score($1, criteria: criteria, preferAtmos: false, preferHiRes: false)
        }
        for track in ranked.prefix(2) {
            guard !Task.isCancelled else { return nil }
            if let match = await resolveLossy(track, in: client, priority: priority, allowAnyLossy:allowAnyLossy, verifyURL: verifyURL) { return match }
        }
        return nil
    }

    private static func acceptsRecoveryStream(_ stream: AddonStream) -> Bool {
        guard let recovery = CatalogueRecoveryContext.current else { return true }
        if case .url(let url) = stream.kind { return !recovery.rejects(url.absoluteString) }
        return true
    }

    private static func resolveLossy(
        _ track: AddonTrack,
        in client: MusicAddonClient,
        priority: EclipseStreamGate.Priority,
        allowAnyLossy: Bool,
        verifyURL: @Sendable (URL) async -> URL?
    ) async -> Match? {
        guard !Task.isCancelled else { return nil }
        let stream = try? await client.resolveStream(
                  type: track.type,
                  id: track.id,
                  preferAtmos: false,
                  quality: .high,
                  allowHiRes: false,
                  priority: priority
              )
        guard let stream, !Task.isCancelled,
              acceptsRecoveryStream(stream),
              (allowAnyLossy ? AddonStreamQualityPolicy.acceptsAutoLossy(stream) :
                 AddonStreamQualityPolicy.acceptsHighFallback(stream)) else {
            let reason: String
            if Task.isCancelled { reason = "cancelled" }
            else if let stream {
                if !acceptsRecoveryStream(stream) { reason = "recoveryURL" }
                else if stream.isEncrypted { reason = "encrypted" }
                else if AddonStreamQualityPolicy.isAtmos(stream) { reason = "atmosExcluded" }
                else if AddonStreamQualityPolicy.isHiRes(stream) { reason = "hiResExcluded" }
                else if AddonStreamQualityPolicy.isDeclaredLossless(stream) || stream.mimeType.lowercased().contains("flac") { reason = "losslessExcluded" }
                else { reason = "lossyTierRejected" }
            } else { reason = "streamUnavailable" }
            Log.player.info("CATALOGUE_AUDIO addonCarrier rejected reason=\(reason)")
#if PM01_CAPTURE
            if let trace = PM01Capture.current {
                PM01Capture.emit(trace, .outcome, Task.isCancelled ? .cancelled : .unavailable,
                                 rows: [.init(0, PM01Capture.addon(track), reason:
                                    Task.isCancelled ? "cancelled" : (stream == nil ? "streamUnavailable" : "qualityRejected"),
                                    stream: stream.map { PM01Capture.offer($0, requested: .high) })])
            }
#endif
            return nil
        }
#if PM01_CAPTURE
        if let trace = PM01Capture.current {
            PM01Capture.emit(trace, .outcome, .returned, rows: [.init(0, PM01Capture.addon(track),
                                 stream: PM01Capture.offer(stream, requested: .high))])
        }
#endif
        return await verifyLossyMatch(Match(track: track, stream: stream), verifyURL: verifyURL)
    }

    /// Evaluate reachability BEFORE publishing a provider winner or cancelling
    /// alternate installations. A stale cache hit must also pass this check.
    private static func verifyLossyMatch(_ match: Match, verifyURL: @Sendable (URL) async -> URL?) async -> Match? {
        guard !Task.isCancelled, case .url(let original) = match.stream.kind,
              match.stream.isFresh(at: Date().addingTimeInterval(5)),
              acceptsRecoveryStream(match.stream),
              match.stream.mimeType.lowercased().hasPrefix("audio/") ||
                  match.stream.mimeType.lowercased().hasPrefix("application/ogg") else {
            Log.player.info("CATALOGUE_AUDIO addonCarrier rejected reason=offerInvalid")
            return nil
        }
        guard let final = await verifyURL(original), !Task.isCancelled,
              match.stream.isFresh(at: Date().addingTimeInterval(5)),
              ["http", "https"].contains(final.scheme?.lowercased() ?? ""),
              let host = final.host, !host.isEmpty, final.user == nil, final.password == nil, final.fragment == nil,
              CatalogueRecoveryContext.current?.rejects(final.absoluteString) != true else {
            Log.player.info("CATALOGUE_AUDIO addonCarrier rejected reason=urlVerificationFailed")
            return nil
        }
        return Match(track: match.track, stream: match.stream, verifiedURL: final)
    }

    /// Collects candidates for one addon (both queries + the album route) in
    /// parallel, then dedupes and resolves only the best few.
    private static func bestMatch(
        in installation: MusicAddonInstallation,
        criteria: Criteria,
        requireCD: Bool,
        preferAtmos: Bool,
        preferHiRes: Bool,
        priority: EclipseStreamGate.Priority
    ) async -> (Match, Int)? {
        guard let client = try? MusicAddonClient(installation: installation) else { return nil }
        // The official Eclipse /resolve endpoint matches the recording
        // before expensive text queries, and also supports addons with no
        // /search route. Keep Apollo's independent metadata verification:
        // a provider response alone must never silently switch editions.
#if PM01_CAPTURE
        let identityTrace = PM01Capture.trace(criteria.canonicalID, .addon, .identity)
        let resolved = await PM01Capture.$current.withValue(identityTrace) {
            await client.resolveIdentity(title: criteria.title, artist: criteria.artist,
                durationSeconds: criteria.duration, isrc: criteria.isrc)
        }
        Self.captureAddon(identityTrace, criteria: criteria, tracks: resolved.map { [$0] } ?? [],
                          status: Task.isCancelled ? .cancelled : (resolved == nil ? .noResult : .returned))
#else
        let resolved = await client.resolveIdentity(
            title: criteria.title,
            artist: criteria.artist,
            durationSeconds: criteria.duration,
            isrc: criteria.isrc
        )
#endif
        guard !Task.isCancelled else { return nil }
        if let resolved, Self.verified(resolved, for: criteria),
           TextMatch.cataloguePlaybackCodeRank(wanted:criteria.isrc,candidate:resolved.isrc) >= 0,
           let exact = await resolveBest(
               [resolved],
               in: client,
               requireCD: requireCD,
               preferAtmos: preferAtmos,
               preferHiRes: preferHiRes,
               priority: priority
           ) {
            return exact
        }

        guard !Task.isCancelled else { return nil }
        let hasAlbum = !(criteria.album ?? "").isEmpty
        let searchPolicy = AddonStreamQualityPolicy(mode: requireCD ? .cd : .lossless,
            preferHiRes: preferHiRes, preferAtmos: preferAtmos)
        let requestedQuality: AddonStreamQuality? = criteria.canonicalArtists == nil ? nil : searchPolicy.requestedQuality

        var collected: [AddonTrack] = []
        // Album index: the first track of an album pays one album lookup; the
        // rest of the queue matches against that list with no extra searches.
        var usedAlbumIndex = false
        if let album = criteria.album, hasAlbum,
           let cached = await AddonAlbumCache.shared.get(
               Self.albumKey(installationKey: installation.cacheNamespace, artist: criteria.artist, album: album)
           ), !cached.isEmpty {
#if PM01_CAPTURE
            Self.captureAddon(PM01Capture.trace(criteria.canonicalID, .addon, .albumCache),
                criteria: criteria, tracks: cached, preferAtmos: preferAtmos, preferHiRes: preferHiRes, status: .cacheHit)
#endif
            let filtered = Self.filterAlbumTracks(
                cached,
                criteria: criteria,
                preferAtmos: preferAtmos,
                preferHiRes: preferHiRes
            )
            if !filtered.isEmpty {
                collected = filtered
                // A cached advanced-only hint is not enough to skip the tier-specific searches.
                // Preserve the verified row as a reserve without re-fetching the cached album.
                usedAlbumIndex = criteria.canonicalArtists == nil || filtered.contains {
                    Self.matchesEditionHint($0, preferAtmos: searchPolicy.allowAtmos, preferHiRes: searchPolicy.allowHiRes)
                }
            }
        }

        if !usedAlbumIndex {
            await withTaskGroup(of: [AddonTrack].self) { group in
                for query in criteria.queries {
                    group.addTask {
                        await candidates(
                            in: client,
                            query: query,
                            criteria: criteria,
                            preferAtmos: preferAtmos,
                            preferHiRes: preferHiRes,
                            requestedQuality: requestedQuality
                        )
                    }
                }
                if hasAlbum, collected.isEmpty {
                    group.addTask {
                        await albumCandidates(
                            in: client,
                            installationKey: installation.cacheNamespace,
                            criteria: criteria,
                            preferAtmos: preferAtmos,
                            preferHiRes: preferHiRes
                        )
                    }
                }
                for await list in group {
                    collected.append(contentsOf: list)
                }
            }
        }

        guard !Task.isCancelled else { return nil }
        if let resolved, Self.verified(resolved, for: criteria) {
            if TextMatch.cataloguePlaybackCodeRank(wanted:criteria.isrc,candidate:resolved.isrc) < 0 {
                collected.append(resolved)
            } else {
                collected.removeAll { $0.id == resolved.id }
            }
        }
        var remainingStreamAttempts = 2
        if let preferred = await corroboratedLookupCandidate(collected, in: client, criteria: criteria) {
            remainingStreamAttempts -= 1
            if let match = await resolveBest(
                [preferred], in: client, requireCD: requireCD,
                preferAtmos: preferAtmos, preferHiRes: preferHiRes, priority: priority
            ) { return match }
            collected.removeAll { $0.id == preferred.id }
        }
        guard !Task.isCancelled else { return nil }
        let unique = dedupe(collected, preferAtmos: preferAtmos, preferHiRes: preferHiRes, wantedISRC: criteria.isrc, preserveProviderAlternates: criteria.canonicalArtists != nil)
        guard !unique.isEmpty else { return nil }
        let ranked = unique
            .sorted {
                score($0, criteria: criteria, preferAtmos: preferAtmos, preferHiRes: preferHiRes)
                    > score($1, criteria: criteria, preferAtmos: preferAtmos, preferHiRes: preferHiRes)
            }
            .prefix(remainingStreamAttempts)
        return await resolveBest(
            ranked,
            in: client,
            requireCD: requireCD,
            preferAtmos: preferAtmos,
            preferHiRes: preferHiRes,
            priority: priority
        )
    }

    /// Consult the optional ID-only route only for multiple distinct,
    /// independently verified candidates. Never synthesize a track from it.
    private static func corroboratedLookupCandidate(
        _ tracks: [AddonTrack], in client: MusicAddonClient, criteria: Criteria
    ) async -> AddonTrack? {
        guard !Task.isCancelled else { return nil }
        let eligible = tracks.filter {
            Self.verified($0, for: criteria) &&
                TextMatch.cataloguePlaybackCodeRank(wanted:criteria.isrc,candidate:$0.isrc) >= 0
        }
        guard !eligible.contains(where: { positiveISRC($0, wanted: criteria.isrc) }) else { return nil }
        var seen = Set<String>()
        let verified = eligible.filter { seen.insert($0.id).inserted }
        guard EclipseRecordingIdentity.shouldLookupRecordingID(
            wanted: criteria.isrc, candidateCodes: verified.map(\.isrc)
        ), let id = await client.lookupRecordingID(isrc: criteria.isrc),
           !Task.isCancelled else { return nil }
        let matched = verified.first {
            EclipseRecordingIdentity.corroboratesLookupID(
                id, candidateID: $0.id, verified: Self.verified($0, for: criteria)
            )
        }
#if PM01_CAPTURE
        Self.captureAddon(PM01Capture.trace(criteria.canonicalID, .addon, .lookup),
            criteria: criteria, tracks: matched.map { [$0] } ?? [], status: matched == nil ? .noResult : .selected)
#endif
        return matched
    }

    /// Text search results that pass the hard metadata filters.
    private static func candidates(
        in client: MusicAddonClient,
        query: String,
        criteria: Criteria,
        preferAtmos: Bool,
        preferHiRes: Bool,
        requestedQuality: AddonStreamQuality?
    ) async -> [AddonTrack] {
#if PM01_CAPTURE
        let trace = PM01Capture.trace(criteria.canonicalID, .addon, .search,
                                     queryIndex: criteria.queries.firstIndex(of: query))
        let result = try? await PM01Capture.$current.withValue(trace) {
            try await client.search(query, limit: 20, requestedQuality: requestedQuality)
        }
        guard let found = result else {
            Self.captureAddon(trace, criteria: criteria, tracks: [],
                              status: Task.isCancelled ? .cancelled : .requestFailed)
            if let id = criteria.canonicalID { Log.player.info("CATALOGUE_AUDIO addonSearch id=\(id) failed") }
            return []
        }
        Self.captureAddon(trace, criteria: criteria, tracks: found, preferAtmos: preferAtmos, preferHiRes: preferHiRes)
#else
        guard let found = try? await client.search(query, limit: 20, requestedQuality: requestedQuality) else {
            if let id = criteria.canonicalID { Log.player.info("CATALOGUE_AUDIO addonSearch id=\(id) failed") }
            return []
        }
#endif
        var reasons: [String: Int] = [:]
        let accepted = found.filter { track in
            if let reason = Self.candidateRejection(track, criteria: criteria,
                preferAtmos: preferAtmos, preferHiRes: preferHiRes) {
                // Preserve legacy identity counters; canonical logs report the actual gate.
                if criteria.canonicalArtists != nil || reason == "quality" {
                    reasons[reason, default: 0] += 1
                }
                return false
            }
            return true
        }
        if let id = criteria.canonicalID {
            let rejected = reasons.keys.sorted().map { "\($0):\(reasons[$0, default: 0])" }.joined(separator: ",")
            Log.player.info("CATALOGUE_AUDIO addonSearch id=\(id) rows=\(found.count) verified=\(accepted.count) rejected=\(rejected)")
        }
        return accepted
    }

    /// Exact route: find the album and list its tracks, preferring the exact
    /// duration. Cap of the addon itself is 20 tracks.
    private static func albumCandidates(
        in client: MusicAddonClient,
        installationKey: String,
        criteria: Criteria,
        preferAtmos: Bool,
        preferHiRes: Bool
    ) async -> [AddonTrack] {
        guard let albumName = criteria.album, !albumName.isEmpty else { return [] }
        let key = Self.albumKey(
            installationKey: installationKey,
            artist: criteria.artist,
            album: albumName
        )
        if let cached = await AddonAlbumCache.shared.get(key), !cached.isEmpty {
#if PM01_CAPTURE
            Self.captureAddon(PM01Capture.trace(criteria.canonicalID, .addon, .albumCache),
                criteria: criteria, tracks: cached, preferAtmos: preferAtmos, preferHiRes: preferHiRes, status: .cacheHit)
#endif
            return Self.filterAlbumTracks(
                cached,
                criteria: criteria,
                preferAtmos: preferAtmos,
                preferHiRes: preferHiRes
            )
        }
        let query = [criteria.artist, TextMatch.queryTitle(albumName)]
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard !query.isEmpty,
              let albums = try? await client.searchAlbums(query, limit: 8),
              !albums.isEmpty else { return [] }

        let byArtist = albums.first { album in
            guard TextMatch.albumsMatch(album.title, albumName) else { return false }
            guard let albumArtist = album.artist, !albumArtist.isEmpty, !criteria.artist.isEmpty else {
                return true
            }
            return TextMatch.artistsMatch(albumArtist, criteria.artist)
        }
#if PM01_CAPTURE
        guard let album = byArtist ?? albums.first(where: { TextMatch.albumsMatch($0.title, albumName) }) else { return [] }
        let trace = PM01Capture.trace(criteria.canonicalID, .addon, .album)
        let result = try? await PM01Capture.$current.withValue(trace) { try await client.albumTracks(id: album.id) }
        Self.captureAddon(trace, criteria: criteria, tracks: result ?? [], preferAtmos: preferAtmos, preferHiRes: preferHiRes,
                          status: Task.isCancelled ? .cancelled : (result == nil ? .requestFailed : .returned))
        guard let tracks = result, !tracks.isEmpty else { return [] }
#else
        guard let album = byArtist ?? albums.first(where: { TextMatch.albumsMatch($0.title, albumName) }),
              let tracks = try? await client.albumTracks(id: album.id),
              !tracks.isEmpty else { return [] }
#endif

        await AddonAlbumCache.shared.store(tracks, for: key)
        return Self.filterAlbumTracks(
            tracks,
            criteria: criteria,
            preferAtmos: preferAtmos,
            preferHiRes: preferHiRes
        )
    }

    private static func filterAlbumTracks(
        _ tracks: [AddonTrack],
        criteria: Criteria,
        preferAtmos: Bool,
        preferHiRes: Bool
    ) -> [AddonTrack] {
        return tracks.filter { track in
            Self.candidateRejection(track, criteria: criteria,
                preferAtmos: preferAtmos, preferHiRes: preferHiRes) == nil
        }
    }

    private static func albumKey(installationKey: String, artist: String, album: String) -> String {
        // Album edition is part of identity, not just a search hint.
        let name = TextMatch.normalize(album)
        return "\(installationKey)|\(TextMatch.normalize(artist))|\(name)"
    }

    /// Resolves the given candidates in order and returns the best tier found.
    private static func resolveBest<C: Collection>(
        _ tracks: C,
        in client: MusicAddonClient,
        requireCD: Bool,
        preferAtmos: Bool,
        preferHiRes: Bool,
        priority: EclipseStreamGate.Priority
    ) async -> (Match, Int)? where C.Element == AddonTrack {
        // Resolving an Eclipse/NullBeat id makes the provider start caching a
        // torrent, so a second successful /stream for another edition of the
        // same song costs the user a duplicate download. Candidates are already
        // metadata-verified and de-duplicated by recording, so stop at the
        // first acceptable stream; only try the next candidate when this one
        // fails, is encrypted or is outside the user's quality limits.
        for track in tracks {
            guard !Task.isCancelled else { return nil }
            let policy = AddonStreamQualityPolicy(
                mode: requireCD ? .cd : .lossless,
                preferHiRes: preferHiRes, preferAtmos: preferAtmos
            )
            let stream = try? await client.resolveStream(
                      type: track.type,
                      id: track.id,
                      preferAtmos: policy.allowAtmos,
                      quality: policy.requestedQuality,
                      allowHiRes: policy.allowHiRes,
                      requireLossless: true,
                      priority: priority
                  )
            guard let stream, !Task.isCancelled, !stream.isEncrypted, acceptsRecoveryStream(stream), policy.accepts(stream) else {
#if PM01_CAPTURE
                if let trace = PM01Capture.current {
                    PM01Capture.emit(trace, .outcome, Task.isCancelled ? .cancelled : .unavailable,
                                     rows: [.init(0, PM01Capture.addon(track), reason:
                                        Task.isCancelled ? "cancelled" : (stream == nil ? "streamUnavailable" : "qualityOrEncryptionRejected"),
                                        stream: stream.map { PM01Capture.offer($0, requested: policy.requestedQuality) })])
                }
#endif
                continue
            }
#if PM01_CAPTURE
            if let trace = PM01Capture.current {
                PM01Capture.emit(trace, .outcome, .bound, rows: [.init(0, PM01Capture.addon(track),
                                     stream: PM01Capture.offer(stream, requested: policy.requestedQuality))])
            }
#endif
            return (Match(track: track, stream: stream), policy.rank(stream))
        }
        return nil
    }

    /// One candidate per recording. NullBeat publishes several ids for the
    /// same song (album, single, Atmos master); resolving two of them makes
    /// TorBox cache two torrents for one playback. Keep the edition that best
    /// matches the active opt-ins, and the first seen when tied.
    private static func dedupe(
        _ tracks: [AddonTrack],
        preferAtmos: Bool,
        preferHiRes: Bool,
        wantedISRC: String?,
        preserveProviderAlternates: Bool = false
    ) -> [AddonTrack] {
        // Same-code, absent-code, conflicting-code tiers survive dedup.
        func codeRank(_ track: AddonTrack) -> Int {
            TextMatch.cataloguePlaybackCodeRank(wanted:wantedISRC,candidate:track.isrc)
        }
        let ordered = tracks.filter { codeRank($0) > 0 }
            + tracks.filter { codeRank($0) == 0 }
            + tracks.filter { codeRank($0) < 0 }
        var seenIDs = Set<String>()
        if preserveProviderAlternates {
            // Distinct provider IDs can expose different playable carriers.
            // Retain them within the existing bounded stream-attempt budget.
            return ordered.filter { seenIDs.insert($0.id).inserted }
        }
        var byRecording: [String: AddonTrack] = [:]
        var order: [String] = []
        for track in ordered {
            guard seenIDs.insert(track.id).inserted else { continue }
            let key = recordingKey(track)
            if let existing = byRecording[key] {
                let evidence = codeRank(track)
                let existingEvidence = codeRank(existing)
                if evidence > existingEvidence ||
                    (evidence == existingEvidence &&
                     editionPriority(track, preferAtmos: preferAtmos, preferHiRes: preferHiRes)
                        > editionPriority(existing, preferAtmos: preferAtmos, preferHiRes: preferHiRes)) {
                    byRecording[key] = track
                }
            } else {
                byRecording[key] = track
                order.append(key)
            }
        }
        return order.compactMap { byRecording[$0] }
    }

    private static func positiveISRC(_ track: AddonTrack, wanted: String?) -> Bool {
        guard let wanted = EclipseRecordingIdentity.normalizedISRC(wanted) else { return false }
        return EclipseRecordingIdentity.normalizedISRC(track.isrc) == wanted
    }

    private static func recordingKey(_ track: AddonTrack) -> String {
        let title = TextMatch.normalize(track.title)
        let artist = TextMatch.normalize(track.artist ?? "")
        // Bucket to two seconds so providers that disagree by one still merge.
        let duration = track.durationSeconds.map { String(($0 + 1) / 2) } ?? ""
        return "\(title)|\(artist)|\(duration)"
    }

    private static func editionPriority(
        _ track: AddonTrack,
        preferAtmos: Bool,
        preferHiRes: Bool
    ) -> Int {
        var priority = 0
        if preferAtmos, track.isAtmos { priority += 4 }
        if preferHiRes, track.isHiRes { priority += 2 }
        if !preferHiRes, !track.isHiRes { priority += 1 }
        return priority
    }

    /// Higher is a better metadata match: exact title, album, duration and
    /// artist. Used to decide which candidates are worth resolving.
    private static func score(
        _ track: AddonTrack,
        criteria: Criteria,
        preferAtmos: Bool,
        preferHiRes: Bool
    ) -> Int {
        // Canonical identity rank precedes edition quality preferences.
        if criteria.canonicalArtists != nil {
            return TextMatch.cataloguePlaybackRank(wantedTitle:criteria.title,wantedAlbum:criteria.album,
                wantedDuration:criteria.duration,wantedISRC:criteria.isrc,candidateTitle:track.title,
                candidateAlbum:track.album,candidateDuration:track.durationSeconds,candidateISRC:track.isrc,
                wantedArtists:criteria.canonicalArtists ?? [],candidateArtists:[track.artist ?? ""]) * 20
                + (preferAtmos && track.isAtmos ? 10 : 0) + (preferHiRes && track.isHiRes ? 8 : 0)
                - (!preferAtmos && track.isAtmosOnly ? 10 : 0) - (!preferHiRes && track.isHiRes ? 8 : 0)
        }
        var score = positiveISRC(track, wanted: criteria.isrc) ? 200 : 0
        if preferAtmos, track.isAtmos { score += 10 }
        if preferHiRes, track.isHiRes { score += 8 }
        let wanted = TextMatch.normalizeTitle(criteria.title)
        let found = TextMatch.normalizeTitle(track.title)
        if !wanted.isEmpty, wanted == found { score += 60 }
        if let album = criteria.album, !album.isEmpty,
           let trackAlbum = track.album, !trackAlbum.isEmpty,
           TextMatch.albumsMatch(trackAlbum, album) {
            score += 25
        }
        if let duration = criteria.duration, let trackDuration = track.durationSeconds, trackDuration > 0 {
            let diff = abs(trackDuration - duration)
            if diff <= 2 { score += 25 } else if diff <= 6 { score += 15 } else if diff <= 20 { score += 5 }
        }
        if let artist = track.artist, !artist.isEmpty, !criteria.artist.isEmpty,
           TextMatch.artistsMatch(artist, criteria.artist) {
            score += 20
        }
        return score
    }
}


/// Short-lived resolved matches so a replay/download doesn't search again.
actor AddonMatchCache {
    static let shared = AddonMatchCache()

    private struct Entry {
        let match: AddonSourceResolver.Match
        let at: ContinuousClock.Instant
    }

    private var entries: [String: Entry] = [:]
    // Metadata only: a short replay window, with the same policy/config key.
    // No expired stream URL is exposed through this dictionary.
    private struct RecentTrack {
        let track: AddonTrack
        let at: ContinuousClock.Instant
    }
    private var recentTracks: [String: RecentTrack] = [:]
    private let trackTTL: Duration = .seconds(600)
    private let ttl: Duration = .seconds(240)
    private let maxEntries = 200

    // Exact carrier URL only; retain verified recording metadata and other matches.
    func removeFailedURL(_ failedURL: String) {
        entries = entries.filter { _, entry in
            guard case .url(let url) = entry.match.stream.kind else { return true }
            return url.absoluteString != failedURL && entry.match.verifiedURL?.absoluteString != failedURL
        }
    }

    func recentTrack(_ key: String, monotonicNow: ContinuousClock.Instant = ContinuousClock().now) -> AddonTrack? {
        guard let entry = recentTracks[key] else { return nil }
        let age = entry.at.duration(to: monotonicNow)
        guard age >= .zero, age < trackTTL else { recentTracks[key] = nil; return nil }
        return entry.track
    }

    func get(_ key: String, now: Date = Date(),
             monotonicNow: ContinuousClock.Instant = ContinuousClock().now) -> AddonSourceResolver.Match? {
        guard let entry = entries[key] else { return nil }
        let age = entry.at.duration(to: monotonicNow)
        guard age >= .zero, age < ttl, entry.match.stream.isFresh(at: now.addingTimeInterval(5)) else {
            entries[key] = nil
            return nil
        }
        return entry.match
    }

    func store(_ match: AddonSourceResolver.Match, for key: String,
               now: Date = Date(), monotonicNow: ContinuousClock.Instant = ContinuousClock().now) {
        guard !match.stream.isEncrypted, match.stream.isFresh(at: now.addingTimeInterval(5)) else { return }
        entries = entries.filter { _, entry in
            let age = entry.at.duration(to: monotonicNow)
            return age >= .zero && age < ttl && entry.match.stream.isFresh(at: now.addingTimeInterval(5))
        }
        if entries[key] == nil, entries.count >= maxEntries,
           let oldest = entries.min(by: { $0.value.at < $1.value.at }) {
            entries[oldest.key] = nil
        }
        entries[key] = Entry(match: match, at: monotonicNow)
        recentTracks = recentTracks.filter { _, entry in
            let age = entry.at.duration(to: monotonicNow)
            return age >= .zero && age < trackTTL
        }
        if recentTracks[key] == nil, recentTracks.count >= maxEntries,
           let oldest = recentTracks.min(by: { $0.value.at < $1.value.at }) {
            recentTracks[oldest.key] = nil
        }
        recentTracks[key] = RecentTrack(track: match.track, at: monotonicNow)
    }
}


/// Album track lists per addon, so a queue from one album is resolved once.
actor AddonAlbumCache {
    static let shared = AddonAlbumCache()

    private struct Entry {
        let tracks: [AddonTrack]
        let at: Date
    }

    private var entries: [String: Entry] = [:]
    private let ttl: TimeInterval = 600
    private let maxEntries = 50

    func get(_ key: String) -> [AddonTrack]? {
        guard let entry = entries[key] else { return nil }
        guard Date().timeIntervalSince(entry.at) < ttl else {
            entries[key] = nil
            return nil
        }
        return entry.tracks
    }

    func store(_ tracks: [AddonTrack], for key: String) {
        if entries.count >= maxEntries { entries.removeAll(keepingCapacity: true) }
        entries[key] = Entry(tracks: tracks, at: Date())
    }
}
