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
        print("LocalAudioProxy transport checks passed")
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
