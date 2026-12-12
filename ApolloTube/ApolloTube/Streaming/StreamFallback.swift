//
//  StreamFallback.swift
//  ApolloTube
//
//  Created by 686udjie on 03/10/2026.
//

import Foundation

/// Loop behavior for `StreamFallback.resolveFirstValid`.
public struct FallbackPolicy: Sendable {
    /// Return a fresh cache entry, no network.
    public var useCache: Bool
    /// Store hits in the cache.
    public var storeInCache: Bool
    /// Validate URLs (honor `skipValidation`).
    public var validateStreams: Bool
    /// Expired-cache fallback on total failure.
    public var expiredCacheFallback: Bool
    /// Prefer AAC, keep first non-AAC aside.
    public var preferAAC: Bool

    public init(
        useCache: Bool,
        storeInCache: Bool,
        validateStreams: Bool,
        expiredCacheFallback: Bool,
        preferAAC: Bool
    ) {
        self.useCache = useCache
        self.storeInCache = storeInCache
        self.validateStreams = validateStreams
        self.expiredCacheFallback = expiredCacheFallback
        self.preferAAC = preferAAC
    }

    /// Playback: cache, validate, expired-cache fallback.
    public static let playback = FallbackPolicy(
        useCache: true,
        storeInCache: true,
        validateStreams: true,
        expiredCacheFallback: true,
        preferAAC: false
    )

    /// Download: no cache, validate, AAC preferred with non-AAC fallback.
    public static let download = FallbackPolicy(
        useCache: false,
        storeInCache: false,
        validateStreams: true,
        expiredCacheFallback: false,
        preferAAC: true
    )
}

/// What to resolve, in what order, how to behave.
public struct StreamResolveRequest: Sendable {
    public var videoId: String
    public var chain: [FallbackClient]
    public var options: StreamResolveOptions
    public var policy: FallbackPolicy

    public init(
        videoId: String,
        chain: [FallbackClient] = ClientFallbackChain.preferred,
        options: StreamResolveOptions = .default,
        policy: FallbackPolicy = .playback
    ) {
        self.videoId = videoId
        self.chain = chain
        self.options = options
        self.policy = policy
    }

    /// Playback request for a video.
    public static func playback(
        videoId: String,
        options: StreamResolveOptions = .default
    ) -> StreamResolveRequest {
        StreamResolveRequest(videoId: videoId, chain: ClientFallbackChain.preferred, options: options, policy: .playback)
    }

    /// Download request for a video.
    public static func download(
        videoId: String,
        options: StreamResolveOptions = .default
    ) -> StreamResolveRequest {
        var options = options
        options.forDownload = true
        return StreamResolveRequest(
            videoId: videoId,
            chain: ClientFallbackChain.forDownload,
            options: options,
            policy: .download
        )
    }
}

/// Muxed URL or video+audio pair.
public enum VideoStream: Sendable {
    case muxed(String)
    case split(video: String, audio: String, duration: Int?)
    case hls(String)
}

/// Temporary cooldown only for explicitly unsupported client versions.
final class FallbackSessionHealth: @unchecked Sendable {
    static let shared = FallbackSessionHealth()
    private let lock = NSLock()
    private var unsupportedUntil: [String: TimeInterval] = [:]
    private let cooldown: TimeInterval = 300
    private let capacity = 64

    func isUnsupported(_ clientName: String, now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        unsupportedUntil = unsupportedUntil.filter { $0.value > now }
        return unsupportedUntil[clientName] != nil
    }

    func markUnsupported(_ clientName: String, now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        lock.lock()
        defer { lock.unlock() }
        unsupportedUntil = unsupportedUntil.filter { $0.value > now }
        if unsupportedUntil.count >= capacity, unsupportedUntil[clientName] == nil,
           let oldest = unsupportedUntil.min(by: { $0.value < $1.value })?.key {
            unsupportedUntil.removeValue(forKey: oldest)
        }
        unsupportedUntil[clientName] = now + cooldown
    }
}

/// Fixed diagnostic vocabulary; never include arbitrary server messages or URLs.
enum FallbackFailureKind: String {
    case cancelled, unsupportedClient, accessRestricted, unavailable, noStreams
    case noSuitableFormat, noStreamURL, validationFailed, other

    static func classify(_ error: Error) -> Self {
        if error is CancellationError || (error as? URLError)?.code == .cancelled { return .cancelled }
        guard let stream = error as? StreamError else { return .other }
        switch stream {
        case .unplayable(let reason):
            let lower = reason.lowercased()
            if lower.contains("no longer supported") { return .unsupportedClient }
            if lower.contains("not a bot") || lower.contains("sign in") || lower.contains("login_required")
                || lower.contains("private") || lower.contains("age-restricted") { return .accessRestricted }
            return .unavailable
        case .noStreams: return .noStreams
        case .noSuitableFormat: return .noSuitableFormat
        case .noStreamUrl: return .noStreamURL
        case .validationFailed: return .validationFailed
        case .allClientsFailed: return .other
        }
    }
}

/// Shared fallback loops (player wiring stays in apps).
public enum StreamFallback: Sendable {
    static func cacheKey(_ request: StreamResolveRequest, session: UUID) -> StreamCache.ScopeKey? {
        // Do not cache downloads or explicitly token-bound requests.
        return !request.options.forDownload &&
            request.options.poToken == nil && request.options.streamingDataPoToken == nil
            ? .init(videoId: request.videoId, session: session,
                    audioQuality: String(describing: request.options.audioQuality),
                    downloadQuality: String(describing: request.options.downloadQuality),
                    videoQuality: String(describing: request.options.videoQuality),
                    preferredItag: request.options.preferredFormat?.itag,
                    chain: request.chain, validateStreams: request.policy.validateStreams,
                    preferAAC: request.policy.preferAAC)
            : nil
    }

    /// Cache-only lookup with the exact same contract as resolution.
    public static func cachedResult(_ request: StreamResolveRequest, using innerTube: InnerTubeClient, cache: StreamCache = .shared) async -> PlaybackResult? {
        guard request.policy.useCache, !Task.isCancelled else { return nil }
        let session = await innerTube.requestScope
        guard let key = cacheKey(request, session: session), let result = await cache.get(scope: key),
              await innerTube.requestScope == session, !Task.isCancelled else { return nil }
        return result
    }

    /// First valid stream across the chain. PoTokens minted lazily.
    public static func resolveFirstValid(
        _ request: StreamResolveRequest,
        using innerTube: InnerTubeClient,
        cache: StreamCache = .shared,
        providers: StreamResolveProviders = .none
    ) async throws -> PlaybackResult {
        try Task.checkCancellation()
        let originalScope = await innerTube.requestScope
        func checkScope() async throws {
            try Task.checkCancellation()
            guard await innerTube.requestScope == originalScope else { throw CancellationError() }
            try Task.checkCancellation()
        }
        try await checkScope()
        let totalStart = ProcessInfo.processInfo.systemUptime
        func msSince(_ start: TimeInterval) -> Int {
            max(0, Int(((ProcessInfo.processInfo.systemUptime - start) * 1000).rounded()))
        }

        let cacheScope = cacheKey(request, session: originalScope)
        let cacheGeneration = await cache.generation()

        if request.policy.useCache, let cacheScope, let cached = await cache.get(scope: cacheScope) {
            try await checkScope()
            ApolloTubeLog.notice(
                "PERF_TUBE videoId=\(request.videoId) cacheHit=true client=\(cached.clientName) totalMs=\(msSince(totalStart))"
            )
            return cached
        }

        var poTokenTask: Task<PoTokenResult?, Never>?
        defer { poTokenTask?.cancel() }

        func poTokenOptions() async -> (poToken: String?, streamingDataPoToken: String?) {
            if poTokenTask == nil, let provider = providers.poTokenProvider {
                let videoId = request.videoId
                poTokenTask = Task { await provider(videoId) }
            }
            guard let poTokenTask else { return (nil, nil) }
            let resolved = await poTokenTask.value
            return (resolved?.playerRequestPoToken, resolved?.streamingDataPoToken)
        }

        var lastError: Error?
        var nonAACFallback: PlaybackResult?
        var attempts: [String] = []
        var restrictedClientNames: Set<String> = []
        var accessWasRestricted = false
        let allowSessionSkips = request.chain.count > 1

        for entry in request.chain {
            try await checkScope()
            let clientName = entry.client.clientName
            let healthKey = clientName + "|" + entry.client.clientVersion
            if allowSessionSkips && FallbackSessionHealth.shared.isUnsupported(healthKey) {
                attempts.append("\(clientName):skipped(unsupported)")
                continue
            }
            if restrictedClientNames.contains(clientName) {
                attempts.append("\(clientName):skipped(restricted)")
                continue
            }

            let clientStart = ProcessInfo.processInfo.systemUptime
            var poTokenMs = 0
            var options = request.options
            if entry.client.useWebPoTokens, providers.poTokenProvider != nil {
                let potStart = ProcessInfo.processInfo.systemUptime
                let minted = await poTokenOptions()
                poTokenMs = msSince(potStart)
                options.poToken = minted.poToken ?? options.poToken
                options.streamingDataPoToken = minted.streamingDataPoToken
                    ?? options.streamingDataPoToken
            }

            do {
                try await checkScope()
                let resolveStart = ProcessInfo.processInfo.systemUptime
                let result = try await StreamResolver.resolve(
                    videoId: request.videoId,
                    client: entry.client,
                    using: innerTube,
                    options: options,
                    providers: providers
                )
                try await checkScope()
                let resolveMs = msSince(resolveStart)

                var validateMs = 0
                if request.policy.validateStreams, !entry.skipValidation {
                    let valStart = ProcessInfo.processInfo.systemUptime
                    let valid = await StreamResolver.validateStream(
                        url: result.streamUrl,
                        onStreamRejection: providers.onStreamRejection
                    )
                    try await checkScope()
                    validateMs = msSince(valStart)
                    guard valid else {
                        lastError = StreamError.validationFailed(result.clientName)
                        let potPart = poTokenMs > 0 ? "pot=\(poTokenMs)ms+" : ""
                        attempts.append("\(clientName):\(potPart)res=\(resolveMs)ms+val=\(validateMs)ms->validationFail")
                        ApolloTubeLog.debug("\(result.clientName) Range validation failed, trying next")
                        continue
                    }
                }

                if request.policy.preferAAC {
                    let mime = result.mimeType.lowercased()
                    if !(mime.contains("mp4a") || mime.contains("aac")) {
                        let potPart = poTokenMs > 0 ? "pot=\(poTokenMs)ms+" : ""
                        attempts.append("\(clientName):\(potPart)res=\(resolveMs)ms+val=\(validateMs)ms->nonAAC(\(result.mimeType))")
                        ApolloTubeLog.debug("\(result.clientName) returned non-AAC (\(result.mimeType))")
                        if nonAACFallback == nil {
                            nonAACFallback = result
                        }
                        continue
                    }
                } else if request.policy.storeInCache, let cacheScope,
                          options.poToken == nil, options.streamingDataPoToken == nil {
                    try await checkScope()
                    await cache.set(scope: cacheScope, result: result, startedAt: resolveStart, generation: cacheGeneration)
                    try await checkScope()
                }
                let potPart = poTokenMs > 0 ? "pot=\(poTokenMs)ms+" : ""
                let valPart = validateMs > 0 ? "+val=\(validateMs)ms" : ""
                attempts.append("\(clientName):\(potPart)res=\(resolveMs)ms\(valPart)->ok")
                ApolloTubeLog.notice(
                    "PERF_TUBE videoId=\(request.videoId) winner=\(result.clientName) itag=\(result.itag) totalMs=\(msSince(totalStart)) attempts=[\(attempts.joined(separator: ", "))]"
                )
                try await checkScope()
                return result
            } catch {
                let kind = FallbackFailureKind.classify(error)
                if Task.isCancelled || kind == .cancelled { throw CancellationError() }
                try await checkScope()
                lastError = error
                if kind == .accessRestricted {
                    accessWasRestricted = true
                    restrictedClientNames.insert(clientName)
                }
                if allowSessionSkips && kind == .unsupportedClient {
                    FallbackSessionHealth.shared.markUnsupported(healthKey)
                }
                let potPart = poTokenMs > 0 ? "pot=\(poTokenMs)ms+" : ""
                attempts.append("\(clientName):\(potPart)\(msSince(clientStart))ms->err(\(kind.rawValue))")
                ApolloTubeLog.debug("\(clientName) attempt failed: \(kind.rawValue)")
            }
        }

        try await checkScope()
        if request.policy.preferAAC, !accessWasRestricted, let fallback = nonAACFallback {
            ApolloTubeLog.notice(
                "PERF_TUBE videoId=\(request.videoId) winner=\(fallback.clientName)(nonAAC) itag=\(fallback.itag) totalMs=\(msSince(totalStart)) attempts=[\(attempts.joined(separator: ", "))]"
            )
            try await checkScope()
            return fallback
        }

        if request.policy.expiredCacheFallback, !accessWasRestricted, let cacheScope,
           let expired = await cache.get(scope: cacheScope) {
            try await checkScope()
            ApolloTubeLog.notice(
                "PERF_TUBE videoId=\(request.videoId) winner=expiredCache totalMs=\(msSince(totalStart)) attempts=[\(attempts.joined(separator: ", "))]"
            )
            return expired
        }
        ApolloTubeLog.notice(
            "PERF_TUBE videoId=\(request.videoId) outcome=failed totalMs=\(msSince(totalStart)) attempts=[\(attempts.joined(separator: ", "))]"
        )
        throw lastError ?? StreamError.allClientsFailed
    }

    /// Muxed URL or split pair. Throws `noSuitableFormat`.
    public static func resolveVideo(
        _ request: StreamResolveRequest,
        using innerTube: InnerTubeClient,
        providers: StreamResolveProviders = .none
    ) async throws -> VideoStream {
        var lastError: Error?

        for entry in request.chain {
            do {
                let signatureTimestamp: Int?
                if entry.client.useSignatureTimestamp {
                    signatureTimestamp = await providers.signatureTimestamp?()
                } else {
                    signatureTimestamp = nil
                }

                let response: PlayerResponse = try await innerTube.playerResponse(
                    videoId: request.videoId,
                    client: entry.client,
                    options: PlayerRequestOptions(
                        signatureTimestamp: signatureTimestamp,
                        poToken: request.options.poToken
                    )
                )

                guard let streamingData = response.streamingData else {
                    lastError = StreamError.noStreams
                    continue
                }

                if let status = response.playabilityStatus?.status, status != "OK" {
                    lastError = StreamError.unplayable(reason: response.playabilityStatus?.reason ?? status)
                    continue
                }

                // Keep HLS as a fallback. VOD responses can expose both an
                // HLS manifest and direct formats; direct URLs start much
                // faster in embedded players. Live responses often expose
                // only HLS, so it remains available below.
                let hlsURL = streamingData.hlsManifestUrl

                let allFormats = (streamingData.formats ?? []) + (streamingData.adaptiveFormats ?? [])

                if let muxed = FormatSelector.bestVideoFormat(from: allFormats),
                   let url = muxed.url {
                    return .muxed(url)
                }

                if let video = FormatSelector.bestVideoOnlyFormat(from: allFormats),
                   let videoURL = video.url,
                   let audio = FormatSelector.bestAudioFormat(
                       from: allFormats,
                       preference: request.options.audioQuality
                   ) {
                    do {
                        let audioURL = try await resolveFormatURL(audio, providers: providers)
                        let duration = response.videoDetails?.lengthSeconds.flatMap(Int.init)
                        return .split(video: videoURL, audio: audioURL, duration: duration)
                    } catch {
                        lastError = error
                    }
                }

                if let hlsURL, !hlsURL.isEmpty {
                    return .hls(hlsURL)
                }
            } catch {
                lastError = error
                ApolloTubeLog.error("Video resolution failed for \(entry.client.clientName): \(error)")
            }
        }

        throw lastError ?? StreamError.noSuitableFormat
    }

    /// Resolves a single format's stream URL, going through the cipher if needed.
    public static func resolveFormatURL(
        _ format: Format,
        providers: StreamResolveProviders = .none
    ) async throws -> String {
        if let url = format.url, !url.isEmpty { return url }
        if let cipherText = format.signatureCipher ?? format.cipher,
           let cipherURL = providers.cipherURL,
           let playerJs = providers.playerJs {
            return try await cipherURL(cipherText, await playerJs())
        }
        throw StreamError.noStreamUrl
    }

    /// mpv EDL for separate DASH tracks.
    public static func combineVideoAndAudio(videoURL: String, audioURL: String, duration: Int?) -> String {
        let lengthParam = duration.map { ",length=\($0)" } ?? ""
        let video = "%\(videoURL.utf8.count)%\(videoURL)\(lengthParam)"
        let audio = "%\(audioURL.utf8.count)%\(audioURL)\(lengthParam)"
        return "edl://!new_stream;!no_clip;!no_chapters;\(video);!new_stream;!no_clip;!no_chapters;\(audio)"
    }
}
