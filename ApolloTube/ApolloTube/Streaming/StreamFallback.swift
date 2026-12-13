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

/// Temporary health state for a specific client profile, not its family.
final class FallbackSessionHealth: @unchecked Sendable {
    static let shared = FallbackSessionHealth()
    private let lock = NSLock()
    private var unsupportedClients: [YouTubeClient: ContinuousClock.Instant] = [:]

    func isUnsupported(_ client: YouTubeClient, now: ContinuousClock.Instant = ContinuousClock().now) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let until = unsupportedClients[client], until > now else {
            unsupportedClients.removeValue(forKey: client)
            return false
        }
        return true
    }

    func markUnsupported(_ client: YouTubeClient, now: ContinuousClock.Instant = ContinuousClock().now) {
        lock.lock()
        defer { lock.unlock() }
        unsupportedClients = unsupportedClients.filter { $0.value > now }
        if unsupportedClients.count >= 64, unsupportedClients[client] == nil,
           let oldest = unsupportedClients.min(by: { $0.value < $1.value })?.key {
            unsupportedClients.removeValue(forKey: oldest)
        }
        unsupportedClients[client] = now.advanced(by: .seconds(300))
    }
}

/// Stable diagnostic labels; never include server bodies, cipher values or URLs.
enum StreamFailureKind: String, Sendable {
    case unsupportedClient, authenticationRequired, botChallenge, unavailable
    case noFormats, missingURL, validation, cipher, timeout, transport
    case rateLimited, httpClient, httpServer, cancelled, unknown

    static func classify(_ error: Error) -> Self {
        if error is CancellationError { return .cancelled }
        if let error = error as? URLError {
            if error.code == .cancelled { return .cancelled }
            return error.code == .timedOut ? .timeout : .transport
        }
        if error is CipherError { return .cipher }
        if let error = error as? InnerTubeError {
            switch error {
            case .httpError(let code, _):
                return classify(HttpError.status(code, Data()))
            case .sessionExpired: return .authenticationRequired
            case .invalidResponse, .invalidResponseContent, .truncatedResponse: return .transport
            case .decodingFailed: return .unknown
            }
        }
        if let error = error as? HttpError {
            switch error {
            case .notHTTPResponse: return .transport
            case .status(let code, _):
                switch code {
                case 401, 403: return .authenticationRequired
                case 429: return .rateLimited
                case 400..<500: return .httpClient
                case 500..<600: return .httpServer
                default: return .unknown
                }
            }
        }
        if let error = error as? StreamError {
            switch error {
            case .unplayable(let reason):
                let message = reason.lowercased()
                if message.contains("no longer supported") { return .unsupportedClient }
                if message.contains("not a bot") { return .botChallenge }
                if message.contains("sign in") || message.contains("login") { return .authenticationRequired }
                return .unavailable
            case .noStreams, .noSuitableFormat: return .noFormats
            case .noStreamUrl: return .missingURL
            case .validationFailed: return .validation
            case .allClientsFailed: return .unknown
            }
        }
        return .unknown
    }
}

/// Shared fallback loops (player wiring stays in apps).
public enum StreamFallback: Sendable {
    /// First valid stream across the chain. PoTokens minted lazily.
    public static func resolveFirstValid(
        _ request: StreamResolveRequest,
        using innerTube: InnerTubeClient,
        cache: StreamCache = .shared,
        providers: StreamResolveProviders = .none
    ) async throws -> PlaybackResult {
        try Task.checkCancellation()
        let totalStart = ProcessInfo.processInfo.systemUptime
        func msSince(_ start: TimeInterval) -> Int {
            max(0, Int(((ProcessInfo.processInfo.systemUptime - start) * 1000).rounded()))
        }

        let session = await innerTube.streamSessionSnapshot()
        try Task.checkCancellation()
        let context = StreamCache.Context(audioQuality: request.options.audioQuality,
                                          videoQuality: request.options.videoQuality,
                                          chain: request.chain,
                                          validateStreams: request.policy.validateStreams,
                                          sessionScope: session.scope)
        let cacheCompatible = session.anonymous
            && !request.options.forDownload
            && !request.policy.preferAAC
            && request.options.preferredFormat == nil
            && request.options.poToken == nil
            && request.options.streamingDataPoToken == nil
        if cacheCompatible, request.policy.useCache,
           let cached = await cache.get(videoId: request.videoId, context: context) {
            try Task.checkCancellation()
            ApolloTubeLog.notice(
                "PERF_TUBE videoId=\(request.videoId) cacheHit=true client=\(cached.clientName) totalMs=\(msSince(totalStart))"
            )
            guard await innerTube.streamSessionSnapshot().revision == session.revision else { throw CancellationError() }
            try Task.checkCancellation()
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
            let resolved = await withTaskCancellationHandler {
                await poTokenTask.value
            } onCancel: {
                poTokenTask.cancel()
            }
            return (resolved?.playerRequestPoToken, resolved?.streamingDataPoToken)
        }

        var lastError: Error?
        var nonAACFallback: PlaybackResult?
        var attempts: [String] = []
        var botCheckedClients: Set<YouTubeClient> = []
        let allowSessionSkips = request.chain.count > 1

        for entry in request.chain {
            try Task.checkCancellation()
            guard await innerTube.streamSessionSnapshot().revision == session.revision else { throw CancellationError() }
            let clientName = entry.client.clientName + "@" + entry.client.clientVersion
            if allowSessionSkips && FallbackSessionHealth.shared.isUnsupported(entry.client) {
                attempts.append("\(clientName):skipped(unsupported)")
                continue
            }
            if botCheckedClients.contains(entry.client) {
                attempts.append("\(clientName):skipped(bot)")
                continue
            }

            let clientStart = ProcessInfo.processInfo.systemUptime
            var poTokenMs = 0
            var options = request.options
            if entry.client.useWebPoTokens, providers.poTokenProvider != nil {
                let potStart = ProcessInfo.processInfo.systemUptime
                let minted = await poTokenOptions()
                try Task.checkCancellation()
                poTokenMs = msSince(potStart)
                options.poToken = minted.poToken ?? options.poToken
                options.streamingDataPoToken = minted.streamingDataPoToken
                    ?? options.streamingDataPoToken
            }

            do {
                guard await innerTube.streamSessionSnapshot().revision == session.revision else { throw CancellationError() }
                try Task.checkCancellation()
                let resolveStart = ProcessInfo.processInfo.systemUptime
                let result = try await StreamResolver.resolve(
                    videoId: request.videoId,
                    client: entry.client,
                    using: innerTube,
                    options: options,
                    providers: providers
                )
                try Task.checkCancellation()
                guard await innerTube.streamSessionSnapshot().revision == session.revision else { throw CancellationError() }
                let resolveMs = msSince(resolveStart)

                var validateMs = 0
                if request.policy.validateStreams, !entry.skipValidation {
                    let valStart = ProcessInfo.processInfo.systemUptime
                    let valid = await StreamResolver.validateStream(
                        url: result.streamUrl,
                        onStreamRejection: providers.onStreamRejection
                    )
                    try Task.checkCancellation()
                    validateMs = msSince(valStart)
                    guard valid else {
                        lastError = StreamError.validationFailed(result.clientName)
                        let potPart = poTokenMs > 0 ? "pot=\(poTokenMs)ms+" : ""
                        attempts.append("\(clientName):\(potPart)res=\(resolveMs)ms+val=\(validateMs)ms->validationFail")
                        ApolloTubeLog.debug("\(result.clientName) Range validation failed, trying next")
                        continue
                    }
                }

                guard await innerTube.streamSessionSnapshot().revision == session.revision else { throw CancellationError() }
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
                } else if cacheCompatible, request.policy.storeInCache {
                    let elapsed = Int(ceil(ProcessInfo.processInfo.systemUptime - resolveStart))
                    await cache.set(videoId: request.videoId, result: result, context: context, elapsedSeconds: elapsed)
                }
                try Task.checkCancellation()
                let potPart = poTokenMs > 0 ? "pot=\(poTokenMs)ms+" : ""
                guard await innerTube.streamSessionSnapshot().revision == session.revision else { throw CancellationError() }
                try Task.checkCancellation()
                let valPart = validateMs > 0 ? "+val=\(validateMs)ms" : ""
                attempts.append("\(clientName):\(potPart)res=\(resolveMs)ms\(valPart)->ok")
                ApolloTubeLog.notice(
                    "PERF_TUBE videoId=\(request.videoId) winner=\(result.clientName) itag=\(result.itag) totalMs=\(msSince(totalStart)) attempts=[\(attempts.joined(separator: ", "))]"
                )
                return result
            } catch {
                try Task.checkCancellation()
                if error is CancellationError { throw error }
                lastError = error
                let kind = StreamFailureKind.classify(error)
                if kind == .cancelled { throw CancellationError() }
                if kind == .botChallenge {
                    botCheckedClients.insert(entry.client)
                }
                if allowSessionSkips && kind == .unsupportedClient {
                    FallbackSessionHealth.shared.markUnsupported(entry.client)
                }
                let potPart = poTokenMs > 0 ? "pot=\(poTokenMs)ms+" : ""
                attempts.append("\(clientName):\(potPart)\(msSince(clientStart))ms->err(\(kind.rawValue))")
                ApolloTubeLog.error("\(clientName) failed: \(kind.rawValue)")
            }
        }

        try Task.checkCancellation()
        guard await innerTube.streamSessionSnapshot().revision == session.revision else { throw CancellationError() }
        if request.policy.preferAAC, let fallback = nonAACFallback {
            ApolloTubeLog.notice(
                "PERF_TUBE videoId=\(request.videoId) winner=\(fallback.clientName)(nonAAC) itag=\(fallback.itag) totalMs=\(msSince(totalStart)) attempts=[\(attempts.joined(separator: ", "))]"
            )
            return fallback
        }

        if cacheCompatible, request.policy.expiredCacheFallback,
           let expired = await cache.getExpired(videoId: request.videoId, context: context) {
            guard await innerTube.streamSessionSnapshot().revision == session.revision else { throw CancellationError() }
            try Task.checkCancellation()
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
        let session = await innerTube.streamSessionSnapshot()
        func checkSession() async throws {
            guard await innerTube.streamSessionSnapshot().scope == session.scope else { throw CancellationError() }
            try Task.checkCancellation()
        }
        var lastError: Error?

        for entry in request.chain {
            try await checkSession()
            do {
                let signatureTimestamp: Int?
                if entry.client.useSignatureTimestamp {
                    signatureTimestamp = await providers.signatureTimestamp?()
                } else {
                    signatureTimestamp = nil
                }

                try await checkSession()
                let response: PlayerResponse = try await innerTube.playerResponse(
                    videoId: request.videoId,
                    client: entry.client,
                    options: PlayerRequestOptions(
                        signatureTimestamp: signatureTimestamp,
                        poToken: request.options.poToken
                    )
                )

                try await checkSession()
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

                if let muxed = FormatSelector.bestVideoFormat(from: allFormats, preference: request.options.videoQuality),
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
                        try await checkSession()
                        let duration = response.videoDetails?.lengthSeconds.flatMap(Int.init)
                        return .split(video: videoURL, audio: audioURL, duration: duration)
                    } catch {
                        try await checkSession()
                        if StreamFailureKind.classify(error) == .cancelled { throw CancellationError() }
                        lastError = error
                    }
                }

                if let hlsURL, !hlsURL.isEmpty {
                    return .hls(hlsURL)
                }
            } catch {
                try await checkSession()
                if StreamFailureKind.classify(error) == .cancelled { throw CancellationError() }
                lastError = error
                ApolloTubeLog.error("Video resolution failed for \(entry.client.clientName): \(StreamFailureKind.classify(error).rawValue)")
            }
        }

        try await checkSession()
        throw lastError ?? StreamError.noSuitableFormat
    }

    /// Resolves a single format's stream URL, going through the cipher if needed.
    public static func resolveFormatURL(
        _ format: Format,
        providers: StreamResolveProviders = .none
    ) async throws -> String {
        try Task.checkCancellation()
        if let url = format.url, !url.isEmpty { return url }
        if let cipherText = format.signatureCipher ?? format.cipher,
           let cipherURL = providers.cipherURL,
           let playerJs = providers.playerJs {
            let script = try await playerJs()
            try Task.checkCancellation()
            let url = try await cipherURL(cipherText, script)
            try Task.checkCancellation()
            return url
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
