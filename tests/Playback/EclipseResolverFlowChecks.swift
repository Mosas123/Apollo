import Foundation

// Only the diagnostic sink is stubbed; matching/recovery policy is extracted from production.
enum Log {
    struct Sink: Sendable { func info(_ message: String) {} }
    static let player = Sink()
}
enum MusicQualityMode: Sendable { case auto, off, high, cd, lossless }
enum EclipseStreamGate { enum Priority: Sendable { case normal } }
struct MusicAddonInstallation: Sendable {
    let fixture: ProviderFixture
    var key: String { "fixture" }
    var cacheNamespace: String { "0|7:fixture" }
}
actor AddonAlbumCache {
    static let shared = AddonAlbumCache()
    func get(_ key: String) -> [AddonTrack]? { nil }
}
actor ProviderFixture {
    let direct: AddonTrack?
    let tracks: [AddonTrack]
    let lookup: String?
    let streams: [String: AddonStream]
    var calls: [String] = []
    let pauseAt: String?
    private var paused = false
    private var releaseGate: CheckedContinuation<Void, Never>?
    private var arrivalGate: CheckedContinuation<Void, Never>?
    init(direct: AddonTrack?, tracks: [AddonTrack], lookup: String?, streams: [String: AddonStream], pauseAt: String? = nil) {
        self.direct = direct; self.tracks = tracks; self.lookup = lookup; self.streams = streams
        self.pauseAt = pauseAt
    }
    private func record(_ call: String) async {
        calls.append(call)
        guard call == pauseAt, !paused else { return }
        await withCheckedContinuation { continuation in
            releaseGate = continuation
            paused = true
            arrivalGate?.resume()
            arrivalGate = nil
        }
    }
    func waitForPause() async {
        if paused { return }
        await withCheckedContinuation { arrivalGate = $0 }
    }
    func release() {
        releaseGate?.resume()
        releaseGate = nil
    }
    func identity() async -> AddonTrack? { await record("resolve"); return direct }
    func search() async -> [AddonTrack] { await record("search"); return tracks }
    func isrc() async -> String? { await record("isrc"); return lookup }
    func stream(_ id: String, quality: AddonStreamQuality) async throws -> AddonStream {
        await record("stream:" + id + ":" + quality.rawValue)
        guard let stream = streams[id] else { throw FixtureError.miss }
        return stream
    }
    func snapshot() -> [String] { calls }
}
enum FixtureError: Error { case miss }
struct MusicAddonClient: Sendable {
    let fixture: ProviderFixture
    init(installation: MusicAddonInstallation) throws { fixture = installation.fixture }
    func resolveIdentity(title: String, artist: String, durationSeconds: Int?, isrc: String?) async -> AddonTrack? { await fixture.identity() }
    func lookupRecordingID(isrc: String?) async -> String? { await fixture.isrc() }
    func search(_ query: String, limit: Int, requestedQuality: AddonStreamQuality? = nil) async throws -> [AddonTrack] { await fixture.search() }
    func resolveStream(type: String, id: String, preferAtmos: Bool, quality: AddonStreamQuality,
                       allowHiRes: Bool, requireLossless: Bool = false,
                       priority: EclipseStreamGate.Priority) async throws -> AddonStream {
        try await fixture.stream(id, quality: quality)
    }
}
@main
struct EclipseResolverFlowChecks {
    static func main() async {
        let code = "USABC2400001"
        func track(_ id: String, title: String = "Example Song", isrc: String? = nil) -> AddonTrack {
            .init(installationKey: "fixture", type: "track", id: id, title: title,
                  poster: nil, detail: nil, artist: "Example Artist", durationSeconds: 180, isrc: isrc)
        }
        func stream(_ lossy: Bool, encrypted: Bool = false) -> AddonStream {
            .init(kind: .url(URL(string: "https://example.invalid/audio")!), mimeType: lossy ? "audio/aac" : "audio/flac",
                  bitrate: 320000, qualityTier: lossy ? "High" : "Lossless", isEncrypted: encrypted)
        }
        var count = 0
        for lossy in [true, false] {
            let q = lossy ? "high" : "lossless"
            let a = track("a"), b = track("b"), wrong = track("wrong", title: "Unrelated Recording")
            let good = stream(lossy)
            let cases: [(AddonTrack?, [AddonTrack], String?, [String: AddonStream], String?, [String])] = [
                (a, [b], "b", ["a": good], "a", ["resolve", "stream:a:" + q]),
                (nil, [a,b], "b", ["b": good], "b", ["resolve","search","isrc","stream:b:" + q]),
                (nil, [a,wrong], "wrong", ["a": good], "a", ["resolve","search","stream:a:" + q]),
                (nil, [a,b], "unknown", ["a": good], "a", ["resolve","search","isrc","stream:a:" + q]),
                (nil, [a,b], "b", ["b": stream(lossy, encrypted: true),"a": good], "a", ["resolve","search","isrc","stream:b:" + q,"stream:a:" + q]),
                (a, [a,b], "a", ["b": good], "b", ["resolve","stream:a:" + q,"search","stream:b:" + q]),
                (nil, [track("a", isrc: code),b], "b", ["a": good], "a", ["resolve","search","stream:a:" + q]),
                (nil, [wrong], "wrong", ["wrong": good], nil, ["resolve","search"])
            ]
            for (direct, tracks, lookup, streams, expected, calls) in cases {
                let fixture = ProviderFixture(direct: direct, tracks: tracks, lookup: lookup, streams: streams)
                let result = await ResolverFlowExtract.run(installation: .init(fixture: fixture), lossy: lossy, isrc: code)
                let actual = await fixture.snapshot()
                precondition(result?.track.id == expected, "Unexpected candidate: " + String(describing: result?.track.id))
                precondition(actual == calls, "Unexpected calls: " + actual.joined(separator: ","))
                count += 1
            }
        }
        print("ECLIPSE_RESOLVER_FLOW_PASS cases=\(count)")
        var cancellationCount = 0
        for lossy in [true, false] {
            let q = lossy ? "high" : "lossless"
            let a = track("a"), b = track("b")
            let good = stream(lossy)
            let cases: [(AddonTrack?, String, [String])] = [
                (nil, "resolve", ["resolve"]),
                (nil, "search", ["resolve","search"]),
                (nil, "isrc", ["resolve","search","isrc"]),
                (a, "stream:a:" + q, ["resolve","stream:a:" + q]),
                (nil, "stream:b:" + q, ["resolve","search","isrc","stream:b:" + q])
            ]
            for (direct, pauseAt, expectedCalls) in cases {
                let fixture = ProviderFixture(direct: direct, tracks: [a,b], lookup: "b",
                                              streams: ["a": good,"b": good], pauseAt: pauseAt)
                let task = Task {
                    await ResolverFlowExtract.run(installation: .init(fixture: fixture), lossy: lossy, isrc: code)
                }
                await fixture.waitForPause()
                task.cancel()
                await fixture.release()
                let result = await task.value
                let actual = await fixture.snapshot()
                precondition(result == nil, "Cancelled resolver published a match")
                precondition(actual == expectedCalls, "Post-cancellation request: " + actual.joined(separator: ","))
                cancellationCount += 1
            }
        }
        print("ECLIPSE_RESOLVER_CANCELLATION_PASS cases=\(cancellationCount)")
        var rankingCount = 0
        for lossy in [true, false] {
            let q = lossy ? "high" : "lossless"
            let a = track("a"), positive = track("b", isrc: code)
            let good = stream(lossy)
            for tracks in [[a, positive], [positive, a], [a, track("a", isrc: code), positive]] {
                let expected = tracks.count == 3 ? "a" : "b"
                let fixture = ProviderFixture(direct: nil, tracks: tracks, lookup: "unknown", streams: ["a": good, "b": good])
                let result = await ResolverFlowExtract.run(installation: .init(fixture: fixture), lossy: lossy, isrc: code)
                let calls = await fixture.snapshot()
                precondition(result?.track.id == expected)
                precondition(result?.track.isrc == code)
                precondition(calls == ["resolve","search","stream:" + expected + ":" + q])
                rankingCount += 1
            }
        }
        print("ECLIPSE_POSITIVE_ISRC_RANK_PASS cases=\(rankingCount)")
        let key = ResolverFlowExtract.testCacheKey(isrc: code, requireCD: false, preferAtmos: false, preferHiRes: false)
        let variants: [(String?, Bool, Bool, Bool, Bool)] = [
            ("us-abc-24-00001", false, false, false, true),
            ("USABC2400002", false, false, false, false),
            (nil, false, false, false, false),
            ("invalid", false, false, false, false),
            (code, true, false, false, false),
            (code, false, true, false, false),
            (code, false, false, true, false)
        ]
        for (isrc, cd, atmos, hires, equal) in variants {
            precondition((ResolverFlowExtract.testCacheKey(isrc: isrc, requireCD: cd, preferAtmos: atmos, preferHiRes: hires) == key) == equal)
        }
        print("ECLIPSE_RESOLVER_CACHE_KEY_PASS cases=\(variants.count)")
        var budgetCount = 0
        for lossy in [true, false] {
            let q = lossy ? "high" : "lossless"
            var b = track("b"), c = track("c")
            b.durationSeconds = 182; c.durationSeconds = 184
            let fixture = ProviderFixture(direct: track("direct"), tracks: [track("a"),b,c], lookup: "b", streams: [:])
            let result = await ResolverFlowExtract.run(installation: .init(fixture: fixture), lossy: lossy, isrc: code)
            let calls = await fixture.snapshot()
            precondition(result == nil)
            precondition(calls == ["resolve","stream:direct:" + q,"search","isrc","stream:b:" + q,"stream:a:" + q])
            budgetCount += 1
        }
        print("ECLIPSE_RESOLVER_BUDGET_PASS cases=\(budgetCount)")
        // Provider reports a valid AAC offer, but its URL is not reachable.
        // Continue through the existing candidate budget instead of publishing it.
        let dead = URL(string: "https://example.invalid/dead")!
        let live = URL(string: "https://example.invalid/live")!
        let redirected = URL(string: "https://example.invalid/final")!
        let first = AddonStream(kind: .url(dead), mimeType: "audio/mp4", bitrate: 320000, qualityTier: "High")
        let second = AddonStream(kind: .url(live), mimeType: "audio/mp4", bitrate: 320000, qualityTier: "High")
        let fixture = ProviderFixture(direct: track("a"), tracks: [track("b")], lookup: nil, streams: ["a": first, "b": second])
        let winner = await ResolverFlowExtract.run(installation: .init(fixture: fixture), lossy: true, isrc: code,
            verifyURL: { $0 == live ? redirected : nil })
        precondition(winner?.track.id == "b" && winner?.verifiedURL == redirected)
        let calls = await fixture.snapshot()
        precondition(calls == ["resolve", "stream:a:high", "search", "stream:b:high"])
        let allFail = ProviderFixture(direct: track("a"), tracks: [track("b")], lookup: nil, streams: ["a": first, "b": second])
        let none = await ResolverFlowExtract.run(installation: .init(fixture: allFail), lossy: true, isrc: code, verifyURL: { _ in nil })
        precondition(none == nil)
        print("ECLIPSE_VERIFIED_CARRIER_PASS cases=2")
    }
}
