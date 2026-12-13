//
//  StreamFallbackTests.swift
//  ApolloTubeTests
//
//  Created by 686udjie on 03/10/2026.
//

import Foundation
import Testing

@testable import ApolloTube

private func cachedResult(videoId: String, expiresInSeconds: Int = 3600) -> PlaybackResult {
    PlaybackResult(
        streamUrl: "https://example/s",
        itag: 251,
        mimeType: "audio/webm",
        bitrate: 160000,
        audioQuality: "AUDIO_QUALITY_HIGH",
        videoId: videoId,
        title: "t",
        author: "a",
        duration: 213,
        expiresInSeconds: expiresInSeconds,
        clientName: "WEB",
        musicVideoType: nil,
        hasVideoContent: false,
        muxedStreamUrl: nil,
        loudnessDb: nil
    )
}

@Suite("StreamFallback")
struct StreamFallbackTests {
    @Test("Policy and request presets")
    func presets() {
        #expect(FallbackPolicy.playback.useCache == true)
        #expect(FallbackPolicy.playback.preferAAC == false)
        #expect(FallbackPolicy.download.useCache == false)
        #expect(FallbackPolicy.download.preferAAC == true)

        let playback = StreamResolveRequest.playback(videoId: "v")
        #expect(playback.chain.count == ClientFallbackChain.preferred.count)
        #expect(playback.policy.useCache == true)

        let download = StreamResolveRequest.download(videoId: "v")
        #expect(download.options.forDownload == true)
        #expect(download.chain.count == ClientFallbackChain.forDownload.count)
        #expect(download.policy.preferAAC == true)
    }

    @Test("mpv EDL escapes URLs by length")
    func edl() {
        let edl = StreamFallback.combineVideoAndAudio(
            videoURL: "https://example/v?a=1;b=2",
            audioURL: "https://example/a",
            duration: 213
        )
        #expect(edl.hasPrefix("edl://"))
        #expect(edl.contains("https://example/v?a=1;b=2"))
        #expect(edl.contains("https://example/a"))
        #expect(edl.contains(",length=213"))
    }

    @Test("resolveFormatURL passes direct URLs, throws without cipher providers")
    func formatURL() async {
        let direct = try? JSONDecoder().decode(
            Format.self,
            from: Data(#"{"itag":18,"url":"https://example/m"}"#.utf8)
        )
        #expect(await (try? StreamFallback.resolveFormatURL(direct!)) == "https://example/m")

        let ciphered = try? JSONDecoder().decode(
            Format.self,
            from: Data(#"{"itag":22,"signatureCipher":"url=https%3A%2F%2Fexample%2F&s=abc&sp=sig"}"#.utf8)
        )
        do {
            _ = try await StreamFallback.resolveFormatURL(ciphered!)
            Issue.record("expected noStreamUrl")
        } catch let error as StreamError {
            #expect(error.errorDescription == StreamError.noStreamUrl.errorDescription)
        } catch {
            Issue.record("wrong error: \(error)")
        }
    }

    @Test("Cache hit returns without network")
    func cacheHit() async throws {
        let cache = StreamCache()
        let client = InnerTubeClient(config: .youtube)
        await cache.set(videoId: "cached-v", result: cachedResult(videoId: "cached-v"), context: .init(chain: [], sessionScope: await client.streamSessionSnapshot().scope))
        let request = StreamResolveRequest(videoId: "cached-v", chain: [], policy: .playback)
        let result = try await StreamFallback.resolveFirstValid(request, using: client, cache: cache)
        #expect(result.itag == 251)
    }

    @Test("Fallback may reuse only a still-fresh cached URL")
    func expiredFallback() async throws {
        let cache = StreamCache()
        let client = InnerTubeClient(config: .youtube)
        await cache.set(videoId: "expired-v", result: cachedResult(videoId: "expired-v"), context: .init(chain: [], sessionScope: await client.streamSessionSnapshot().scope))
        var policy = FallbackPolicy.playback
        policy.useCache = false
        let request = StreamResolveRequest(videoId: "expired-v", chain: [], policy: policy)
        let result = try await StreamFallback.resolveFirstValid(request, using: client, cache: cache)
        #expect(result.videoId == "expired-v")
    }

    @Test("Short or unknown lifetimes never become five-minute cache entries")
    func shortLifetime() async {
        let cache = StreamCache()
        for lifetime in [0, 1, 5] {
            await cache.set(videoId: "short", result: cachedResult(videoId: "short", expiresInSeconds: lifetime))
            #expect(await cache.get(videoId: "short") == nil)
            #expect(await cache.getExpired(videoId: "short") == nil)
        }
        await cache.set(videoId: "short", result: cachedResult(videoId: "short", expiresInSeconds: 6))
        #expect(await cache.get(videoId: "short") != nil)
        try? await Task.sleep(for: .milliseconds(1100))
        #expect(await cache.getExpired(videoId: "short") == nil)
    }

    @Test("Signed URL lifetime never exceeds earliest absolute expiry")
    func signedLifetime() {
        let now = Date(timeIntervalSince1970: 1000)
        func ttl(_ reported: Int, _ urls: [String]) -> Int? {
            StreamCache.safeLifetime(reported: reported, urls: urls, now: now)
        }
        #expect(ttl(3600, ["https://example/s?expire=1120"]) == 60)
        #expect(ttl(3600, ["https://example/s?expire=1120", "https://example/v?expire=1090"]) == 30)
        #expect(ttl(3600, ["https://example/s?expire=999"]) == nil)
        #expect(ttl(3600, ["https://example/s?expire=invalid"]) == nil)
        #expect(ttl(3600, ["https://example/s?expire=1200&expire=1090"]) == 30)
        #expect(ttl(6, ["https://example/s"]) == 1)
        #expect(ttl(3600, ["https://example/s"]) == 3540)
    }

    @Test("Cache policy isolates quality, client chain and validation")
    func cacheContext() async {
        let cache = StreamCache()
        let context = StreamCache.Context(audioQuality: .high)
        await cache.set(videoId: "v", result: cachedResult(videoId: "v"), context: context)
        #expect(await cache.get(videoId: "v", context: context) != nil)
        #expect(await cache.get(videoId: "v", context: .init(audioQuality: .low)) == nil)
        #expect(await cache.get(videoId: "v", context: .init(audioQuality: .high, videoQuality: .p720)) == nil)
        #expect(await cache.get(videoId: "v", context: .init(audioQuality: .high, chain: [])) == nil)
        #expect(await cache.getExpired(videoId: "v", context: .init(audioQuality: .high, validateStreams: false)) == nil)
        await cache.set(videoId: "v", result: cachedResult(videoId: "v", expiresInSeconds: 10), context: context, elapsedSeconds: 5)
        #expect(await cache.get(videoId: "v", context: context) == nil)
    }

    @Test("Client health isolates versions and expires")
    func clientHealth() {
        let health = FallbackSessionHealth()
        let now = ContinuousClock().now
        health.markUnsupported(.androidVr1_65_10, now: now)
        #expect(health.isUnsupported(.androidVr1_65_10, now: now))
        #expect(!health.isUnsupported(.androidVr1_61_48, now: now))
        #expect(!health.isUnsupported(.androidVr1_65_10, now: now.advanced(by: .seconds(300))))
    }

    @Test("Extraction diagnostics classify without exposing server payload")
    func failureClassification() {
        #expect(StreamFailureKind.classify(StreamError.unplayable(reason: "Client no longer supported")) == .unsupportedClient)
        #expect(StreamFailureKind.classify(StreamError.unplayable(reason: "Sign in to confirm you are not a bot")) == .botChallenge)
        #expect(StreamFailureKind.classify(StreamError.unplayable(reason: "Sign in")) == .authenticationRequired)
        #expect(StreamFailureKind.classify(HttpError.status(400, Data())) == .httpClient)
        #expect(StreamFailureKind.classify(InnerTubeError.httpError(statusCode: 400, data: Data())) == .httpClient)
        #expect(StreamFailureKind.classify(InnerTubeError.httpError(statusCode: 429, data: Data())) == .rateLimited)
        #expect(StreamFailureKind.classify(InnerTubeError.httpError(statusCode: 503, data: Data())) == .httpServer)
        #expect(StreamFailureKind.classify(InnerTubeError.sessionExpired) == .authenticationRequired)
        #expect(StreamFailureKind.classify(InnerTubeError.invalidResponse) == .transport)
        #expect(StreamFailureKind.classify(HttpError.status(429, Data())) == .rateLimited)
        #expect(StreamFailureKind.classify(HttpError.status(503, Data())) == .httpServer)
        #expect(StreamFailureKind.classify(CipherError.hashNotFound) == .cipher)
        #expect(StreamFailureKind.classify(URLError(.timedOut)) == .timeout)
        #expect(StreamFailureKind.classify(URLError(.cancelled)) == .cancelled)
        #expect(StreamFailureKind.classify(StreamError.noStreams) == .noFormats)
    }

    @Test("Session revision changes on auth and region updates")
    func sessionRevision() async {
        let client = InnerTubeClient(config: .youtube)
        let initial = await client.streamSessionSnapshot()
        #expect(initial.revision == 0)
        #expect(initial.anonymous)
        let locale = YouTubeLocale(gl: "CO", hl: "es")
        await client.updateLocale(locale)
        let regional = await client.streamSessionSnapshot()
        #expect(regional.revision == initial.revision + 1)
        await client.updateLocale(locale)
        #expect(await client.streamSessionSnapshot().revision == regional.revision)
        await client.updateAuth(AuthState(cookies: ["SID": "synthetic"]))
        let signed = await client.streamSessionSnapshot()
        #expect(!signed.anonymous)
        #expect(signed.revision == regional.revision + 1)
        await client.updateAuth(.guest)
        let guest = await client.streamSessionSnapshot()
        #expect(guest.anonymous)
        #expect(guest.revision == signed.revision + 1)
    }

    @Test("Changed session cannot reuse original cached stream")
    func changedSessionCache() async {
        let cache = StreamCache()
        let client = InnerTubeClient(config: .youtube)
        let request = StreamResolveRequest(videoId: "session-v", chain: [])
        await cache.set(videoId: "session-v", result: cachedResult(videoId: "session-v"), context: .init(chain: [], sessionScope: await client.streamSessionSnapshot().scope))
        #expect((try? await StreamFallback.resolveFirstValid(request, using: client, cache: cache)) != nil)
        await client.updateLocale(YouTubeLocale(gl: "CO", hl: "es"))
        #expect((try? await StreamFallback.resolveFirstValid(request, using: client, cache: cache)) == nil)
    }

    @Test("Cancelled request cannot return a cached stream")
    func cancelledCacheHit() async {
        let cache = StreamCache()
        let client = InnerTubeClient(config: .youtube)
        let request = StreamResolveRequest(videoId: "cancelled-v", chain: [])
        await cache.set(videoId: "cancelled-v", result: cachedResult(videoId: "cancelled-v"), context: .init(chain: [], sessionScope: await client.streamSessionSnapshot().scope))
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            do {
                _ = try await StreamFallback.resolveFirstValid(request, using: client, cache: cache)
                return false
            } catch is CancellationError {
                return true
            } catch {
                return false
            }
        }
        #expect(await task.value)
    }

    @Test("Anonymous cache is isolated by instance and restored after region changes")
    func scopedCache() async {
        let cache = StreamCache()
        let first = InnerTubeClient(config: .youtube)
        let second = InnerTubeClient(config: .youtube)
        let request = StreamResolveRequest(videoId: "scope-v", chain: [])
        let original = StreamCache.Context(chain: [], sessionScope: await first.streamSessionSnapshot().scope)
        await cache.set(videoId: "scope-v", result: cachedResult(videoId: "scope-v"), context: original)
        #expect((try? await StreamFallback.resolveFirstValid(request, using: first, cache: cache)) != nil)
        #expect((try? await StreamFallback.resolveFirstValid(request, using: second, cache: cache)) == nil)
        #expect(await cache.get(videoId: "scope-v") == nil)
        await first.updateLocale(YouTubeLocale(gl: "CO", hl: "es"))
        #expect((try? await StreamFallback.resolveFirstValid(request, using: first, cache: cache)) == nil)
        let fresh = StreamCache.Context(chain: [], sessionScope: await first.streamSessionSnapshot().scope)
        await cache.set(videoId: "scope-v", result: cachedResult(videoId: "scope-v"), context: fresh)
        #expect((try? await StreamFallback.resolveFirstValid(request, using: first, cache: cache)) != nil)
        #expect(await cache.get(videoId: "scope-v", context: original) == nil)
        #expect(StreamCache.safeLifetime(reported: 59, urls: ["https://example/s"], now: Date(), originalLifetime: 120) == nil)
    }

    @Test("Empty chain with no cache throws allClientsFailed")
    func emptyChain() async {
        let client = InnerTubeClient(config: .youtube)
        let request = StreamResolveRequest(
            videoId: "missing-v",
            chain: [],
            policy: FallbackPolicy(
                useCache: false,
                storeInCache: false,
                validateStreams: false,
                expiredCacheFallback: false,
                preferAAC: false
            )
        )
        do {
            _ = try await StreamFallback.resolveFirstValid(request, using: client, cache: StreamCache())
            Issue.record("expected throw")
        } catch let error as StreamError {
            #expect(error.errorDescription == StreamError.allClientsFailed.errorDescription)
        } catch {
            Issue.record("wrong error: \(error)")
        }
    }
}
