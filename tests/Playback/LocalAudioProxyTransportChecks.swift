import Foundation
import Network

/// Controlled checks for the build 1057 proxy incident (Apollo #91): which
/// failure signatures the real `LocalAudioProxy` can produce.
///
/// On the device every failed open was `http.range networkError -1004` with
/// zero bytes in 0–18 ms, three attempts, then `probe.open code=-5`. These
/// checks show that a live proxy never answers that way: a dead upstream is
/// an HTTP 502, an evicted stream an HTTP 404, and cached chunks are still
/// served while the upstream is down. Only a loopback port with nothing
/// listening gives -1004, at once, with no bytes.
@main
struct LocalAudioProxyTransportChecks {
    static let chunk = Int(LocalAudioProxy.chunkSize)
    static let session = URLSession(configuration: .ephemeral)

    static func main() async {
        let body = Data((0..<(3 * chunk)).map { UInt8($0 % 251) })
        let upstream = TestHTTPServer(body: body)
        guard let upstreamPort = await upstream.start() else { fail("the test upstream did not start") }
        let source = "http://127.0.0.1:\(upstreamPort)/track.flac"

        guard let proxied = await LocalAudioProxy.shared.playbackURL(
            for: "track",
            sourceURL: source,
            mimeType: "audio/flac"
        ) else { fail("the proxy gave no playback URL") }
        check(proxied.url.host == "127.0.0.1", "the playback URL is loopback")
        check(!proxied.warmedChunk0, "nothing is warm before the first read")

        // 1. Live proxy, live upstream: 206 with the upstream's own bytes.
        let live = await get(proxied.url, range: 0...(chunk - 1))
        report("live proxy, live upstream", live)
        check(live.status == 206, "a live proxy answers 206")
        check(live.data == body.subdata(in: 0..<chunk), "the proxy returns the upstream's bytes")

        // 2. Live proxy, dead upstream.
        await upstream.stop()
        let uncached = await get(proxied.url, range: (2 * chunk)...(2 * chunk + 1023))
        report("live proxy, dead upstream, uncached chunk", uncached)
        check(uncached.errorCode == nil && uncached.status == 502, "a dead upstream is an HTTP 502, not a socket error")
        let cached = await get(proxied.url, range: 0...1023)
        report("live proxy, dead upstream, cached chunk", cached)
        check(cached.status == 206, "cached chunks are still served while the upstream is down")
        check(cached.data == body.subdata(in: 0..<1024), "and they are the right bytes")

        // 3. Live proxy, unknown stream token: 404.
        guard var unknown = URLComponents(url: proxied.url, resolvingAgainstBaseURL: false) else { fail("URL") }
        unknown.path = "/stream/0000.flac"
        let missing = await get(unknown.url!, range: 0...1023)
        report("live proxy, unknown stream", missing)
        check(missing.errorCode == nil && missing.status == 404, "an evicted or unknown stream is an HTTP 404")

        // 4. A loopback port whose listener is gone: the device's signature.
        let vanished = TestHTTPServer(body: Data())
        guard let deadPort = await vanished.start() else { fail("the second listener did not start") }
        await vanished.stop()
        guard var dead = URLComponents(url: proxied.url, resolvingAgainstBaseURL: false) else { fail("URL") }
        dead.port = Int(deadPort)
        for attempt in 1...3 {
            let refused = await get(dead.url!, range: 0...(chunk - 1))
            report("loopback port with no listener, attempt \(attempt)", refused)
            check(refused.errorCode == NSURLErrorCannotConnectToHost, "nothing listening is -1004 (cannot connect)")
            check(refused.data.isEmpty, "with zero bytes")
            check(refused.ms < 250, "and fails at once, without a timeout")
        }

        // 5. The proxy itself is still fine: it was never the dead port.
        let still = await get(proxied.url, range: 0...1023)
        check(still.status == 206, "the proxy's own port still answers")

        // 6. The device diagnostic tells the two apart: its loopback probe
        // answers "ok" on the live proxy and "refused" on a dead port.
        let liveProbe = await LocalAudioProxy.shared.diagnoseLoopback(reason: "test")
        check(liveProbe == "ok", "the probe reaches a live proxy, got \(liveProbe)")
        let deadProbe = await LocalAudioProxy.probe(port: deadPort)
        print("probe of a port with no listener: \(deadProbe)")
        check(
            deadProbe.hasPrefix("refused") || deadProbe.hasPrefix("failed"),
            "the probe reports a dead port, got \(deadProbe)"
        )

        checkHealthPolicy()
        checkLookaheadAndRefreshPolicy()
        await checkAlignedSeek(body: body)
        await checkRefusal(body: body)
        await checkRejectionWithoutRefresher(body: body)
        await checkSourceRefresh(body: body)
        await checkRefreshToAnotherFile(body: body)
        await checkRecovery(body: body, deadPort: deadPort)
        print("LocalAudioProxy transport checks passed")
    }

    /// When a port must be proven, and the rebind budget.
    static func checkHealthPolicy() {
        var policy = ProxyHealthPolicy()
        check(policy.needsProbe(now: 0), "a new listener is checked before its first URL")
        policy.confirmed(now: 100)
        check(!policy.needsProbe(now: 105), "a port that served 5 s ago is trusted")
        check(policy.needsProbe(now: 111), "after 10 s without traffic it is checked again")
        policy.markSuspect()
        check(policy.needsProbe(now: 101), "a lifecycle change makes it suspect at once")
        for attempt in 0..<3 {
            check(policy.takeRebind(now: 200 + Double(attempt)), "rebind \(attempt + 1) of 3 is allowed")
        }
        check(!policy.takeRebind(now: 203), "a fourth rebind within 60 s is refused")
        check(policy.isBypassing(now: 204), "and starts a bypass to direct URLs")
        check(!policy.isBypassing(now: 264), "that ends after 60 s")
        check(policy.takeRebind(now: 261), "rebinds are allowed again once old ones age out")
        check(
            ProxyHealthPolicy.isDefinitelyDead("refused(POSIXErrorCode(rawValue: 61): Connection refused)"),
            "the device's refused probe means dead"
        )
        check(!ProxyHealthPolicy.isDefinitelyDead("timeout"), "a timeout is probed again first")
        print("health policy: ok")
    }

    /// Build 1062 seek: ApoloEngine read 1 MiB from where the seek landed,
    /// then 19 KB earlier. Each read is now served from the aligned chunk
    /// holding its start (up to that chunk's end), fetched once and kept.
    static func checkAlignedSeek(body: Data) async {
        let upstream = TestHTTPServer(body: body)
        guard let port = await upstream.start() else { fail("the seek upstream did not start") }
        let proxy = LocalAudioProxy.shared
        guard let stream = await proxy.playbackURL(
            for: "seek", sourceURL: "http://127.0.0.1:\(port)/seek.flac", mimeType: "audio/flac"
        ) else { fail("no URL for the seek stream") }
        // The probe read learns the size, as on the device.
        let probe = await get(stream.url, range: 0...1023)
        check(probe.status == 206, "the probe read plays")

        let landing = chunk + 19_410
        let first = await get(stream.url, range: landing...(landing + chunk - 1))
        report("unaligned 1 MiB read across two chunks", first)
        check(first.status == 206, "an unaligned read is served")
        check(first.data == body.subdata(in: landing..<(2 * chunk)), "up to the end of its chunk, with the right bytes")

        let requestsBefore = upstream.requestCount
        let earlier = chunk
        let second = await get(stream.url, range: earlier...(earlier + chunk - 1))
        check(second.status == 206 && second.data == body.subdata(in: earlier..<(2 * chunk)),
              "a read 19 KB earlier is served from the same chunk")
        let rest = await get(stream.url, range: (2 * chunk)...(3 * chunk - 1))
        check(rest.status == 206 && rest.data == body.subdata(in: (2 * chunk)..<(3 * chunk)),
              "and the read from the next boundary gets the next chunk")
        check(
            upstream.requestCount - requestsBefore <= 1,
            "only the next chunk is fetched (often ahead already), never a chunk twice"
        )
        await upstream.stop()
        print("aligned seek: ok")
    }

    /// Build 1062: YouTube answered 403 after the first MiB. The proxy
    /// passes the 403 on and recovery says the source refused the URL, so
    /// the app re-resolves instead of retrying the same URL twice.
    static func checkRefusal(body: Data) async {
        let upstream = TestHTTPServer(body: body, refuseFrom: chunk)
        guard let port = await upstream.start() else { fail("the refusing upstream did not start") }
        let proxy = LocalAudioProxy.shared
        guard let stream = await proxy.playbackURL(
            for: "expired", sourceURL: "http://127.0.0.1:\(port)/expired.webm", mimeType: "audio/webm"
        ) else { fail("no URL for the refused stream") }
        let head = await get(stream.url, range: 0...1023)
        check(head.status == 206, "the first MiB still plays")
        let refused = await get(stream.url, range: chunk...(chunk + 1023))
        report("source refuses the second MiB", refused)
        check(refused.status == 403, "the proxy passes the source's 403 on, not a 502")
        let again = await get(stream.url, range: (chunk + 2048)...(chunk + 4095))
        check(again.status == 403, "and keeps answering 403 for that URL")
        guard let recovery = await proxy.recoverPlaybackURL(after: stream.url) else {
            fail("no recovery for a refused source")
        }
        check(recovery.sourceRefusal == 403, "recovery reports the refusal")
        check(!recovery.viaProxy, "and offers no loopback retry")
        await upstream.stop()
        print("refusal: ok")
    }

    /// How far ahead the proxy reads, and when it may ask for a fresh link.
    static func checkLookaheadAndRefreshPolicy() {
        check(ProxyLookaheadPolicy.depth(lastFetchMs: nil, refreshable: false) == 1, "a new stream reads one chunk ahead")
        check(ProxyLookaheadPolicy.depth(lastFetchMs: 12, refreshable: false) == 1, "a fast source stays at one")
        check(
            ProxyLookaheadPolicy.depth(lastFetchMs: 1_351, refreshable: false) == 2,
            "build 1063's 1.35 s MiB reads two ahead"
        )
        check(ProxyLookaheadPolicy.depth(lastFetchMs: nil, refreshable: true) == 2, "an external source reads two ahead")
        check(ProxyLookaheadPolicy.maxDepth == 2, "and never more than two")

        check(SourceRefreshPolicy.refreshes(400), "the add-on's 400 asks for a fresh link")
        check(SourceRefreshPolicy.refreshes(403) && SourceRefreshPolicy.refreshes(410), "so do refusals")
        check(!SourceRefreshPolicy.refreshes(500) && !SourceRefreshPolicy.refreshes(416), "a busy server or a bad range does not")
        check(SourceRefreshPolicy.allows(previous: [0, 10], now: 20), "a third refresh within two minutes is allowed")
        check(!SourceRefreshPolicy.allows(previous: [0, 10, 20], now: 30), "a fourth is not")
        check(SourceRefreshPolicy.allows(previous: [0, 10, 20], now: 121), "once the first ages out, one more is")
        check(SourceRefreshPolicy.sameSource(knownTotal: 35_412_000, freshTotal: 35_412_000), "the same size is the same file")
        check(!SourceRefreshPolicy.sameSource(knownTotal: 35_412_000, freshTotal: 70_000_000), "another size is another file")
        check(!SourceRefreshPolicy.sameSource(knownTotal: 35_412_000, freshTotal: nil), "an unknown size is not proof")
        check(SourceRefreshPolicy.sameSource(knownTotal: nil, freshTotal: 10), "before any size is known, any file will do")
        print("lookahead and refresh policy: ok")
    }

    /// A 400 on a stream that cannot refresh (YouTube through the proxy)
    /// behaves as before: a failed fetch, a 502, no refusal reported.
    static func checkRejectionWithoutRefresher(body: Data) async {
        let upstream = TestHTTPServer(body: body, refuseFrom: chunk, refuseStatus: 400)
        guard let port = await upstream.start() else { fail("the 400 upstream did not start") }
        let proxy = LocalAudioProxy.shared
        guard let stream = await proxy.playbackURL(
            for: "plain400", sourceURL: "http://127.0.0.1:\(port)/plain.webm", mimeType: "audio/webm"
        ) else { fail("no URL for the 400 stream") }
        let head = await get(stream.url, range: 0...1023)
        check(head.status == 206, "the first MiB plays")
        let rejected = await get(stream.url, range: chunk...(chunk + 1023))
        report("400 without a refresher", rejected)
        check(rejected.status == 502, "without a refresher a 400 is still a 502")
        guard let recovery = await proxy.recoverPlaybackURL(after: stream.url) else { fail("no recovery") }
        check(recovery.sourceRefusal == nil, "and recovery reports no refusal (mpv may retry it)")
        await upstream.stop()
        print("400 without refresher: ok")
    }

    /// Build 1063: the add-on server answered 400 at 3 MiB while the same
    /// file was fine elsewhere. The stream asks the app for a fresh link
    /// once, checks it is the same file, and the player never sees the 400.
    static func checkSourceRefresh(body: Data) async {
        let rejecting = TestHTTPServer(body: body, refuseFrom: chunk, refuseStatus: 400)
        let fresh = TestHTTPServer(body: body)
        guard let oldPort = await rejecting.start(),
              let freshPort = await fresh.start() else { fail("the refresh upstreams did not start") }
        let freshURL = URL(string: "http://127.0.0.1:\(freshPort)/fresh.flac")!
        let refreshes = RequestCounter()
        let proxy = LocalAudioProxy.shared
        guard let stream = await proxy.playbackURL(
            for: "addon:refresh",
            sourceURL: "http://127.0.0.1:\(oldPort)/old.flac",
            mimeType: "audio/flac",
            refresher: {
                refreshes.increment()
                return freshURL
            }
        ) else { fail("no URL for the refreshable stream") }

        let head = await get(stream.url, range: 0...(chunk - 1))
        check(head.status == 206 && head.data == body.subdata(in: 0..<chunk), "the first MiB plays from the old link")
        let second = await get(stream.url, range: chunk...(2 * chunk - 1))
        report("old link answers 400, fresh link to the same file", second)
        check(second.status == 206, "the player never sees the 400")
        check(second.data == body.subdata(in: chunk..<(2 * chunk)), "the fresh link's bytes are the same file's")
        let third = await get(stream.url, range: (2 * chunk)...(3 * chunk - 1))
        check(third.status == 206 && third.data == body.subdata(in: (2 * chunk)..<(3 * chunk)), "and the rest plays on")
        check(refreshes.value == 1, "one refresh for all the rejected reads, got \(refreshes.value)")
        let mpvSource = await proxy.directSource(for: stream.url)
        check(mpvSource == freshURL, "a later mpv fallback gets the fresh link, not the rejected one")
        await rejecting.stop()
        await fresh.stop()
        print("source refresh: ok")
    }

    /// A fresh link to another file (another size: another quality or
    /// another recording) is never spliced in. The player gets the 400 and
    /// recovery reports it, so the app starts the song again from a new
    /// source at the same position instead of mpv on the rejected link.
    static func checkRefreshToAnotherFile(body: Data) async {
        let rejecting = TestHTTPServer(body: body, refuseFrom: chunk, refuseStatus: 400)
        let other = TestHTTPServer(body: body + Data(repeating: 7, count: 4096))
        guard let oldPort = await rejecting.start(),
              let otherPort = await other.start() else { fail("the mismatch upstreams did not start") }
        let otherURL = URL(string: "http://127.0.0.1:\(otherPort)/other.flac")!
        let refreshes = RequestCounter()
        let proxy = LocalAudioProxy.shared
        guard let stream = await proxy.playbackURL(
            for: "addon:mismatch",
            sourceURL: "http://127.0.0.1:\(oldPort)/old.flac",
            mimeType: "audio/flac",
            refresher: {
                refreshes.increment()
                return otherURL
            }
        ) else { fail("no URL for the mismatch stream") }
        let head = await get(stream.url, range: 0...1023)
        check(head.status == 206, "the first MiB plays")
        let rejected = await get(stream.url, range: chunk...(chunk + 1023))
        report("fresh link to another file", rejected)
        check(rejected.status == 400, "the player gets the source's 400, not another file's bytes")
        check(refreshes.value == 1, "the refresher is asked once, got \(refreshes.value)")
        guard let recovery = await proxy.recoverPlaybackURL(after: stream.url) else { fail("no recovery") }
        check(recovery.sourceRefusal == 400, "recovery reports the 400 so the app re-resolves")
        await rejecting.stop()
        await other.stop()
        print("refresh to another file: ok")
    }

    /// The build 1058 device sequence: the listener reports ready on a port
    /// iOS reclaimed. Before the fix every URL kept that port; now a
    /// lifecycle change or a failed open replaces it, keeping the cache.
    static func checkRecovery(body: Data, deadPort: UInt16) async {
        let upstream = TestHTTPServer(body: body)
        guard let upstreamPort = await upstream.start() else { fail("the second upstream did not start") }
        let source = "http://127.0.0.1:\(upstreamPort)/second.flac"
        let proxy = LocalAudioProxy.shared

        guard let first = await proxy.playbackURL(for: "second", sourceURL: source, mimeType: "audio/flac") else {
            fail("no URL for the second stream")
        }
        let firstRead = await get(first.url, range: 0...1023)
        check(firstRead.status == 206, "the second stream plays through the proxy")

        // The reclaimed state: trusted, ready, and refusing.
        await proxy.testingForceStalePort(deadPort)
        guard let stale = await proxy.playbackURL(for: "second", sourceURL: source, mimeType: "audio/flac") else {
            fail("no URL while the port is stale")
        }
        let staleRead = await get(stale.url, range: 0...1023)
        report("trusted stale port", staleRead)
        check(stale.url.port == Int(deadPort), "a trusted port is handed out unchecked (the device bug)")
        check(staleRead.errorCode == NSURLErrorCannotConnectToHost, "and refuses like the device (-1004)")

        // 1. Back in the foreground: checked and replaced before the next song.
        let change = await proxy.noteLifecycle("foreground")
        check(change?.old == deadPort, "the check reports the port it replaced")
        check(change.map { $0.new != deadPort } ?? false, "and the new one, for a paused song to move to")
        guard let fresh = await proxy.playbackURL(for: "second", sourceURL: source, mimeType: "audio/flac") else {
            fail("no URL after the foreground check")
        }
        let freshRead = await get(fresh.url, range: 0...1023)
        report("after the foreground check", freshRead)
        check(fresh.url.port != Int(deadPort), "the foreground check replaced the dead port")
        check(freshRead.status == 206 && freshRead.data == body.subdata(in: 0..<1024), "the new port serves the same bytes")
        check(fresh.url.lastPathComponent == first.url.lastPathComponent, "the stream token and its cache survive")

        // 2. A failed open with the stale URL gets a fresh loopback URL.
        await proxy.testingForceStalePort(deadPort)
        guard let recovered = await proxy.recoverPlaybackURL(after: stale.url) else { fail("no recovery URL") }
        let recoveredRead = await get(recovered.url, range: 0...1023)
        report("recovered after a failed open", recoveredRead)
        check(recovered.viaProxy && recovered.url.port != Int(deadPort), "the retry gets a fresh loopback URL")
        check(recovered.mimeType == "audio/flac", "with the stream's MIME type")
        check(recoveredRead.status == 206, "that works")

        // 3. A failure that was not the listener goes to the source itself.
        guard let direct = await proxy.recoverPlaybackURL(after: recovered.url) else { fail("no direct URL") }
        check(!direct.viaProxy && direct.url.absoluteString == source, "a live port that failed anyway retries direct")
        let mpvSource = await proxy.directSource(for: stale.url)
        check(mpvSource?.absoluteString == source, "mpv is given the source, never a loopback URL")

        // 4. The budget: a third rebind is allowed, a fourth starts a bypass.
        await proxy.testingForceStalePort(deadPort)
        await proxy.noteLifecycle("foreground")
        let bypassBefore = await proxy.testingIsBypassing()
        check(!bypassBefore, "a third rebind within a minute is still allowed")
        await proxy.testingForceStalePort(deadPort)
        await proxy.noteLifecycle("foreground")
        let bypassAfter = await proxy.testingIsBypassing()
        check(bypassAfter, "a fourth within a minute starts the bypass")
        let bypassed = await proxy.playbackURL(for: "second", sourceURL: source, mimeType: "audio/flac")
        check(bypassed == nil, "while bypassing, callers use the direct URL")
        guard let bypassRecovery = await proxy.recoverPlaybackURL(after: stale.url) else { fail("no bypass recovery") }
        check(!bypassRecovery.viaProxy, "and a failed open retries direct")
        await upstream.stop()
        print("recovery: ok")
    }

    struct Reply {
        var status: Int?
        var errorCode: Int?
        var data: Data
        var ms: Int
    }

    static func get(_ url: URL, range: ClosedRange<Int>) async -> Reply {
        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        request.setValue("bytes=\(range.lowerBound)-\(range.upperBound)", forHTTPHeaderField: "Range")
        let started = ContinuousClock.now
        do {
            let (data, response) = try await session.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode
            return Reply(status: status, errorCode: nil, data: data, ms: elapsedMs(since: started))
        } catch let error as URLError {
            return Reply(status: nil, errorCode: error.errorCode, data: Data(), ms: elapsedMs(since: started))
        } catch {
            return Reply(status: nil, errorCode: (error as NSError).code, data: Data(), ms: elapsedMs(since: started))
        }
    }

    static func elapsedMs(since start: ContinuousClock.Instant) -> Int {
        let parts = (ContinuousClock.now - start).components
        return Int(parts.seconds) * 1000 + Int(parts.attoseconds / 1_000_000_000_000_000)
    }

    static func report(_ label: String, _ reply: Reply) {
        let outcome = reply.status.map { "HTTP \($0)" } ?? "error \(reply.errorCode ?? 0)"
        print("\(label): \(outcome) bytes=\(reply.data.count) ms=\(reply.ms)")
    }

    static func check(_ condition: Bool, _ message: String) {
        if !condition { fail(message) }
    }

    static func fail(_ message: String) -> Never {
        print("FAIL: \(message)")
        exit(1)
    }
}
