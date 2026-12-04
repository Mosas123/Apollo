import Foundation
import Network

/// When the loopback proxy must prove it is reachable before handing out a
/// URL, and how often it may replace its listener.
///
/// iOS reclaims a suspended app's listening sockets without telling the
/// `NWListener`: build 1058 kept `state=ready` on the same port while every
/// connection was refused (`PROXY_PROBE result=refused` after 8 minutes
/// paused). So readiness is never trusted after a lifecycle change.
struct ProxyHealthPolicy: Sendable {
    /// A served request or a probe within this window proves the port.
    static let confirmWindow: TimeInterval = 10
    static let rebindWindow: TimeInterval = 60
    static let maxRebindsPerWindow = 3
    /// Direct URLs are used for this long once rebinding keeps failing.
    static let bypassDuration: TimeInterval = 60

    private(set) var suspect = true
    private(set) var lastConfirmedAt: TimeInterval?
    private(set) var rebinds: [TimeInterval] = []
    private(set) var bypassUntil: TimeInterval?

    func needsProbe(now: TimeInterval) -> Bool {
        if suspect { return true }
        guard let lastConfirmedAt else { return true }
        return now - lastConfirmedAt > Self.confirmWindow
    }

    func isBypassing(now: TimeInterval) -> Bool {
        bypassUntil.map { now < $0 } ?? false
    }

    mutating func confirmed(now: TimeInterval) {
        suspect = false
        lastConfirmedAt = now
    }

    mutating func markSuspect() {
        suspect = true
    }

    /// Records a rebind if the budget allows one; otherwise starts a bypass.
    mutating func takeRebind(now: TimeInterval) -> Bool {
        rebinds.removeAll { now - $0 >= Self.rebindWindow }
        guard rebinds.count < Self.maxRebindsPerWindow else {
            enterBypass(now: now)
            return false
        }
        rebinds.append(now)
        return true
    }

    mutating func enterBypass(now: TimeInterval) {
        bypassUntil = now + Self.bypassDuration
    }

    /// "refused"/"failed" mean nothing listens; anything else may be a
    /// slow answer and is probed once more before the listener is replaced.
    static func isDefinitelyDead(_ probe: String) -> Bool {
        probe.hasPrefix("refused") || probe.hasPrefix("failed")
    }
}

/// What a player should retry with after a loopback URL failed to open.
struct ProxyRecovery: Sendable {
    let url: URL
    let mimeType: String
    /// False: the remote source itself, bypassing the proxy.
    let viaProxy: Bool
    /// The listener is fine but the source's server refused this URL
    /// (HTTP 401/403/404/410): retrying the same URL cannot work, the song
    /// needs a fresh source. Build 1062: YouTube answered 403 after the
    /// first MiB and Apollo still retried it directly and on mpv.
    var sourceRefusal: Int? = nil
}

/// How the proxy treats an upstream answer that refuses the URL itself.
enum UpstreamRefusalPolicy {
    /// A refusal this recent still describes the URL.
    static let memory: TimeInterval = 60

    /// Statuses that mean the link is expired, revoked or gone, as opposed
    /// to a network problem or a busy server.
    static func isRefusal(_ status: Int) -> Bool {
        [401, 403, 404, 410].contains(status)
    }

    static func statusLine(_ status: Int) -> String {
        switch status {
        case 400: return "HTTP/1.1 400 Bad Request"
        case 401: return "HTTP/1.1 401 Unauthorized"
        case 403: return "HTTP/1.1 403 Forbidden"
        case 404: return "HTTP/1.1 404 Not Found"
        case 410: return "HTTP/1.1 410 Gone"
        default: return "HTTP/1.1 502 Bad Gateway"
        }
    }
}

/// When the proxy asks the app for a fresh link to a stream's source, for
/// streams registered with a refresher (external catalogue songs).
enum SourceRefreshPolicy {
    /// Refreshes allowed per stream within `window`.
    static let maxPerWindow = 3
    static let window: TimeInterval = 120

    /// Answers worth a fresh link: the server refused this link (see
    /// `UpstreamRefusalPolicy`) or rejected the request outright. Build
    /// 1063: an add-on server answered HTTP 400 (a 2250-byte body) at 3, 4
    /// and 16 MiB into three plays and right after two good reads near the
    /// end of a file, while the same link still served byte 0.
    static func refreshes(_ status: Int) -> Bool {
        status == 400 || UpstreamRefusalPolicy.isRefusal(status)
    }

    static func allows(previous: [TimeInterval], now: TimeInterval) -> Bool {
        recent(previous, now: now).count < maxPerWindow
    }

    static func recent(_ attempts: [TimeInterval], now: TimeInterval) -> [TimeInterval] {
        attempts.filter { now - $0 < window }
    }

    /// A fresh link must lead to the same file: bytes from it are spliced
    /// into a stream already being decoded. Its total size has to match
    /// the one the old link reported, when the old one reported any.
    static func sameSource(knownTotal: Int64?, freshTotal: Int64?) -> Bool {
        guard let knownTotal else { return true }
        return freshTotal == knownTotal
    }
}

/// How far the proxy reads ahead of the chunk being played. ApoloEngine
/// fetches one 1 MiB chunk at a time, when about a second of audio is
/// left (build 1063: `slowDecode` with `aheadAfter=0.000` whenever a MiB
/// took more than ~0.8 s), so the proxy keeps the next ones ready.
enum ProxyLookaheadPolicy {
    /// Never more than this many chunks ahead (each 1 MiB, ~8 s of CD FLAC).
    static let maxDepth = 2
    /// A chunk that took this long comes from a slow source.
    static let slowFetchMs = 400

    /// One chunk ahead for a fast source; two for a slow one, and for
    /// external sources, whose servers are the slow and fickle ones, so a
    /// slow chunk or a fresh link still has a chunk of audio in front.
    static func depth(lastFetchMs: Int?, refreshable: Bool) -> Int {
        if refreshable { return maxDepth }
        guard let lastFetchMs else { return 1 }
        return lastFetchMs >= slowFetchMs ? maxDepth : 1
    }
}

/// Local loopback (`127.0.0.1`) HTTP range-caching proxy for chunked remote audio streams
/// (primarily FLAC / Opus / WebM routed through `ApoloEngine`'s `HTTPStream`).
///
/// Pre-fetches the first 1 MB probe chunk (plus the next one) in the background while the
/// previous track is playing, then serves FFmpeg's `Range: bytes=0-1048575` startup probe and
/// sequential playback reads from RAM in <2 ms instead of waiting 1.6-2.0 s per skip. During
/// playback it keeps one or two chunks fetched ahead (`ProxyLookaheadPolicy`) and, for streams
/// with a refresher, swaps a link the server rejects for a fresh one (`SourceRefreshPolicy`).
actor LocalAudioProxy {
    static let shared = LocalAudioProxy()

    static let chunkSize: Int64 = 1 << 20 // Matches ApoloEngine HTTPStream chunkSize (1 MiB)
    private static let maxCachedStreams = 12
    /// The chunk being played, `ProxyLookaheadPolicy.maxDepth` ahead and
    /// one behind (for the engine's short re-reads after a seek).
    private static let maxCachedChunksPerStream = 4

    /// Gives a fresh link to the same song's source, or nil.
    typealias SourceRefresher = @Sendable () async -> URL?

    private struct StreamState {
        let token: String
        let streamKey: String
        let videoId: String
        /// The source link; replaced only by a refresh that passed
        /// `SourceRefreshPolicy.sameSource`.
        var remoteURL: URL
        let mimeType: String
        let ext: String
        var totalSize: Int64?
        var chunks: [Int: Data] = [:]
        var chunkOrder: [Int] = []
        var inflightChunks: [Int: Task<(Data, Int64?)?, Never>] = [:]
        var lastTouched: TimeInterval
        /// The last time the source's server refused this URL, and how.
        var refusal: (status: Int, at: TimeInterval)?
        /// How long the last chunk took to arrive.
        var lastFetchMs: Int?
        /// Asks the app for a fresh link when the server rejects this one.
        var refresher: SourceRefresher?
        var refreshAttempts: [TimeInterval] = []
        /// The refresh under way; concurrent rejections wait for it.
        var refreshTask: Task<URL?, Never>?
        /// The last refresh: later rejections of the same old link (reads
        /// fetched ahead) reuse its answer instead of asking again.
        var lastRefresh: (from: URL, to: URL)?
    }

    private enum UpstreamReply: Sendable {
        case data(Data, totalSize: Int64?)
        /// The server answered and refused the URL (see `UpstreamRefusalPolicy`).
        case refused(Int)
        /// No usable answer: network error, timeout or another status.
        case failed
    }

    private struct HTTPResponseData: Sendable {
        let statusLine: String
        let headers: [(String, String)]
        let body: Data
    }

    private let listenerQueue = DispatchQueue(label: "com.pyksel.Apollo.LocalAudioProxy", qos: .userInitiated)
    private var listener: NWListener?
    private var listeningPort: UInt16?
    private var readyWaiters: [CheckedContinuation<UInt16?, Never>] = []
    /// Diagnostics only: which listener a log line is about, and when it
    /// last reported ready.
    private var listenerGeneration: UInt64 = 0
    private var listenerReadyAt: TimeInterval?
    private var health = ProxyHealthPolicy()
    /// One health check at a time; concurrent callers share its answer so
    /// two URLs never replace the listener twice.
    private var healthCheck: (id: UInt64, task: Task<UInt16?, Never>)?
    private var healthCheckCounter: UInt64 = 0

    private var streams: [String: StreamState] = [:]
    private var tokenByStreamKey: [String: String] = [:]
    private var activeStreamTokens: [String] = []
    private var activeWarmToken: String?

    /// True when the stream uses FFmpeg HTTP range fetching (`FLAC`, `Opus`, `WebM`, `Ogg`)
    /// rather than full-file `AVQueuePlayer` local playback.
    nonisolated static func shouldProxyChunks(mimeType: String, remoteURL: URL) -> Bool {
        let mime = mimeType.lowercased()
        let ext = remoteURL.pathExtension.lowercased()
        if ["flac", "webm", "opus", "ogg", "vorbis", "matroska"].contains(where: { mime.contains($0) }) {
            return true
        }
        return ["flac", "webm", "opus", "ogg", "mkv", "mka"].contains(ext)
    }

    /// Pre-warms chunk 0 (0..<1 MiB) and chunk 1 (1..<2 MiB) in the background for `videoId`.
    func warmPrefix(videoId: String, result: PlaybackResult) async {
        guard !result.streamUrl.isEmpty,
              let remoteURL = URL(string: result.streamUrl),
              let scheme = remoteURL.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else { return }

        let pathExt = remoteURL.pathExtension.lowercased()
        let mime = result.mimeType.lowercased()
        if pathExt == "m3u8" || mime.contains("mpegurl") { return }

        guard await ensurePort() != nil else { return }

        let token = upsertStream(
            videoId: videoId,
            remoteURL: remoteURL,
            mimeType: result.mimeType
        )
        if let prevToken = activeWarmToken,
           prevToken != token,
           !activeStreamTokens.contains(prevToken) {
            cancelWarmTasks(token: prevToken)
        }
        activeWarmToken = token

        let started = PlaybackPerf.now()
        // Fetch chunk 0 immediately (what FFmpeg `probe.open` reads first), then chunk 1.
        let chunk0 = await fetchOrJoinChunk(token: token, chunkIndex: 0)
        if let chunk0 {
            Log.perf.info(
                "PERF_PREFIX_READY videoId=\(videoId) client=\(result.clientName) chunk=0 kb=\(chunk0.0.count / 1024) ms=\(PlaybackPerf.elapsedMs(since: started))"
            )
            // Warm chunk 1 gently if this track is still relevant and chunk 0 succeeded.
            if activeWarmToken == token, !Task.isCancelled {
                _ = await fetchOrJoinChunk(token: token, chunkIndex: 1)
            }
        }
    }

    /// Returns a `http://127.0.0.1:<port>/stream/<token>.<ext>` URL for `ApoloEngine` / `mpv`,
    /// registering the stream if needed so playback gets in-flight chunk reuse and lookahead
    /// (`ProxyLookaheadPolicy`). With a `refresher`, a link the source's server rejects
    /// mid-song is replaced by a fresh one to the same file (`SourceRefreshPolicy`).
    func playbackURL(
        for videoId: String,
        sourceURL: String,
        mimeType: String,
        refresher: SourceRefresher? = nil
    ) async -> (url: URL, warmedChunk0: Bool)? {
        // nil sends the caller to the direct source URL, still on ApoloEngine.
        guard let remoteURL = URL(string: sourceURL),
              let scheme = remoteURL.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let port = await healthyPort(reason: "playbackURL") else {
            return nil
        }

        let token = upsertStream(videoId: videoId, remoteURL: remoteURL, mimeType: mimeType)
        if let refresher, var registered = streams[token] {
            registered.refresher = refresher
            streams[token] = registered
        }
        activeStreamTokens.removeAll { $0 == token }
        activeStreamTokens.append(token)
        if activeStreamTokens.count > 4 {
            activeStreamTokens.removeFirst(activeStreamTokens.count - 4)
        }
        guard let state = streams[token],
              let url = URL(string: "http://127.0.0.1:\(port)/stream/\(token).\(state.ext)") else {
            return nil
        }
        let hasChunk0 = state.chunks[0] != nil || state.inflightChunks[0] != nil
        let readyAge = listenerReadyAt.map { Int(ProcessInfo.processInfo.systemUptime - $0) }
        Log.player.info(
            "PROXY_URL gen=\(listenerGeneration) state=\(listener.map { Self.describe($0.state) } ?? "none") "
                + "port=\(port) readyAgeSec=\(readyAge.map(String.init) ?? "?") warm=\(hasChunk0)"
        )
        return (url, hasChunk0)
    }

    // MARK: - Stream Registry & Chunk Cache

    private func streamKey(videoId: String, remoteURL: URL) -> String {
        "\(videoId)|\(remoteURL.absoluteString)"
    }

    private func upsertStream(videoId: String, remoteURL: URL, mimeType: String) -> String {
        let now = ProcessInfo.processInfo.systemUptime
        let key = streamKey(videoId: videoId, remoteURL: remoteURL)
        if let existingToken = tokenByStreamKey[key],
           var existing = streams[existingToken] {
            existing.lastTouched = now
            streams[existingToken] = existing
            return existingToken
        }

        let token = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let ext = Self.fileExtension(for: mimeType, remoteURL: remoteURL)
        streams[token] = StreamState(
            token: token,
            streamKey: key,
            videoId: videoId,
            remoteURL: remoteURL,
            mimeType: mimeType.isEmpty ? "application/octet-stream" : mimeType,
            ext: ext,
            lastTouched: now
        )
        tokenByStreamKey[key] = token
        evictOldStreamsIfNeeded(keeping: token)
        return token
    }

    private func evictOldStreamsIfNeeded(keeping protectedToken: String) {
        let pinned = Set(activeStreamTokens).union([protectedToken])
        while streams.count > Self.maxCachedStreams {
            guard let oldest = streams
                .filter({ !pinned.contains($0.key) })
                .min(by: { $0.value.lastTouched < $1.value.lastTouched }) else {
                break
            }
            cancelWarmTasks(token: oldest.key)
            streams.removeValue(forKey: oldest.key)
            if tokenByStreamKey[oldest.value.streamKey] == oldest.key {
                tokenByStreamKey.removeValue(forKey: oldest.value.streamKey)
            }
        }
    }

    private func cancelWarmTasks(token: String) {
        guard var state = streams[token] else { return }
        for task in state.inflightChunks.values {
            task.cancel()
        }
        state.inflightChunks.removeAll()
        streams[token] = state
    }

    private func fetchOrJoinChunk(token: String, chunkIndex: Int) async -> (Data, Int64?)? {
        guard var state = streams[token] else { return nil }
        if let cached = state.chunks[chunkIndex] {
            return (cached, state.totalSize)
        }
        if let totalSize = state.totalSize,
           Int64(chunkIndex) * Self.chunkSize >= totalSize {
            return nil
        }
        if let inflight = state.inflightChunks[chunkIndex] {
            return await inflight.value
        }

        let remoteURL = state.remoteURL
        let start = Int64(chunkIndex) * Self.chunkSize
        let end = start + Self.chunkSize - 1

        let task = Task.detached(priority: .utility) { [weak self] () -> (Data, Int64?)? in
            let started = Self.uptime()
            var reply = await Self.fetchUpstreamRange(url: remoteURL, start: start, end: end)
            if case .refused(let status) = reply,
               SourceRefreshPolicy.refreshes(status),
               let fresh = await self?.refreshedSource(
                   token: token, failedURL: remoteURL, status: status, chunkIndex: chunkIndex
               ) {
                reply = await Self.fetchUpstreamRange(url: fresh, start: start, end: end)
                switch reply {
                case .data(_, let freshTotal):
                    let adopted = await self?.adoptRefreshedSource(
                        token: token, url: fresh, freshTotal: freshTotal, status: status, chunkIndex: chunkIndex
                    ) ?? false
                    if !adopted { reply = .refused(status) }
                case .refused, .failed:
                    await self?.logRefresh(token: token, status: status, chunkIndex: chunkIndex, result: "retryFailed")
                    reply = .refused(status)
                }
            }
            var fetched: (Data, Int64?)?
            switch reply {
            case .data(let data, let totalSize):
                fetched = (data, totalSize)
                if !Task.isCancelled {
                    await self?.storeChunk(
                        token: token,
                        chunkIndex: chunkIndex,
                        data: data,
                        totalSize: totalSize,
                        fetchMs: Int((Self.uptime() - started) * 1000)
                    )
                }
            case .refused(let status):
                await self?.noteRejection(token: token, status: status)
            case .failed:
                break
            }
            await self?.clearInflightChunk(token: token, chunkIndex: chunkIndex)
            return fetched
        }
        state.inflightChunks[chunkIndex] = task
        streams[token] = state
        return await task.value
    }

    /// Fetches the chunks after `chunkIndex` ahead of the player, as many as
    /// `ProxyLookaheadPolicy` allows for this stream.
    private func scheduleLookahead(token: String, after chunkIndex: Int) {
        guard let state = streams[token] else { return }
        let depth = ProxyLookaheadPolicy.depth(
            lastFetchMs: state.lastFetchMs,
            refreshable: state.refresher != nil
        )
        for next in (chunkIndex + 1)...(chunkIndex + depth) {
            if state.chunks[next] != nil || state.inflightChunks[next] != nil {
                continue
            }
            if let totalSize = state.totalSize,
               Int64(next) * Self.chunkSize >= totalSize {
                return
            }
            Task(priority: .utility) { [weak self] in
                _ = await self?.fetchOrJoinChunk(token: token, chunkIndex: next)
            }
        }
    }

    /// A fresh link after the source's server rejected `failedURL` with
    /// `status`, from the stream's refresher: one refresh at a time (others
    /// wait for it), within `SourceRefreshPolicy`'s budget. nil when the
    /// stream has no refresher, the budget is spent, or no link came back.
    private func refreshedSource(
        token: String,
        failedURL: URL,
        status: Int,
        chunkIndex: Int
    ) async -> URL? {
        guard var state = streams[token], let refresher = state.refresher else { return nil }
        // Another read already moved the stream to a new link, or already
        // got one for this old link.
        if state.remoteURL != failedURL { return state.remoteURL }
        if let last = state.lastRefresh, last.from == failedURL { return last.to }
        if let running = state.refreshTask { return await running.value }
        let now = Self.uptime()
        guard SourceRefreshPolicy.allows(previous: state.refreshAttempts, now: now) else {
            logRefresh(token: token, status: status, chunkIndex: chunkIndex, result: "budget")
            return nil
        }
        state.refreshAttempts = SourceRefreshPolicy.recent(state.refreshAttempts, now: now) + [now]
        let task = Task<URL?, Never> { await refresher() }
        state.refreshTask = task
        streams[token] = state
        let fresh = await task.value
        if var latest = streams[token] {
            latest.refreshTask = nil
            if let fresh { latest.lastRefresh = (failedURL, fresh) }
            streams[token] = latest
        }
        if fresh == nil {
            logRefresh(
                token: token, status: status, chunkIndex: chunkIndex, result: "unavailable",
                ms: Int((Self.uptime() - now) * 1000)
            )
        }
        return fresh
    }

    /// Moves the stream to `url` if it leads to the same file.
    private func adoptRefreshedSource(
        token: String,
        url: URL,
        freshTotal: Int64?,
        status: Int,
        chunkIndex: Int
    ) -> Bool {
        guard var state = streams[token] else { return false }
        if state.remoteURL == url { return true }
        guard SourceRefreshPolicy.sameSource(knownTotal: state.totalSize, freshTotal: freshTotal) else {
            logRefresh(
                token: token, status: status, chunkIndex: chunkIndex,
                result: "sizeMismatch known=\(state.totalSize.map(String.init) ?? "?") fresh=\(freshTotal.map(String.init) ?? "?")"
            )
            return false
        }
        state.remoteURL = url
        state.refusal = nil
        streams[token] = state
        logRefresh(token: token, status: status, chunkIndex: chunkIndex, result: "ok")
        return true
    }

    private func logRefresh(token: String, status: Int, chunkIndex: Int, result: String, ms: Int? = nil) {
        let videoId = streams[token]?.videoId ?? "?"
        Log.player.info(
            "PROXY_SOURCE_REFRESH videoId=\(videoId) status=\(status) chunk=\(chunkIndex) "
                + "result=\(result)\(ms.map { " ms=\($0)" } ?? "")"
        )
    }

    /// A rejected request is remembered as a refusal when it is one, and
    /// for a stream that could refresh its link (the refresh already had
    /// its chance): the player then gets the server's answer and the app a
    /// fresh source. Any other rejection stays a failed fetch, as before.
    private func noteRejection(token: String, status: Int) {
        guard let state = streams[token] else { return }
        if UpstreamRefusalPolicy.isRefusal(status) || state.refresher != nil {
            noteRefusal(token: token, status: status)
        }
    }

    private func noteRefusal(token: String, status: Int) {
        guard var state = streams[token] else { return }
        state.refusal = (status, ProcessInfo.processInfo.systemUptime)
        streams[token] = state
        Log.player.info("PROXY_UPSTREAM_REFUSED videoId=\(state.videoId) status=\(status)")
    }

    /// The status the source's server refused this stream's URL with, if
    /// it did so recently.
    private func recentRefusal(token: String) -> Int? {
        guard let refusal = streams[token]?.refusal,
              ProcessInfo.processInfo.systemUptime - refusal.at < UpstreamRefusalPolicy.memory else {
            return nil
        }
        return refusal.status
    }

    private func storeChunk(token: String, chunkIndex: Int, data: Data, totalSize: Int64?, fetchMs: Int) {
        guard var state = streams[token], !data.isEmpty else { return }
        // The server just answered with audio: the URL works again.
        state.refusal = nil
        state.lastFetchMs = fetchMs
        if let totalSize { state.totalSize = totalSize }
        state.chunks[chunkIndex] = data
        state.chunkOrder.removeAll { $0 == chunkIndex }
        state.chunkOrder.append(chunkIndex)
        while state.chunkOrder.count > Self.maxCachedChunksPerStream {
            let evictIdx = state.chunkOrder.removeFirst()
            state.chunks.removeValue(forKey: evictIdx)
        }
        state.lastTouched = ProcessInfo.processInfo.systemUptime
        streams[token] = state
    }

    private func clearInflightChunk(token: String, chunkIndex: Int) {
        guard var state = streams[token] else { return }
        state.inflightChunks.removeValue(forKey: chunkIndex)
        streams[token] = state
    }

    // MARK: - HTTP Request Serving

    private func serveRequest(
        method: String,
        token: String,
        rangeStart: Int64,
        rangeEnd: Int64?
    ) async -> HTTPResponseData {
        // A client reached the listener, so its port is alive right now.
        health.confirmed(now: ProcessInfo.processInfo.systemUptime)
        guard var state = streams[token] else {
            return HTTPResponseData(
                statusLine: "HTTP/1.1 404 Not Found",
                headers: [("Content-Length", "0"), ("Connection", "close")],
                body: Data()
            )
        }
        state.lastTouched = ProcessInfo.processInfo.systemUptime
        streams[token] = state

        if let totalSize = state.totalSize, rangeStart >= totalSize {
            return HTTPResponseData(
                statusLine: "HTTP/1.1 416 Range Not Satisfiable",
                headers: [
                    ("Content-Range", "bytes */\(totalSize)"),
                    ("Content-Length", "0"),
                    ("Connection", "close")
                ],
                body: Data()
            )
        }

        let chunkIdx = Int(rangeStart / Self.chunkSize)
        let chunkBase = Int64(chunkIdx) * Self.chunkSize
        let chunkCeiling = chunkBase + Self.chunkSize - 1
        let requestedEnd = min(rangeEnd ?? chunkCeiling, state.totalSize.map { $0 - 1 } ?? chunkCeiling)

        // Every read is served from the aligned chunk holding its start, up
        // to that chunk's end, and the next chunk is fetched ahead. A seek's
        // unaligned 1 MiB read used to go upstream as is and cache nothing:
        // build 1062's seek bisection then re-read 19 KB earlier and paid
        // another 259 ms for it. The shorter answer is a valid 206 (the
        // cached path always answered so); the player asks for the rest
        // from the chunk boundary, which realigns its reads with the cache.
        do {
            if let (chunkData, totalSize) = await fetchOrJoinChunk(token: token, chunkIndex: chunkIdx) {
                let sliceStart = Int(rangeStart - chunkBase)
                let sliceEndExclusive = min(chunkData.count, Int(requestedEnd - chunkBase) + 1)
                if sliceStart >= 0 && sliceStart < sliceEndExclusive {
                    let slice = chunkData.subdata(in: sliceStart..<sliceEndExclusive)
                    let actualEnd = rangeStart + Int64(slice.count) - 1
                    let totalStr = totalSize.map(String.init) ?? "*"
                    scheduleLookahead(token: token, after: chunkIdx)
                    return HTTPResponseData(
                        statusLine: "HTTP/1.1 206 Partial Content",
                        headers: [
                            ("Content-Type", state.mimeType),
                            ("Accept-Ranges", "bytes"),
                            ("Content-Range", "bytes \(rangeStart)-\(actualEnd)/\(totalStr)"),
                            ("Content-Length", "\(slice.count)"),
                            ("Connection", "close")
                        ],
                        body: method == "HEAD" ? Data() : slice
                    )
                }
            }
        }

        // The source's server just refused this URL: asking it again for the
        // same bytes cannot work. Pass its answer on instead of a 502, so
        // the player stops retrying and the app can find a fresh source.
        if let refusal = recentRefusal(token: token) {
            return HTTPResponseData(
                statusLine: UpstreamRefusalPolicy.statusLine(refusal),
                headers: [("Content-Length", "0"), ("Connection", "close")],
                body: Data()
            )
        }

        // The chunk could not be fetched: try the exact range directly once.
        let reply = await Self.fetchUpstreamRange(
            url: state.remoteURL,
            start: rangeStart,
            end: requestedEnd
        )
        if case .refused(let status) = reply,
           UpstreamRefusalPolicy.isRefusal(status) || streams[token]?.refresher != nil {
            noteRefusal(token: token, status: status)
            return HTTPResponseData(
                statusLine: UpstreamRefusalPolicy.statusLine(status),
                headers: [("Content-Length", "0"), ("Connection", "close")],
                body: Data()
            )
        }
        if case .data(let directData, let directTotal) = reply {
            let direct = (data: directData, totalSize: directTotal)
            if let total = direct.totalSize {
                var latest = streams[token] ?? state
                latest.totalSize = total
                latest.refusal = nil
                streams[token] = latest
            }
            guard !direct.data.isEmpty else {
                let totalStr = (direct.totalSize ?? streams[token]?.totalSize).map(String.init) ?? "*"
                return HTTPResponseData(
                    statusLine: "HTTP/1.1 416 Range Not Satisfiable",
                    headers: [
                        ("Content-Range", "bytes */\(totalStr)"),
                        ("Content-Length", "0"),
                        ("Connection", "close")
                    ],
                    body: Data()
                )
            }
            let actualEnd = rangeStart + Int64(direct.data.count) - 1
            let totalStr = (direct.totalSize ?? streams[token]?.totalSize).map(String.init) ?? "*"
            scheduleLookahead(token: token, after: Int(actualEnd / Self.chunkSize))
            return HTTPResponseData(
                statusLine: "HTTP/1.1 206 Partial Content",
                headers: [
                    ("Content-Type", state.mimeType),
                    ("Accept-Ranges", "bytes"),
                    ("Content-Range", "bytes \(rangeStart)-\(actualEnd)/\(totalStr)"),
                    ("Content-Length", "\(direct.data.count)"),
                    ("Connection", "close")
                ],
                body: method == "HEAD" ? Data() : direct.data
            )
        }

        return HTTPResponseData(
            statusLine: "HTTP/1.1 502 Bad Gateway",
            headers: [("Content-Length", "0"), ("Connection", "close")],
            body: Data()
        )
    }

    // MARK: - Loopback NWListener

    private func ensurePort() async -> UInt16? {
        if let listeningPort, listener?.state == .ready {
            return listeningPort
        }
        startListenerIfNeeded()
        if let listeningPort, listener?.state == .ready {
            return listeningPort
        }
        return await withCheckedContinuation { continuation in
            readyWaiters.append(continuation)
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(300))
                await self?.flushWaiters(port: nil)
            }
        }
    }

    private func startListenerIfNeeded() {
        if let listener {
            switch listener.state {
            case .ready, .setup, .waiting:
                return
            case .failed, .cancelled:
                self.listener = nil
                self.listeningPort = nil
            @unknown default:
                self.listener = nil
                self.listeningPort = nil
            }
        }

        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: .any)
        guard let newListener = try? NWListener(using: params) else {
            Log.player.info("PROXY_LISTENER event=createFailed")
            flushWaiters(port: nil)
            return
        }
        listenerGeneration &+= 1
        let generation = listenerGeneration
        Log.player.info("PROXY_LISTENER gen=\(generation) event=start")
        newListener.stateUpdateHandler = { [weak self] state in
            let label = Self.describe(state)
            let port = newListener.port?.rawValue
            Task { await self?.noteListenerState(generation: generation, label: label, port: port) }
            // Callbacks carry their listener's generation: a replaced
            // listener's late `cancelled` must not clear its successor.
            switch state {
            case .ready:
                Task { await self?.onListenerReady(generation: generation, port: port) }
            case .failed, .cancelled:
                Task { await self?.onListenerStopped(generation: generation) }
            default:
                break
            }
        }
        newListener.newConnectionHandler = { connection in
            Self.handleConnection(connection, queue: DispatchQueue.global(qos: .userInitiated))
        }
        listener = newListener
        newListener.start(queue: listenerQueue)
    }

    private func noteListenerState(generation: UInt64, label: String, port: UInt16?) {
        let current = generation == listenerGeneration
        if current, label == "ready" {
            listenerReadyAt = ProcessInfo.processInfo.systemUptime
        }
        Log.player.info(
            "PROXY_LISTENER gen=\(generation) state=\(label) port=\(port.map(String.init) ?? "nil") current=\(current)"
        )
    }

    // MARK: - Diagnostics (observe only)

    /// Does anything accept on the port this proxy hands out? Logs the
    /// listener's own state next to an end-to-end loopback request, without
    /// changing what the proxy does. Build 1057 handed out a port that
    /// refused every connection (-1004) while the fast path still took it.
    @discardableResult
    func diagnoseLoopback(reason: String) async -> String {
        let generation = listenerGeneration
        let state = listener.map { Self.describe($0.state) } ?? "none"
        guard let port = listeningPort else {
            Log.player.info("PROXY_PROBE reason=\(reason) gen=\(generation) state=\(state) port=none")
            return "noPort"
        }
        let started = PlaybackPerf.now()
        let result = await Self.probe(port: port)
        Log.player.info(
            "PROXY_PROBE reason=\(reason) gen=\(generation) state=\(state) port=\(port) "
                + "result=\(result) ms=\(PlaybackPerf.elapsedMs(since: started))"
        )
        return result
    }

    /// One loopback HTTP request to `port`: "ok" when anything answers,
    /// "refused(...)" when nothing listens, "timeout" after 500 ms.
    nonisolated static func probe(port: UInt16) async -> String {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { return "badPort" }
        let connection = NWConnection(host: .ipv4(.loopback), port: nwPort, using: .tcp)
        let queue = DispatchQueue(label: "com.pyksel.Apollo.LocalAudioProxy.probe")
        let once = LoopbackProbeOnce()
        return await withCheckedContinuation { (continuation: CheckedContinuation<String, Never>) in
            @Sendable func finish(_ result: String) {
                once.run {
                    connection.cancel()
                    continuation.resume(returning: result)
                }
            }
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    let request = Data("GET /probe HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n".utf8)
                    connection.send(content: request, completion: .contentProcessed { _ in })
                    connection.receive(minimumIncompleteLength: 1, maximumLength: 64) { data, _, _, error in
                        if let data, !data.isEmpty {
                            finish("ok")
                        } else {
                            finish("noResponse(\(error.map { "\($0)" } ?? "eof"))")
                        }
                    }
                case .waiting(let error):
                    finish("refused(\(error))")
                case .failed(let error):
                    finish("failed(\(error))")
                default:
                    break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + 0.5) { finish("timeout") }
        }
    }

    nonisolated static func describe(_ state: NWListener.State) -> String {
        switch state {
        case .setup: return "setup"
        case .waiting(let error): return "waiting(\(error))"
        case .ready: return "ready"
        case .failed(let error): return "failed(\(error))"
        case .cancelled: return "cancelled"
        @unknown default: return "unknown"
        }
    }

    private func onListenerReady(generation: UInt64, port: UInt16?) {
        guard generation == listenerGeneration else { return }
        listeningPort = port
        flushWaiters(port: port)
    }

    private func onListenerStopped(generation: UInt64) {
        guard generation == listenerGeneration else { return }
        listener = nil
        listeningPort = nil
        flushWaiters(port: nil)
    }

    private func flushWaiters(port: UInt16?) {
        let waiters = readyWaiters
        readyWaiters.removeAll()
        // Only a listener that is ready right now may answer a waiter; a
        // remembered port of a stopped listener is the device's -1004.
        let fallback = listener?.state == .ready ? listeningPort : nil
        for waiter in waiters {
            waiter.resume(returning: port ?? fallback)
        }
    }

    // MARK: - Recovery

    /// The listener's port once it has proven reachable: probed when suspect
    /// (lifecycle change, transport failure, or no traffic for a while),
    /// replaced within a budget when dead. nil means use the direct URL.
    private func healthyPort(reason: String) async -> UInt16? {
        if let healthCheck {
            return await healthCheck.task.value
        }
        healthCheckCounter &+= 1
        let id = healthCheckCounter
        let task = Task { await self.runHealthCheck(reason: reason) }
        healthCheck = (id, task)
        let port = await task.value
        if healthCheck?.id == id {
            healthCheck = nil
        }
        return port
    }

    private func runHealthCheck(reason: String) async -> UInt16? {
        if health.isBypassing(now: Self.uptime()) {
            let left = Int((health.bypassUntil ?? 0) - Self.uptime())
            Log.player.info("PROXY_BYPASS active reason=\(reason) leftSec=\(left)")
            return nil
        }
        guard let port = await ensurePort() else { return nil }
        guard health.needsProbe(now: Self.uptime()) else { return port }
        let started = PlaybackPerf.now()
        var result = await Self.probe(port: port)
        if result != "ok", !ProxyHealthPolicy.isDefinitelyDead(result) {
            result = await Self.probe(port: port)
        }
        Log.player.info(
            "PROXY_HEALTH reason=\(reason) gen=\(listenerGeneration) port=\(port) "
                + "result=\(result) ms=\(PlaybackPerf.elapsedMs(since: started))"
        )
        if result == "ok" {
            health.confirmed(now: Self.uptime())
            return port
        }
        return await rebindListener(reason: reason, deadPort: port)
    }

    /// Replaces a listener whose port no longer accepts connections. Stream
    /// tokens and cached chunks survive; only the port in new URLs changes.
    private func rebindListener(reason: String, deadPort: UInt16) async -> UInt16? {
        guard health.takeRebind(now: Self.uptime()) else {
            Log.player.info(
                "PROXY_BYPASS start reason=\(reason) rebinds=\(health.rebinds.count) "
                    + "sec=\(Int(ProxyHealthPolicy.bypassDuration))"
            )
            return nil
        }
        let started = PlaybackPerf.now()
        let oldGeneration = listenerGeneration
        let old = listener
        listener = nil
        listeningPort = nil
        listenerReadyAt = nil
        old?.cancel()
        guard let port = await startFreshListener() else {
            health.enterBypass(now: Self.uptime())
            Log.player.info(
                "PROXY_REBIND reason=\(reason) oldGen=\(oldGeneration) oldPort=\(deadPort) result=noListener "
                    + "newGen=\(listenerGeneration) state=\(listener.map { Self.describe($0.state) } ?? "nil") "
                    + "ms=\(PlaybackPerf.elapsedMs(since: started)) bypassSec=\(Int(ProxyHealthPolicy.bypassDuration))"
            )
            return nil
        }
        let probe = await Self.probe(port: port)
        Log.player.info(
            "PROXY_REBIND reason=\(reason) oldGen=\(oldGeneration) oldPort=\(deadPort) "
                + "newGen=\(listenerGeneration) newPort=\(port) probe=\(probe) "
                + "ms=\(PlaybackPerf.elapsedMs(since: started))"
        )
        guard probe == "ok" else {
            health.enterBypass(now: Self.uptime())
            Log.player.info("PROXY_BYPASS start reason=rebindUnreachable sec=\(Int(ProxyHealthPolicy.bypassDuration))")
            return nil
        }
        health.confirmed(now: Self.uptime())
        return port
    }

    /// Starts a new listener and waits for that listener itself to be ready,
    /// by reading its own state: a shared waiter can be answered by another
    /// listener's callback, which must not decide for this one.
    private func startFreshListener(timeoutMs: Int = 600) async -> UInt16? {
        startListenerIfNeeded()
        let generation = listenerGeneration
        var waitedMs = 0
        while waitedMs <= timeoutMs {
            guard generation == listenerGeneration, let current = listener else { return nil }
            switch current.state {
            case .ready:
                if let port = current.port?.rawValue {
                    // The ready callback may still be queued behind us.
                    listeningPort = port
                    listenerReadyAt = listenerReadyAt ?? ProcessInfo.processInfo.systemUptime
                    return port
                }
            case .failed, .cancelled:
                return nil
            default:
                break
            }
            try? await Task.sleep(for: .milliseconds(5))
            waitedMs += 5
        }
        return nil
    }

    /// App lifecycle and audio interruptions: after any of them the port is
    /// no longer trusted. On return to the foreground it is checked (and
    /// replaced if dead) before the next song needs it.
    /// Returns the old and new ports when the check had to replace the
    /// listener, so a paused song still holding an old-port URL can be
    /// pointed at the new one before it plays (build 1061: one failed read
    /// and a 0.6 s cut on Play after a foreground rebind).
    @discardableResult
    func noteLifecycle(_ reason: String) async -> (old: UInt16, new: UInt16)? {
        health.markSuspect()
        guard reason != "background", listener != nil else {
            Log.player.info(
                "PROXY_HEALTH reason=\(reason) gen=\(listenerGeneration) marked=suspect"
            )
            return nil
        }
        let before = listeningPort
        let after = await healthyPort(reason: reason)
        guard let before, let after, before != after else { return nil }
        return (before, after)
    }

    /// After ApoloEngine failed to open `failedURL` (a URL of this proxy):
    /// a fresh loopback URL for the same stream when the listener had to be
    /// replaced, otherwise the remote source itself. The cache is kept.
    func recoverPlaybackURL(after failedURL: URL) async -> ProxyRecovery? {
        guard let token = Self.token(in: failedURL), let state = streams[token] else { return nil }
        health.markSuspect()
        let failedPort = failedURL.port.flatMap { UInt16(exactly: $0) }
        if let port = await healthyPort(reason: "apoloTransportFailure"),
           port != failedPort,
           let url = URL(string: "http://127.0.0.1:\(port)/stream/\(token).\(state.ext)") {
            Log.player.info("PROXY_RECOVERY videoId=\(state.videoId) via=proxy oldPort=\(failedPort.map(String.init) ?? "?") newPort=\(port)")
            return ProxyRecovery(url: url, mimeType: state.mimeType, viaProxy: true)
        }
        // The listener is fine and the source's server refused the URL:
        // the same URL, direct or on mpv, cannot work either.
        if let refusal = recentRefusal(token: token) {
            Log.player.info("PROXY_RECOVERY videoId=\(state.videoId) via=none sourceRefused=\(refusal)")
            return ProxyRecovery(
                url: state.remoteURL,
                mimeType: state.mimeType,
                viaProxy: false,
                sourceRefusal: refusal
            )
        }
        // The same port still answers (the failure was not the listener) or
        // the proxy is bypassed: give the player the source itself.
        Log.player.info("PROXY_RECOVERY videoId=\(state.videoId) via=direct")
        return ProxyRecovery(url: state.remoteURL, mimeType: state.mimeType, viaProxy: false)
    }

    /// The remote source behind one of this proxy's URLs, for a player that
    /// must not be handed a loopback URL (mpv after a transport failure).
    func directSource(for proxyURL: URL) -> URL? {
        guard let token = Self.token(in: proxyURL) else { return nil }
        return streams[token]?.remoteURL
    }

    nonisolated static func token(in url: URL) -> String? {
        guard url.host == "127.0.0.1", url.path.hasPrefix("/stream/") else { return nil }
        let filename = String(url.path.dropFirst("/stream/".count))
        let token = filename.split(separator: ".").first.map(String.init) ?? filename
        return token.isEmpty ? nil : token
    }

    private nonisolated static func uptime() -> TimeInterval {
        ProcessInfo.processInfo.systemUptime
    }

    #if APOLLO_PROXY_TESTING
    /// Test hook: reproduces the device state where the listener still
    /// reports ready and trusted while its port refuses every connection.
    func testingForceStalePort(_ port: UInt16) {
        listeningPort = port
        health.confirmed(now: Self.uptime())
    }

    func testingIsBypassing() -> Bool {
        health.isBypassing(now: Self.uptime())
    }
    #endif

    private nonisolated static func handleConnection(_ connection: NWConnection, queue: DispatchQueue) {
        connection.start(queue: queue)
        receiveHeaders(on: connection, buffer: Data())
    }

    private nonisolated static func receiveHeaders(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { chunk, _, isComplete, error in
            var accumulated = buffer
            if let chunk { accumulated.append(chunk) }

            let headerDelimiter = Data([13, 10, 13, 10]) // \r\n\r\n
            if let delimiterRange = accumulated.range(of: headerDelimiter) {
                let headerData = accumulated.subdata(in: 0..<delimiterRange.lowerBound)
                guard let headerText = String(data: headerData, encoding: .utf8) else {
                    connection.cancel()
                    return
                }
                let parsed = parseRequest(headerText)
                Task {
                    let response: HTTPResponseData
                    if let parsed {
                        response = await LocalAudioProxy.shared.serveRequest(
                            method: parsed.method,
                            token: parsed.token,
                            rangeStart: parsed.rangeStart,
                            rangeEnd: parsed.rangeEnd
                        )
                    } else {
                        response = HTTPResponseData(
                            statusLine: "HTTP/1.1 400 Bad Request",
                            headers: [("Content-Length", "0"), ("Connection", "close")],
                            body: Data()
                        )
                    }
                    sendResponse(response, on: connection)
                }
                return
            }

            if isComplete || error != nil || accumulated.count > 65_536 {
                connection.cancel()
                return
            }
            receiveHeaders(on: connection, buffer: accumulated)
        }
    }

    private nonisolated static func sendResponse(_ response: HTTPResponseData, on connection: NWConnection) {
        var head = "\(response.statusLine)\r\n"
        for (name, value) in response.headers {
            head += "\(name): \(value)\r\n"
        }
        head += "\r\n"
        var payload = Data(head.utf8)
        payload.append(response.body)
        connection.send(content: payload, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    private nonisolated static func parseRequest(
        _ raw: String
    ) -> (method: String, token: String, rangeStart: Int64, rangeEnd: Int64?)? {
        let lines = raw.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return nil }
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else { return nil }
        let method = String(parts[0]).uppercased()
        guard method == "GET" || method == "HEAD" else { return nil }

        let target = String(parts[1])
        let pathOnly = target.split(separator: "?").first.map(String.init) ?? target
        guard pathOnly.hasPrefix("/stream/") else { return nil }
        let filename = String(pathOnly.dropFirst("/stream/".count))
        let token = filename.split(separator: ".").first.map(String.init) ?? filename
        guard !token.isEmpty else { return nil }

        var rangeStart: Int64 = 0
        var rangeEnd: Int64?
        for line in lines.dropFirst() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.lowercased().hasPrefix("range:") {
                let value = trimmed.dropFirst("range:".count).trimmingCharacters(in: .whitespaces)
                if value.lowercased().hasPrefix("bytes=") {
                    let bounds = value.dropFirst("bytes=".count).split(separator: "-", omittingEmptySubsequences: false)
                    if let first = bounds.first, let s = Int64(first), s >= 0 {
                        rangeStart = s
                    }
                    if bounds.count >= 2, let e = Int64(bounds[1]), e >= rangeStart {
                        rangeEnd = e
                    }
                }
            }
        }
        return (method, token, rangeStart, rangeEnd)
    }

    // MARK: - Upstream Fetch

    private nonisolated static func fetchUpstreamRange(
        url: URL,
        start: Int64,
        end: Int64
    ) async -> UpstreamReply {
        var req = URLRequest(url: url)
        req.timeoutInterval = 20
        req.setValue("bytes=\(start)-\(end)", forHTTPHeaderField: "Range")
        guard let (data, response) = try? await URLSession.shared.data(for: req),
              let http = response as? HTTPURLResponse else {
            return .failed
        }
        switch http.statusCode {
        case 206:
            let contentRange = http.value(forHTTPHeaderField: "Content-Range")
            let total = parseContentRangeTotal(contentRange)
            return .data(data, totalSize: total)
        case 200:
            // Upstream ignored Range and sent full payload from byte 0.
            let total = Int64(data.count)
            let startIdx = Int(min(start, total))
            let endIdx = Int(min(end + 1, total))
            guard startIdx < endIdx else { return .data(Data(), totalSize: total) }
            return .data(data.subdata(in: startIdx..<endIdx), totalSize: total)
        case let status where SourceRefreshPolicy.refreshes(status):
            // Callers decide whether a 400 is a refusal (see `noteRejection`).
            return .refused(status)
        default:
            return .failed
        }
    }

    private nonisolated static func parseContentRangeTotal(_ header: String?) -> Int64? {
        guard let header else { return nil }
        let parts = header.split(separator: "/")
        guard parts.count == 2 else { return nil }
        return Int64(parts[1])
    }

    private nonisolated static func fileExtension(for mime: String, remoteURL: URL) -> String {
        let lower = mime.lowercased()
        if lower.contains("flac") { return "flac" }
        if lower.contains("webm") || lower.contains("opus") || lower.contains("vorbis") { return "webm" }
        if lower.contains("ogg") { return "ogg" }
        if lower.contains("mpeg") || lower.contains("mp3") { return "mp3" }
        let ext = remoteURL.pathExtension.lowercased()
        return ext.isEmpty ? "flac" : ext
    }
}

/// Resumes a probe's continuation once, whichever callback fires first.
private final class LoopbackProbeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false

    func run(_ body: () -> Void) {
        lock.lock()
        defer { lock.unlock() }
        guard !done else { return }
        done = true
        body()
    }
}
