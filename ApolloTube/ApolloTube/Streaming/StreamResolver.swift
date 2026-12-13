//
//  StreamResolver.swift
//  ApolloTube
//
//  Created by 686udjie on 03/10/2026.
//

import Foundation

/// Per-call knobs for `StreamResolver.resolve`.
public struct StreamResolveOptions: Sendable {
    /// PoToken for web clients (playerRequestPoToken).
    public var poToken: String?
    /// PoToken appended to stream URLs (`&pot=`).
    public var streamingDataPoToken: String?
    /// Caller-preferred format (used when still present in the response).
    public var preferredFormat: Format?
    public var forDownload: Bool
    public var audioQuality: AudioQuality
    public var downloadQuality: DownloadQuality
    /// Resolution cap for the returned muxed stream.
    public var videoQuality: VideoQuality

    public init(
        poToken: String? = nil,
        streamingDataPoToken: String? = nil,
        preferredFormat: Format? = nil,
        forDownload: Bool = false,
        audioQuality: AudioQuality = .auto,
        downloadQuality: DownloadQuality = .high,
        videoQuality: VideoQuality = .auto
    ) {
        self.poToken = poToken
        self.streamingDataPoToken = streamingDataPoToken
        self.preferredFormat = preferredFormat
        self.forDownload = forDownload
        self.audioQuality = audioQuality
        self.downloadQuality = downloadQuality
        self.videoQuality = videoQuality
    }

    public static let `default` = StreamResolveOptions()
}

/// Optional cipher/PoToken hooks; nil steps are skipped.
public struct StreamResolveProviders: Sendable {
    /// Player.js signature timestamp for clients with `useSignatureTimestamp`.
    public var signatureTimestamp: (@Sendable () async -> Int?)?
    /// (cipherText, playerJs) → URL.
    public var cipherURL: (@Sendable (String, String) async throws -> String)?
    /// Fetches player.js content for cipher resolution.
    public var playerJs: (@Sendable () async throws -> String)?
    /// Called when a stream URL gets HTTP 403 during validation.
    public var onStreamRejection: (@Sendable () async -> Void)?
    /// Tokens per videoId; nil proceeds tokenless.
    public var poTokenProvider: (@Sendable (String) async -> PoTokenResult?)?
    /// Persist hook per resolve. Never throws.
    public var resolvedFormatHandler: (@Sendable (ResolvedFormatInfo) async -> Void)?

    public init(
        signatureTimestamp: (@Sendable () async -> Int?)? = nil,
        cipherURL: (@Sendable (String, String) async throws -> String)? = nil,
        playerJs: (@Sendable () async throws -> String)? = nil,
        onStreamRejection: (@Sendable () async -> Void)? = nil,
        poTokenProvider: (@Sendable (String) async -> PoTokenResult?)? = nil,
        resolvedFormatHandler: (@Sendable (ResolvedFormatInfo) async -> Void)? = nil
    ) {
        self.signatureTimestamp = signatureTimestamp
        self.cipherURL = cipherURL
        self.playerJs = playerJs
        self.onStreamRejection = onStreamRejection
        self.poTokenProvider = poTokenProvider
        self.resolvedFormatHandler = resolvedFormatHandler
    }

    public static let none = StreamResolveProviders()
}

/// Format facts for app persistence.
public struct ResolvedFormatInfo: Sendable {
    public var videoId: String
    public var itag: Int
    public var mimeType: String
    public var codecs: String
    public var bitrate: Int
    public var contentLength: Int64
    public var loudnessDb: Double?
    public var playbackUrl: String?

    public init(
        videoId: String,
        itag: Int,
        mimeType: String,
        codecs: String,
        bitrate: Int,
        contentLength: Int64,
        loudnessDb: Double?,
        playbackUrl: String?
    ) {
        self.videoId = videoId
        self.itag = itag
        self.mimeType = mimeType
        self.codecs = codecs
        self.bitrate = bitrate
        self.contentLength = contentLength
        self.loudnessDb = loudnessDb
        self.playbackUrl = playbackUrl
    }
}

// One client, one /player call.
public enum StreamResolver: Sendable {
    /// Resolves the best stream URL for a video with a specific client.
    public static func resolve(
        videoId: String,
        client: YouTubeClient,
        using innerTube: InnerTubeClient,
        options: StreamResolveOptions = .default,
        providers: StreamResolveProviders = .none
    ) async throws -> PlaybackResult {
        try Task.checkCancellation()
        ApolloTubeLog.debug("Resolving videoId=\(videoId) client=\(client.clientName) v\(client.clientVersion)")
        let stepStart = ProcessInfo.processInfo.systemUptime
        func msSince(_ start: TimeInterval) -> Int {
            max(0, Int(((ProcessInfo.processInfo.systemUptime - start) * 1000).rounded()))
        }

        let signatureTimestamp: Int?
        var sigTsMs = 0
        if client.useSignatureTimestamp {
            let sigStart = ProcessInfo.processInfo.systemUptime
            signatureTimestamp = await providers.signatureTimestamp?()
            sigTsMs = msSince(sigStart)
            if let timestamp = signatureTimestamp {
                ApolloTubeLog.debug("Using signatureTimestamp=\(timestamp)")
            }
        } else {
            signatureTimestamp = nil
        }

        try Task.checkCancellation()
        let httpStart = ProcessInfo.processInfo.systemUptime
        let response: PlayerResponse = try await innerTube.playerResponse(
            videoId: videoId,
            client: client,
            options: PlayerRequestOptions(
                signatureTimestamp: signatureTimestamp,
                poToken: options.poToken
            )
        )
        try Task.checkCancellation()
        let httpMs = msSince(httpStart)

        guard let playabilityStatus = response.playabilityStatus else {
            throw StreamError.unplayable(reason: "No playability status in response")
        }

        if playabilityStatus.status != "OK" {
            let reason = playabilityStatus.reason ?? "Unknown"
            // Tolerate non-OK clients that still return formats.
            guard client.skipPlayerResponseValidation else {
                ApolloTubeLog.error("Not playable: \(StreamFailureKind.classify(StreamError.unplayable(reason: reason)).rawValue)")
                throw StreamError.unplayable(reason: reason)
            }
            ApolloTubeLog.notice("Non-OK playability status; checking returned formats")
        } else {
            ApolloTubeLog.debug("Playable: status=OK")
        }

        guard let streamingData = response.streamingData else {
            throw StreamError.noStreams
        }

        let adaptiveFormats = streamingData.adaptiveFormats ?? []
        ApolloTubeLog.debug(
            "Got \(adaptiveFormats.count) adaptive formats, expiresIn=\(streamingData.expiresInSeconds ?? "?")s"
        )

        let allFormats = (streamingData.formats ?? []) + adaptiveFormats
        let maxVideoHeight = allFormats.compactMap { $0.height }.max() ?? 0
        let hasVideoContent = maxVideoHeight >= 480
        ApolloTubeLog.debug(
            "hasVideoContent=\(hasVideoContent) (maxVideoHeight=\(maxVideoHeight), " +
                "video formats: \(allFormats.filter { $0.width != nil }.count))"
        )

        let selectedFormat: Format
        if let preferred = options.preferredFormat,
           let fresh = adaptiveFormats.first(where: { $0.itag == preferred.itag }) {
            selectedFormat = fresh
            ApolloTubeLog.debug("Using preferred format itag=\(preferred.itag ?? 0)")
        } else if options.forDownload,
                  let downloadFormat = FormatSelector.bestDownloadFormat(
                      from: allFormats,
                      downloadQuality: options.downloadQuality
                  ) {
            selectedFormat = downloadFormat
        } else if let best = FormatSelector.bestAudioFormat(
            from: allFormats,
            preference: options.audioQuality
        ) {
            selectedFormat = best
        } else {
            let formatInfos = allFormats.map { format in
                "itag=\(format.itag ?? 0) mime=\(format.mimeType ?? "?") audio=\(format.audioChannels != nil) " +
                    "url=\(format.url != nil) cipher=\(format.signatureCipher != nil || format.cipher != nil)"
            }
            ApolloTubeLog.error("No suitable format. Formats: \(formatInfos.joined(separator: ", "))")
            throw StreamError.noSuitableFormat
        }

        let streamUrl: String
        var cipherMs = 0
        if let url = selectedFormat.url, !url.isEmpty {
            streamUrl = url
            ApolloTubeLog.debug("Direct stream URL available")
        } else if let cipherText = selectedFormat.signatureCipher ?? selectedFormat.cipher {
            ApolloTubeLog.debug("Format requires cipher deobfuscation")
            let cipherStart = ProcessInfo.processInfo.systemUptime
            guard let cipherURL = providers.cipherURL, let playerJs = providers.playerJs else {
                throw StreamError.noStreamUrl
            }
            let playerJsContent = try await playerJs()
            try Task.checkCancellation()
            streamUrl = try await cipherURL(cipherText, playerJsContent)
            try Task.checkCancellation()
            cipherMs = msSince(cipherStart)
            ApolloTubeLog.debug("Cipher stream URL resolved")
        } else {
            throw StreamError.noStreamUrl
        }

        var finalStreamUrl = streamUrl
        if let pot = options.streamingDataPoToken, client.useWebPoTokens {
            finalStreamUrl = Self.appendingPoToken(to: finalStreamUrl, pot: pot)
            ApolloTubeLog.debug("Appended &pot= to stream URL")
        }

        let videoDetails = response.videoDetails
        let duration = videoDetails?.lengthSeconds.flatMap(Int.init)
        let musicVideoType = videoDetails?.musicVideoType

        let muxedFormat = FormatSelector.bestVideoFormat(from: allFormats, preference: options.videoQuality)
        let muxedStreamUrl: String? = {
            guard let videoFormat = muxedFormat,
                  let url = videoFormat.url, !url.isEmpty else {
                return nil
            }
            guard let pot = options.streamingDataPoToken, client.useWebPoTokens else {
                return url
            }
            return Self.appendingPoToken(to: url, pot: pot)
        }()

        let result = PlaybackResult(
            streamUrl: finalStreamUrl,
            itag: selectedFormat.itag ?? 0,
            mimeType: selectedFormat.mimeType ?? "",
            bitrate: selectedFormat.bitrate ?? 0,
            audioQuality: selectedFormat.audioQuality ?? "",
            videoId: videoDetails?.videoId ?? videoId,
            title: videoDetails?.title,
            author: videoDetails?.author,
            duration: duration,
            expiresInSeconds: streamingData.expiresInSeconds.flatMap(Int.init) ?? 0,
            clientName: client.clientName,
            musicVideoType: musicVideoType,
            hasVideoContent: hasVideoContent,
            muxedStreamUrl: muxedStreamUrl,
            muxedWidth: muxedFormat?.width,
            muxedHeight: muxedFormat?.height,
            loudnessDb: selectedFormat.loudnessDb
        )
        ApolloTubeLog.debug("musicVideoType=\(musicVideoType ?? "nil")")

        try Task.checkCancellation()
        if let duration, let resolvedVideoId = videoDetails?.videoId {
            DurationCache.set(resolvedVideoId, duration)
        }

        let handlerStart = ProcessInfo.processInfo.systemUptime
        await providers.resolvedFormatHandler?(ResolvedFormatInfo(
            videoId: result.videoId,
            itag: result.itag,
            mimeType: result.mimeType,
            codecs: selectedFormat.codec,
            bitrate: result.bitrate,
            contentLength: (selectedFormat.contentLength as NSString?)?.longLongValue ?? 0,
            loudnessDb: result.loudnessDb,
            playbackUrl: response.playbackTracking?.videostatsPlaybackUrl?.baseUrl
        ))
        try Task.checkCancellation()
        let handlerMs = msSince(handlerStart)

        ApolloTubeLog.notice(
            "PERF_TUBE_CLIENT videoId=\(videoId) client=\(client.clientName) sigTsMs=\(sigTsMs) httpMs=\(httpMs) cipherMs=\(cipherMs) handlerMs=\(handlerMs) totalMs=\(msSince(stepStart)) itag=\(result.itag)"
        )

        ApolloTubeLog.debug(
            "Result: title=\"\(result.title ?? "?")\" author=\"\(result.author ?? "?")\" " +
                "itag=\(result.itag) quality=\(result.audioQuality) bitrate=\(result.bitrate)"
        )

        return result
    }

    /// Query-escape incl. +, =, &, /.
    static func encodeQueryValue(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? value
    }

    /// Appends the po_token with the right separator (cipher-resolved URLs
    /// don't always carry a query string).
    static func appendingPoToken(to url: String, pot: String) -> String {
        url.contains("?") ? "\(url)&pot=\(encodeQueryValue(pot))" : "\(url)?pot=\(encodeQueryValue(pot))"
    }

    /// Check a small media prefix without buffering a full response if the
    /// server ignores Range. A successful HTTP status alone is insufficient.
    public static func validateStream(
        url: String,
        session: URLSession = .shared,
        onStreamRejection: (@Sendable () async -> Void)? = nil
    ) async -> Bool {
        guard !Task.isCancelled,
              let url = URL(string: url),
              let scheme = url.scheme?.lowercased(),
              ["https", "http"].contains(scheme),
              url.host != nil, url.user == nil, url.password == nil else {
            return false
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 5
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("bytes=0-1023", forHTTPHeaderField: "Range")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")

        do {
            let (bytes, response) = try await session.bytes(for: request)
            defer { bytes.task.cancel() }
            try Task.checkCancellation()
            guard let http = response as? HTTPURLResponse else { return false }
            if http.statusCode == 403 {
                bytes.task.cancel()
                await onStreamRejection?()
                return false
            }
            guard acceptsProbeResponse(http) else {
                ApolloTubeLog.debug("Range validation rejected status=\(http.statusCode)")
                return false
            }
            // Read only enough to establish that a nonempty body exists.
            for try await _ in bytes {
                try Task.checkCancellation()
                return true
            }
            return false
        } catch {
            if !Task.isCancelled {
                ApolloTubeLog.debug("Range validation transport failure")
            }
            return false
        }
    }

    static func acceptsProbeResponse(_ response: HTTPURLResponse) -> Bool {
        guard response.statusCode == 200 || response.statusCode == 206 else { return false }
        let mime = (response.mimeType ?? "").lowercased()
        guard !mime.hasPrefix("text/"), !mime.contains("json"),
              !mime.contains("xml"), response.expectedContentLength != 0 else { return false }
        if response.statusCode == 206 {
            guard let range = response.value(forHTTPHeaderField: "Content-Range"),
                  range.lowercased().hasPrefix("bytes 0-") else { return false }
        }
        return true
    }
}
