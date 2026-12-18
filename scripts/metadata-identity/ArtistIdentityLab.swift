import Foundation

private typealias Policy = CatalogArtistIdentityPolicy
private let group = UUID(uuidString: "55814ae1-f5aa-4481-9878-05d9faf98c5a")!
private let other = UUID(uuidString: "10000000-0000-4000-8000-000000000002")!
private let recording = UUID(uuidString: "682fcb93-48c1-4c7a-9771-3d5afddd001f")!
private let releaseCoArtist = UUID(uuidString: "e4a51f17-a57b-47b1-b37b-f552d0f8e9e6")!

private func relation(_ id: Int64, mbid: UUID = group) -> Policy.ArtistRelation {
    .init(musicBrainzID: mbid, deezerURL: URL(string: "https://www.deezer.com/artist/\(id)")!)
}
private func witness(artists: [Int64] = [249619382], mbArtists: [UUID] = [group],
                     releaseArtists: [UUID] = [group, releaseCoArtist],
                     releaseRecordings: [UUID] = [recording],
                     album: Int64 = 124362732, isrc: String = "USSM11915312",
                     title: String = "JACKBOYS", duration: Int = 46000,
                     unique: Bool = true) -> Policy.RecordingWitness {
    .init(deezerAlbumID: album, deezerArtistIDs: artists, deezerISRC: isrc,
          deezerTitle: title, deezerDurationMS: duration,
          musicBrainzReleaseDeezerURL: URL(string: "https://www.deezer.com/album/124362732")!,
          musicBrainzReleaseArtistIDs: releaseArtists, musicBrainzReleaseRecordingIDs: releaseRecordings,
          musicBrainzRecordingArtistIDs: mbArtists, musicBrainzRecordingID: recording,
          musicBrainzISRCs: ["USSM11915312"], musicBrainzRecordingTitle: "JACKBOYS",
          musicBrainzDurationMS: 47000, uniqueRecording: unique)
}
private func identify(_ id: Int64, _ relations: [Policy.ArtistRelation] = [],
                      _ recordings: [Policy.RecordingWitness] = [],
                      complete: Bool = true) -> Policy.Decision {
    Policy.identify(deezerArtistID: id, relations: relations, recordings: recordings, complete: complete)
}
private func check(_ label: String, _ condition: Bool) {
    guard condition else { fatalError("FAIL \(label)") }
    print("PASS \(label)")
}

/// Offline provider response shape, intentionally minimal and synthetic.
/// No network is used; source IDs are captured real identifiers.
private final class FixtureProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL)); return
        }
        let body: String
        switch url.host {
        case "musicbrainz.org":
            body = #"{"recordings":[{"id":"682fcb93-48c1-4c7a-9771-3d5afddd001f","title":"JACKBOYS","length":47000,"artist-credit":[{"name":"JACKBOYS","artist":{"id":"55814ae1-f5aa-4481-9878-05d9faf98c5a"}}]}]}"#
        case "itunes.apple.com":
            body = #"{"results":[{"wrapperType":"track","trackId":1492786004,"collectionId":1492785997,"artistId":1492785998,"trackName":"JACKBOYS","artistName":"JACKBOYS","collectionName":"JACKBOYS","trackTimeMillis":46000}]}"#
        default:
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL)); return
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                       headerFields: ["Content-Type":"application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}


private func native(artist: Int64 = 249619382, album: Int64 = 124362732,
                    isrc: String = "USSM11915312", title: String = "JACKBOYS") -> Policy.NativeRecording {
    .init(albumID: album, artistID: artist, isrc: isrc, title: title, durationMS: 46000)
}

private final class Trace: @unchecked Sendable {
    private let lock = NSLock()
    private var paths: [String] = []
    func append(_ path: String) { lock.withLock { paths.append(path) } }
    func drain() -> [String] {
        lock.withLock { let copy = paths; paths.removeAll(); return copy }
    }
}

private final class IdentityProtocol: URLProtocol, @unchecked Sendable {
    static let trace = Trace()
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url, url.host == "musicbrainz.org" else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL)); return
        }
        Self.trace.append(url.path)
        guard request.value(forHTTPHeaderField: "User-Agent") == "Apollo/0.14.0 (https://github.com/Mosas123/Apollo)" else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse)); return
        }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let resource = query.first { $0.name == "resource" }?.value ?? ""
        let includes = query.first { $0.name == "inc" }?.value ?? ""
        var status = 200
        var body = "{}"
        switch url.path {
        case "/ws/2/url":
            let target = resource.contains("/artist/") ? "artist" : "release"
            guard includes == target + "-rels" else { status = 400; break }
            switch resource {
            case "https://www.deezer.com/artist/81764332":
                body = #"{"resource":"https://www.deezer.com/artist/81764332","relations":[{"type":"free streaming","target-type":"artist","ended":false,"artist":{"id":"55814ae1-f5aa-4481-9878-05d9faf98c5a"}}]}"#
            case "https://www.deezer.com/album/124362732":
                body = #"{"resource":"https://www.deezer.com/album/124362732","relations":[{"type":"free streaming","target-type":"release","release":{"id":"98ea43f4-4617-4a41-b8fa-f14bc78bfe11"}},{"type":"free streaming","target-type":"release","release":{"id":"4ea1844b-5c23-4446-bec0-9e1e2e4d7467"}}]}"#
            case "https://www.deezer.com/album/1234":
                body = #"{"resource":"https://www.deezer.com/album/1234","relations":[{"type":"free streaming","target-type":"release","release":{"id":"4ea1844b-5c23-4446-bec0-9e1e2e4d7467"}}]}"#
            case "https://www.deezer.com/album/555":
                body = #"{"resource":"https://www.deezer.com/album/555","relations":[{"type":"free streaming","target-type":"release","release":{"id":"4ea1844b-5c23-4446-bec0-9e1e2e4d7467"}},{"type":"free streaming","target-type":"release","release":{"id":"f0000000-0000-4000-8000-000000000002"}}]}"#
            case "https://www.deezer.com/album/556":
                body = #"{"resource":"https://www.deezer.com/album/556","relations":[{"type":"free streaming","target-type":"release","release":{"id":"4ea1844b-5c23-4446-bec0-9e1e2e4d7467"}},{"type":"free streaming","target-type":"release","release":{"id":"98ea43f4-4617-4a41-b8fa-f14bc78bfe11"}},{"type":"free streaming","target-type":"release","release":{"id":"f0000000-0000-4000-8000-000000000002"}}]}"#
            case "https://www.deezer.com/artist/777":
                body = #"{"resource":"https://www.deezer.com/artist/777","relations":[{"type":"free streaming","target-type":"artist","artist":{"id":"55814ae1-f5aa-4481-9878-05d9faf98c5a"}},{"type":"free streaming","target-type":"artist","artist":{"id":"10000000-0000-4000-8000-000000000002"}}]}"#
            case "https://www.deezer.com/artist/999": status = 429
            case "https://www.deezer.com/artist/666": status = 503
            case "https://www.deezer.com/artist/888":
                body = #"{"resource":"https://www.deezer.com/artist/81764332","relations":[]}"#
            default: status = 404
            }
        case "/ws/2/isrc/USSM11915312":
            guard includes == "artist-credits+isrcs" else { status = 400; break }
            body = #"{"recordings":[{"id":"682fcb93-48c1-4c7a-9771-3d5afddd001f","title":"JACKBOYS","length":47000,"isrcs":["USSM11915312"],"artist-credit":[{"name":"JACKBOYS","artist":{"id":"55814ae1-f5aa-4481-9878-05d9faf98c5a"}}]}]}"#
        case "/ws/2/isrc/USSM11915313":
            body = #"{"recordings":[{"id":"682fcb93-48c1-4c7a-9771-3d5afddd001f","title":"JACKBOYS","artist-credit":[]},{"id":"10000000-0000-4000-8000-000000000002","title":"Other","artist-credit":[]}]}"#
        case "/ws/2/release/4ea1844b-5c23-4446-bec0-9e1e2e4d7467":
            guard includes == "recordings+artist-credits" else { status = 400; break }
            body = #"{"id":"4ea1844b-5c23-4446-bec0-9e1e2e4d7467","artist-credit":[{"name":"JACKBOYS","artist":{"id":"55814ae1-f5aa-4481-9878-05d9faf98c5a"}},{"name":"Travis Scott","artist":{"id":"e4a51f17-a57b-47b1-b37b-f552d0f8e9e6"}}],"media":[{"tracks":[{"title":"INTRO","recording":{"id":"682fcb93-48c1-4c7a-9771-3d5afddd001f"}}]}]}"#
        case "/ws/2/release/98ea43f4-4617-4a41-b8fa-f14bc78bfe11":
            guard includes == "recordings+artist-credits" else { status = 400; break }
            body = #"{"id":"98ea43f4-4617-4a41-b8fa-f14bc78bfe11","artist-credit":[{"name":"Artist","artist":{"id":"55814ae1-f5aa-4481-9878-05d9faf98c5a"}}],"media":[{"tracks":[{"recording":{"id":"682fcb93-48c1-4c7a-9771-3d5afddd001f"}}]}]}"#
        case "/ws/2/release/f0000000-0000-4000-8000-000000000002":
            guard includes == "recordings+artist-credits" else { status = 400; break }
            body = #"{"id":"f0000000-0000-4000-8000-000000000002","artist-credit":[{"name":"Artist","artist":{"id":"55814ae1-f5aa-4481-9878-05d9faf98c5a"}}],"media":[{"tracks":[{"recording":{"id":"10000000-0000-4000-8000-000000000002"}}]}]}"#
        default: status = 400
        }
        let response = HTTPURLResponse(url:url,statusCode:status,httpVersion:nil,
                                       headerFields:["Content-Type":"application/json"])!
        client?.urlProtocol(self,didReceive:response,cacheStoragePolicy:.notAllowed)
        client?.urlProtocol(self,didLoad:Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

private func testAssembly() async throws {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [IdentityProtocol.self]
    let session = URLSession(configuration: config)
    defer { session.invalidateAndCancel() }
    let client = MusicBrainzClient(session:session)
    let modern = try await client.artistIdentity(deezerArtistID:81764332)
    check("direct exact URL, one request", modern == .verified(group) && IdentityProtocol.trace.drain() == ["/ws/2/url"])
    let old = try await client.artistIdentity(deezerArtistID:249619382,nativeRecording:native())
    check("two linked releases independently agree, five requests", old == .verified(group) &&
          IdentityProtocol.trace.drain() == ["/ws/2/url","/ws/2/url","/ws/2/isrc/USSM11915312","/ws/2/release/4ea1844b-5c23-4446-bec0-9e1e2e4d7467","/ws/2/release/98ea43f4-4617-4a41-b8fa-f14bc78bfe11"])
    let scoped = MusicBrainzClient(session: session, recordingEvidenceRequests: .init(), urlRelationRequests: .init())
    let raw = try await scoped.exactIdentityRecording(isrc: "USSM11915312")
    let initialTrace = IdentityProtocol.trace.drain()
    let assessed = try await scoped.artistAssessment(deezerArtistID: 249619382, nativeRecording: native())
    let reusedTrace = IdentityProtocol.trace.drain()
    check("M4.6 M1 uses M3 exact ISRC witness", raw != nil && initialTrace == ["/ws/2/isrc/USSM11915312"] &&
          assessed.decision == .verified(group) && !reusedTrace.contains("/ws/2/isrc/USSM11915312") && reusedTrace.count == 4)
    check("M4.6 M1 retains all linked release provenance", assessed.recordings.count == 2 && assessed.releaseIDs.count == 2)
    let warmRaw = try await scoped.exactIdentityRecording(isrc: "USSM11915312")
    check("M4.6 scoped raw recording remains warm", warmRaw?.id == raw?.id && IdentityProtocol.trace.drain().isEmpty)
    let singleRelease = try await client.artistIdentity(deezerArtistID:249619382,nativeRecording:native(album:1234))
    check("single release retains four request path", singleRelease == .verified(group) && IdentityProtocol.trace.drain().count == 4)
    let conflictingRelease = try await client.artistIdentity(deezerArtistID:249619382,nativeRecording:native(album:555))
    check("one nonmatching linked release abstains", conflictingRelease == .unknown && IdentityProtocol.trace.drain().count == 5)
    let excessiveReleases = try await client.artistIdentity(deezerArtistID:249619382,nativeRecording:native(album:556))
    check("over two linked releases abstain before ISRC", excessiveReleases == .unknown && IdentityProtocol.trace.drain().count == 2)
    check("assembled verified identities agree", Policy.compare(modern,old) == .verified(group))
    let ambiguous = try await client.artistIdentity(deezerArtistID:777,nativeRecording:native(artist:777))
    check("ambiguous artist URLs no fallback", ambiguous == .unknown && IdentityProtocol.trace.drain().count == 1)
    let missing = try await client.artistIdentity(deezerArtistID:249619382)
    check("404 without native evidence", missing == .unknown && IdentityProtocol.trace.drain().count == 1)
    let mismatch = try await client.artistIdentity(deezerArtistID:249619382,nativeRecording:native(artist:777))
    check("different native artist cannot bridge", mismatch == .unknown && IdentityProtocol.trace.drain().count == 1)
    let absentRelease = try await client.artistIdentity(deezerArtistID:249619382,nativeRecording:native(album:123))
    check("unlinked release no ISRC query", absentRelease == .unknown && IdentityProtocol.trace.drain().count == 2)
    let multiple = try await client.artistIdentity(deezerArtistID:249619382,nativeRecording:native(isrc:"USSM11915313"))
    check("multiple ISRC rows no release detail", multiple == .unknown && IdentityProtocol.trace.drain().count == 3)
    do {
        _ = try await client.artistIdentity(deezerArtistID:999,nativeRecording:native(artist:999))
        fatalError("429 must not fall through")
    } catch MusicBrainzError.http(429) {
        check("429 propagated no fallback", IdentityProtocol.trace.drain().count == 1)
    }
    do {
        _ = try await client.artistIdentity(deezerArtistID:666,nativeRecording:native(artist:666))
        fatalError("503 must not fall through")
    } catch MusicBrainzError.http(503) {
        check("503 propagated without retry or fallback", IdentityProtocol.trace.drain().count == 1)
    }
    do {
        _ = try await client.artistIdentity(deezerArtistID:888)
        fatalError("wrong resource must fail")
    } catch MusicBrainzError.invalidResponse {
        check("mismatched URL response rejected", IdentityProtocol.trace.drain().count == 1)
    }
}

/// Diagnostic-only: print public API route/status and Retry-After when available.
/// No retries, alternate IPs, changing agents or other network workarounds.
private func liveLog(_ message: String) {
    FileHandle.standardError.write(Data((message + "\n").utf8))
}
private final class LiveTrace: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    didFinishCollecting metrics: URLSessionTaskMetrics) {
        for entry in metrics.transactionMetrics {
            guard let response = entry.response as? HTTPURLResponse else { continue }
            let route = entry.request.url?.path ?? "unknown"
            let retryAfter = response.value(forHTTPHeaderField: "Retry-After") ?? "not provided"
            liveLog("LIVE HTTP \(response.statusCode) route=\(route) Retry-After=\(retryAfter)")
        }
    }
}
private func runLive() async -> Int32 {
    let config = URLSessionConfiguration.ephemeral
    let session = URLSession(configuration: config, delegate: LiveTrace(), delegateQueue: nil)
    defer { session.finishTasksAndInvalidate() }
    let client = MusicBrainzClient(session: session)
    var stage = "direct artist relation"
    do {
        liveLog("LIVE starting \(stage)")
        let modern = try await client.artistIdentity(deezerArtistID:81764332)
        liveLog("LIVE \(stage): \(modern)")
        guard modern == .verified(group) else {
            liveLog("LIVE NOT VERIFIED: direct artist proof absent or conflicting")
            return 1
        }
        stage = "old artist release/ISRC relation"
        liveLog("LIVE starting \(stage)")
        let old = try await client.artistIdentity(deezerArtistID:249619382,nativeRecording:native())
        liveLog("LIVE \(stage): \(old)")
        guard Policy.compare(modern,old) == .verified(group) else {
            liveLog("LIVE NOT VERIFIED: old identity proof absent or conflicting")
            return 1
        }
        liveLog("PASS live MusicBrainz cross-ID proof against captured Deezer detail")
        return 0
    } catch MusicBrainzError.http(let status) {
        if status == 503 || status == 429 {
            liveLog("LIVE INCONCLUSIVE: \(stage), HTTP \(status); provider unavailable or throttled; no retry, no evidence promotion")
            return 75
        }
        liveLog("LIVE ERROR: \(stage), HTTP \(status)")
        return 1
    } catch {
        liveLog("LIVE ERROR: \(stage), \(String(describing:error))")
        return 1
    }
}

@main private struct ArtistIdentityLab {
    static func main() async throws {
        if CommandLine.arguments.contains("--live") {
            let status = await runLive()
            exit(status)
        }
        let modern = identify(81764332, [relation(81764332)])
        let old = identify(249619382, [], [witness()])
        check("A01 before proof abstains", Policy.compare(modern, identify(249619382)) == .unknown)
        check("A01 real independently bridged IDs", Policy.compare(modern, old) == .verified(group))
        check("A02 synthetic direct relations", Policy.compare(identify(12,[relation(12)]),identify(13,[relation(13)])) == .verified(group))
        check("A03 conflict", Policy.compare(modern, identify(15,[relation(15,mbid:other)])) == .conflict)
        check("A04 guest not group", identify(249619382, [], [witness(artists:[249619382,4495513])]) == .unknown)
        check("A04 MB guest not solo", identify(249619382, [], [witness(mbArtists:[group,other])]) == .unknown)
        check("A05 incomplete response", identify(81764332,[relation(81764332)],complete:false) == .unknown)
        check("A05 ambiguous candidates", identify(81764332,[relation(81764332),relation(81764332,mbid:other)]) == .unknown)
        check("wrong native artist", identify(999, [], [witness()]) == .unknown)
        check("wrong release URL", identify(249619382, [], [witness(album:123)]) == .unknown)
        check("wrong release credits", identify(249619382, [], [witness(releaseArtists:[other])]) == .unknown)
        check("recording not on release", identify(249619382, [], [witness(releaseRecordings:[other])]) == .unknown)
        check("ISRC mismatch", identify(249619382, [], [witness(isrc:"USSM11914990")]) == .unknown)
        check("version mismatch", identify(249619382, [], [witness(title:"JACKBOYS (Live)")]) == .unknown)
        check("duration mismatch", identify(249619382, [], [witness(duration:51000)]) == .unknown)
        check("ambiguous ISRC", identify(249619382, [], [witness(unique:false)]) == .unknown)
        check("album URL is not artist identity", identify(81764332,[.init(musicBrainzID:group,deezerURL:URL(string:"https://www.deezer.com/album/81764332")!)]) == .unknown)
        check("untrusted host", identify(81764332,[.init(musicBrainzID:group,deezerURL:URL(string:"https://deezer.com.example.org/artist/81764332")!)]) == .unknown)

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FixtureProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let mb = try await MusicBrainzClient(session:session).recording(isrc:"USSM11915312",title:"JACKBOYS",artist:"JACKBOYS",durationMS:46000)
        check("MB retains legacy title and atomic artist ID", mb?.title == "JACKBOYS" && mb?.creditedPerformers == ["JACKBOYS"] && mb?.creditedArtistIDs == [group])
        let apple = try await AppleCatalogClient(session:session).search(term:"JACKBOYS",entity:.song)
        check("Apple keeps all IDs and legacy track ID", apple.count == 1 && apple.first?.id == 1492786004 && apple.first?.trackID == 1492786004 && apple.first?.collectionID == 1492785997 && apple.first?.artistID == 1492785998)
        try await testAssembly()
    }
}
