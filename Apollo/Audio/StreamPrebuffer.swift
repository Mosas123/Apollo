import Foundation
import CryptoKit

/// Rolling background pre-buffer for the next upcoming audio stream.
/// Downloads only complete audio files into `Caches/StreamPrebuffer` (capped at
/// 3 recent files) so Apolo/AVQueuePlayer opens upcoming skips from local NVMe
/// storage instead of stalling on remote CDN buffering.
actor StreamPrebuffer {
    static let shared = StreamPrebuffer()

    private struct Entry: Sendable {
        let localURL: URL
        let sourceURL: String
        let clientName: String
        let container: LocalAudioContainer
        let bytes: Int64
        var lastTouched: TimeInterval
    }

    private static let maxEntries = 8
    private static let maxFileBytes: Int64 = 40_000_000
    private static let minFileBytes: Int64 = 16_384

    private let cacheDirectory: URL?
    private var entries: [String: Entry] = [:]
    private var inflight: [String: (sourceURL: String, token: UUID, task: Task<Void, Never>)] = [:]
    private var currentTaskVideoId: String?

    private init() {
        let dir = FileManager.default
            .urls(for: .cachesDirectory, in: .userDomainMask)
            .first?
            .appendingPathComponent("StreamPrebuffer", isDirectory: true)
        self.cacheDirectory = dir
        if let dir {
            try? FileManager.default.removeItem(at: dir)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }

    /// Separate canonical staging files by exact carrier, not just selection ID.
    nonisolated static func canonicalCacheID(videoId: String, sourceURL: String) -> String {
        let digest = SHA256.hash(data:Data(sourceURL.utf8))
        let fingerprint = digest.map { String(format:"%02x",Int($0)) }.joined()
        return videoId + "_carrier_" + fingerprint
    }

    /// Returns a verified local `file://` URL when the exact `expectedSourceURL`
    /// has already finished pre-buffering. Zero network wait; returns nil otherwise.
    func localURL(for videoId: String, expectedSourceURL: String) -> URL? {
        guard var entry = entries[videoId],
              entry.sourceURL == expectedSourceURL else { return nil }
        let size = (try? entry.localURL.resourceValues(forKeys: [.fileSizeKey]).fileSize).map { Int64($0) }
        guard size == entry.bytes, LocalAudioContainer.inspect(entry.localURL) == entry.container,
              entry.container.matchesExtension(entry.localURL.pathExtension) else {
            entries.removeValue(forKey: videoId)
            try? FileManager.default.removeItem(at: entry.localURL)
            return nil
        }
        entry.lastTouched = ProcessInfo.processInfo.systemUptime
        entries[videoId] = entry
        return entry.localURL
    }

    /// Pre-downloads `result.streamUrl` for `videoId` in the background.
    /// Safe to call repeatedly; supersedes older in-flight downloads.
    func warm(videoId: String, result: PlaybackResult) {
        _ = enqueueWarm(videoId: videoId, result: result, supersedeOther: true)
    }

    /// Pre-downloads `result.streamUrl` without canceling active queue warms.
    func warmBackground(videoId: String, result: PlaybackResult) {
        _ = enqueueWarm(videoId: videoId, result: result, supersedeOther: false)
    }

    /// Pre-downloads `result.streamUrl` and waits for completion without evicting
    /// other queued downloads (used for sequential multi-item Search warming).
    func warmAndWait(videoId: String, result: PlaybackResult) async {
        guard !Task.isCancelled else { return }
        guard let task = enqueueWarm(videoId: videoId, result: result, supersedeOther: false) else {
            return
        }
        let sourceURL = result.streamUrl
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            Task { await self.cancelInflight(videoId: videoId, sourceURL: sourceURL) }
        }
    }

    /// Returns a verified local `file://` URL, joining or starting a non-evicting
    /// download and waiting up to `timeoutSeconds` before giving up.
    func ensureLocalURL(
        for videoId: String,
        result: PlaybackResult,
        timeoutSeconds: Double
    ) async -> URL? {
        if let existing = localURL(for: videoId, expectedSourceURL: result.streamUrl) {
            return existing
        }
        guard !Task.isCancelled,
              let task = enqueueWarm(videoId: videoId, result: result, supersedeOther: false) else {
            return localURL(for: videoId, expectedSourceURL: result.streamUrl)
        }
        let race = WaitRace()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let waiter = Task {
                    await task.value
                    race.finish()
                }
                let timer = Task {
                    try? await Task.sleep(for: .seconds(timeoutSeconds))
                    race.finish()
                }
                race.attach(continuation, tasks: [waiter, timer])
            }
        } onCancel: {
            race.finish()
        }
        return localURL(for: videoId, expectedSourceURL: result.streamUrl)
    }

    func invalidateCanonicalStaging(videoId: String, sourceURL: String) {
        let key = Self.canonicalCacheID(videoId:videoId,sourceURL:sourceURL)
        cancelInflight(videoId:key,sourceURL:sourceURL)
        if let entry = entries[key], entry.sourceURL == sourceURL {
            entries.removeValue(forKey:key)
            try? FileManager.default.removeItem(at:entry.localURL)
        }
    }

    private func enqueueWarm(
        videoId: String,
        result: PlaybackResult,
        supersedeOther: Bool
    ) -> Task<Void, Never>? {
        guard let dir = cacheDirectory,
              !result.streamUrl.isEmpty,
              let remoteURL = URL(string: result.streamUrl),
              let scheme = remoteURL.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else { return nil }

        let pathExt = remoteURL.pathExtension.lowercased()
        let mime = result.mimeType.lowercased()
        if pathExt == "m3u8" || mime.contains("mpegurl") { return nil }
        if LocalAudioProxy.shouldProxyChunks(mimeType: mime, remoteURL: remoteURL) {
            return Task(priority: .utility) {
                await LocalAudioProxy.shared.warmPrefix(videoId: videoId, result: result)
            }
        }
        if let duration = result.duration, duration > 600 { return nil }

        if localURL(for: videoId, expectedSourceURL: result.streamUrl) != nil {
            return nil
        }

        if let active = inflight[videoId] {
            if active.sourceURL == result.streamUrl { return active.task }
            active.task.cancel()
            inflight.removeValue(forKey: videoId)
        }
        if supersedeOther,
           let activeId = currentTaskVideoId,
           activeId != videoId,
           let other = inflight[activeId] {
            other.task.cancel()
            inflight.removeValue(forKey: activeId)
        }
        currentTaskVideoId = videoId

        let token = UUID()
        let attemptFile = dir.appendingPathComponent("\(token.uuidString).part")
        let sourceURL = result.streamUrl
        let clientName = result.clientName

        let task = Task.detached(priority: .utility) { [weak self] in
            let outcome = await Self.downloadAudio(
                from: remoteURL,
                to: attemptFile
            )
            if let outcome, !Task.isCancelled {
                let destination = dir.appendingPathComponent("\(token.uuidString).\(outcome.container.fileExtension)")
                await self?.store(
                    videoId: videoId,
                    entry: Entry(
                        localURL: destination,
                        sourceURL: sourceURL,
                        clientName: clientName,
                        container: outcome.container,
                        bytes: outcome.bytes,
                        lastTouched: ProcessInfo.processInfo.systemUptime
                    ),
                    attemptFile: attemptFile, token: token,
                    bytes: outcome.bytes,
                    elapsedMs: outcome.elapsedMs
                )
            }
            try? FileManager.default.removeItem(at: attemptFile)
            await self?.clearInflight(videoId: videoId, token: token)
        }
        inflight[videoId] = (sourceURL, token, task)
        return task
    }

    private func cancelInflight(videoId: String, sourceURL: String) {
        guard let active = inflight[videoId], active.sourceURL == sourceURL else { return }
        active.task.cancel()
        inflight.removeValue(forKey: videoId)
        if currentTaskVideoId == videoId {
            currentTaskVideoId = nil
        }
    }

    private nonisolated static func downloadAudio(
        from remoteURL: URL,
        to destination: URL
    ) async -> (bytes: Int64, elapsedMs: Int, container: LocalAudioContainer)? {
        let started = PlaybackPerf.now()
        var req = URLRequest(url: remoteURL)
        req.timeoutInterval = 20
        do {
            let (tempURL, response) = try await URLSession.shared.download(for: req)
            defer { try? FileManager.default.removeItem(at: tempURL) }
            guard !Task.isCancelled else { return nil }
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { return nil }
            let attrs = try? FileManager.default.attributesOfItem(atPath: tempURL.path)
            let bytes = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
            guard bytes >= minFileBytes, bytes <= maxFileBytes,
                  (http.expectedContentLength <= 0 || http.value(forHTTPHeaderField: "Content-Encoding") != nil || bytes == http.expectedContentLength),
                  let container = LocalAudioContainer.inspect(tempURL) else {
                Log.perf.info("LOCAL_AUDIO_STAGE_REJECT invalid or incomplete payload")
                return nil
            }

            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: tempURL, to: destination)
            return (bytes, PlaybackPerf.elapsedMs(since: started), container)
        } catch {
            return nil
        }
    }

    private func clearInflight(videoId: String, token: UUID) {
        guard inflight[videoId]?.token == token else { return }
        inflight.removeValue(forKey: videoId)
        if currentTaskVideoId == videoId {
            currentTaskVideoId = nil
        }
    }

    private func store(videoId: String, entry: Entry, attemptFile: URL, token: UUID, bytes: Int64, elapsedMs: Int) {
        guard inflight[videoId]?.token == token else { return }
        do {
            if FileManager.default.fileExists(atPath:entry.localURL.path) {
                _ = try FileManager.default.replaceItemAt(entry.localURL,withItemAt:attemptFile)
            } else {
                try FileManager.default.moveItem(at:attemptFile,to:entry.localURL)
            }
        } catch { return }
        if let previous = entries.updateValue(entry, forKey: videoId), previous.localURL != entry.localURL {
            try? FileManager.default.removeItem(at: previous.localURL)
        }
        evictIfNeeded(keeping: videoId)
        Log.perf.info(
            "PERF_PREBUFFER_READY videoId=\(videoId) client=\(entry.clientName) container=\(entry.container.rawValue) kb=\(bytes / 1024) ms=\(elapsedMs)"
        )
    }

    private func evictIfNeeded(keeping protectedId: String) {
        while entries.count > Self.maxEntries {
            guard let oldest = entries
                .filter({ $0.key != protectedId })
                .min(by: { $0.value.lastTouched < $1.value.lastTouched }) else {
                break
            }
            entries.removeValue(forKey: oldest.key)
            try? FileManager.default.removeItem(at: oldest.value.localURL)
        }
    }


}

private final class WaitRace: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Never>?
    private var subtasks: [Task<Void, Never>] = []
    private var completed = false

    func attach(_ continuation: CheckedContinuation<Void, Never>, tasks: [Task<Void, Never>]) {
        lock.lock()
        if completed {
            lock.unlock()
            for task in tasks { task.cancel() }
            continuation.resume()
            return
        }
        self.continuation = continuation
        self.subtasks = tasks
        lock.unlock()
    }

    func finish() {
        lock.lock()
        guard !completed else {
            lock.unlock()
            return
        }
        completed = true
        let cont = continuation
        continuation = nil
        let tasks = subtasks
        subtasks.removeAll()
        lock.unlock()
        for task in tasks { task.cancel() }
        cont?.resume()
    }
}
