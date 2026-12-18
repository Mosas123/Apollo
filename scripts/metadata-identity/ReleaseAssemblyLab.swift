import Foundation

private final class M2Trace: @unchecked Sendable {
    private let lock = NSLock()
    private var mode = ""
    private var paths: [String] = []
    func reset(_ value: String) { lock.withLock { mode = value; paths = [] } }
    func record(_ path: String) -> String { lock.withLock { paths.append(path); return mode } }
    func read() -> [String] { lock.withLock { paths } }
}

private final class M2Protocol: URLProtocol, @unchecked Sendable {
    static let trace = M2Trace()
    static let artist = "55814ae1-f5aa-4481-9878-05d9faf98c5a"
    static let group = "7e9b11f2-4625-45e9-96b3-247e8982a270"
    static let other = "90c51cee-0079-4d87-9fac-5c2683a438ac"
    static let first = "1296e39a-8982-42cf-9df7-1b8f14a17b3c"
    static let second = "2fe39570-22cf-4e88-b2c6-29cc76fc9be0"
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url, url.host == "musicbrainz.org",
              request.value(forHTTPHeaderField: "User-Agent") == "Apollo/0.14.0 (https://github.com/Mosas123/Apollo)"
        else { client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse)); return }
        let mode = Self.trace.record(url.path)
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let inc = query.first { $0.name == "inc" }?.value
        let credits = [["artist": ["id": Self.artist]]]
        var status = 200
        var body: [String: Any] = [:]
        switch url.path {
        case "/ws/2/url":
            guard let resource = query.first(where: { $0.name == "resource" })?.value else { status = 400; break }
            if inc == "artist-rels", ["https://www.deezer.com/album/787248701", "https://www.deezer.com/artist/81764332"].contains(resource) {
                body = ["resource":resource,"relations":[["target-type":"artist","type":"free streaming","ended":false,"artist":["id":Self.artist]]]]
                break
            }
            if inc == "release-rels", resource == "https://www.deezer.com/album/947476781" {
                body = ["resource":resource,"relations":[["target-type":"release","type":"free streaming","ended":false,"release":["id":Self.second]]]]
                break
            }
            guard inc == "release-rels", resource == "https://www.deezer.com/album/787248701" else { status = 400; break }
            if mode == "outage" { status = 503; break }
            if ["no-link", "barcode"].contains(mode) { status = 404; break }
            body = ["resource":resource, "relations":[["target-type":"release","type":"free streaming","ended":false,"release":["id":Self.first]]]]
        case "/ws/2/release":
            guard query.first(where: { $0.name == "query" })?.value == "(barcode:0196873402772 OR barcode:196873402772)",
                  query.first(where: { $0.name == "limit" })?.value == "3" else { status = 400; break }
            let ids = mode == "empty-search" ? [] : (mode == "barcode" ? [Self.first] : [Self.first, Self.second])
            body = ["offset":0, "count": mode == "truncated" ? 4 : ids.count,
                    "releases":ids.map { ["id":$0] }]
        case "/ws/2/release/\(Self.first)", "/ws/2/release/\(Self.second)":
            guard inc == "release-groups+artist-credits+recordings+isrcs" else { status = 400; break }
            let id = url.lastPathComponent
            body = ["id":mode == "wrong-id" ? Self.other : id,
                    "release-group":["id":mode == "conflict" && id == Self.second ? Self.other : Self.group],
                    "artist-credit":credits, "barcode":"196873402772",
                    "media":[["position":1,"track-count":2,"tracks":[
                        ["position":1,"recording":["isrcs":["USSM11915312"]]],
                        ["position":2,"recording":["isrcs":["USSM11915313"]]]
                    ]]]]
            if mode == "partial-release", id == Self.first { body.removeValue(forKey: "media") }
        case "/ws/2/release-group/\(Self.group)", "/ws/2/release-group/\(Self.other)":
            guard inc == "artist-credits" else { status = 400; break }
            if mode == "group-outage" { status = 503; break }
            body = ["id":mode == "wrong-group" ? Self.first : url.lastPathComponent,"artist-credit":credits]
        default: status = 400
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil,
            headerFields: ["Content-Type":"application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: try! JSONSerialization.data(withJSONObject: body))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

func runReleaseAssemblyChecks() async throws {
    typealias P = CatalogReleaseIdentityPolicy
    func checkM2(_ name: String, _ result: Bool) {
        guard result else { fatalError("FAIL release assembly: \(name)") }
        FileHandle.standardOutput.write(Data("PASS release assembly: \(name)\n".utf8))
    }
    let raw = #"{"id":787248701,"title":"JACKBOYS 2","upc":"196873402772","artist":{"id":81764332,"name":"JACKBOYS"},"nb_tracks":2,"tracks":{"total":2,"data":[{"id":111,"title":"First","isrc":"USSM11915312","disk_number":1,"track_position":1},{"id":222,"title":"Second","isrc":"USSM11915313","disk_number":1,"track_position":2}]}}"#
    func project(_ json: String, id: Int64 = 787248701) throws -> P.NativeRelease? {
        let album = try JSONDecoder().decode(DeezerCatalogueAlbumDetail.self, from: Data(json.utf8))
        return .init(album: album, expectedID: id)
    }
    let native = try project(raw)!
    let missing = try project(raw.replacingOccurrences(of: #","isrc":"USSM11915313""#, with: ""))!
    let partial = try project(raw.replacingOccurrences(of: #""total":2"#, with: #""total":3"#))
    let wrong = try project(raw, id: 947476781)
    checkM2("exact native ordered projection", native.trackIDs == [111,222] && native.orderedISRCs == ["USSM11915312","USSM11915313"])
    checkM2("missing ISRC preserves native rows", missing.trackIDs == native.trackIDs && missing.orderedISRCs == nil)
    checkM2("partial native inventory rejected", partial == nil)
    checkM2("wrong native album rejected", wrong == nil)
    let artist = P.ArtistEvidence(nativeArtistID: 81764332, decision: .verified(UUID(uuidString: M2Protocol.artist)!))
    let group = UUID(uuidString: M2Protocol.group)!
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [M2Protocol.self]
    let session = URLSession(configuration: config)
    defer { session.invalidateAndCancel() }
    let mb = MusicBrainzClient(session: session)
    let trace = M2Protocol.trace
    trace.reset("unknown")
    let unknown = try await mb.releaseIdentity(native: native, artist: .init(nativeArtistID: native.artistID, decision: .unknown))
    checkM2("unknown artist costs zero requests", unknown == .unknown && trace.read().isEmpty)
    trace.reset("no-link")
    let noLink = try await mb.releaseIdentity(native: missing, artist: artist)
    checkM2("missing link and ISRC stop before barcode search", noLink == .unknown && trace.read().count == 1)
    trace.reset("direct")
    let direct = try await mb.releaseIdentity(native: missing, artist: artist)
    checkM2("direct plus UPC corroboration one shared group fetch", direct == .verified(group) && trace.read().count == 5)
    trace.reset("barcode")
    let barcode = try await mb.releaseIdentity(native: native, artist: artist)
    checkM2("exact barcode and ordered codes path", barcode == .verified(group) && trace.read().count == 4)
    trace.reset("conflict")
    let conflict = try await mb.releaseIdentity(native: native, artist: artist)
    checkM2("competing barcode group conflicts", conflict == .conflict && trace.read().count == 6)
    trace.reset("truncated")
    let truncated = try await mb.releaseIdentity(native: native, artist: artist)
    checkM2("truncated search stops before detail", truncated == .unknown && trace.read().count == 2)
    trace.reset("wrong-id")
    do {
        _ = try await mb.releaseIdentity(native: native, artist: artist)
        checkM2("wrong MB ID rejected", false)
    } catch MusicBrainzError.invalidResponse {
        checkM2("wrong MB ID rejected", trace.read().count == 3)
    }
    trace.reset("outage")
    do {
        _ = try await mb.releaseIdentity(native: native, artist: artist)
        checkM2("503 aborts without retries", false)
    } catch MusicBrainzError.http(let status) {
        checkM2("503 aborts without retries", status == 503 && trace.read().count == 1)
    }

    // Isolated M4.2 ownership via the existing provider transport.
    let url = URL(string: "https://www.deezer.com/album/787248701")!
    let otherURL = URL(string: "https://www.deezer.com/album/947476781")!
    let requests = MusicBrainzURLRelationRequests()
    let scoped = MusicBrainzClient(session: session, urlRelationRequests: requests)
    let secondClient = MusicBrainzClient(session: session, urlRelationRequests: requests)
    trace.reset("direct")
    async let firstURL = scoped.identityURL(url, target: "release")
    async let sameURL = secondClient.identityURL(url, target: "release")
    let (firstIDs, sameIDs) = try await (firstURL, sameURL)
    checkM2("M4 shared exact URL requests", firstIDs == Set([UUID(uuidString: M2Protocol.first)!]) && sameIDs == firstIDs && trace.read().count == 1)
    let warm = try await scoped.identityURL(url, target: "release")
    checkM2("M4 warm URL no network", warm == firstIDs && trace.read().count == 1)
    let artistIDs = try await scoped.identityURL(url, target: "artist")
    checkM2("M4 relation target scope isolated", artistIDs == Set([UUID(uuidString: M2Protocol.artist)!]) && trace.read().count == 2)
    let otherIDs = try await scoped.identityURL(otherURL, target: "release")
    checkM2("M4 distinct native URL isolated", otherIDs == Set([UUID(uuidString: M2Protocol.second)!]) && trace.read().count == 3)
    let missingClient = MusicBrainzClient(session: session, urlRelationRequests: .init())
    trace.reset("no-link")
    let empty = try await missingClient.identityURL(url, target: "release")
    trace.reset("direct")
    let afterMissing = try await missingClient.identityURL(url, target: "release")
    checkM2("M4 absent relation never poisons later request", empty.isEmpty && afterMissing == firstIDs && trace.read().count == 1)
    let failedClient = MusicBrainzClient(session: session, urlRelationRequests: .init())
    trace.reset("outage")
    do {
        _ = try await failedClient.identityURL(url, target: "release")
        checkM2("M4 URL refusal propagated", false)
    } catch MusicBrainzError.http(503) { checkM2("M4 URL refusal propagated", trace.read().count == 1) }
    trace.reset("direct")
    let afterFailure = try await failedClient.identityURL(url, target: "release")
    checkM2("M4 URL failure not retained", afterFailure == firstIDs && trace.read().count == 1)

    // M4.3: same provider evidence can serve many native decisions without
    // caching the decisions themselves or broadening the candidate policy.
    let releaseRequests = MusicBrainzReleaseEvidenceRequests()
    let releaseURLs = MusicBrainzURLRelationRequests()
    let releaseClient = MusicBrainzClient(session: session, urlRelationRequests: releaseURLs)
    let anotherClient = MusicBrainzClient(session: session, urlRelationRequests: releaseURLs)
    trace.reset("direct")
    async let firstGroup = releaseClient.releaseIdentity(native: native, artist: artist, requests: releaseRequests)
    async let sameGroup = anotherClient.releaseIdentity(native: native, artist: artist, requests: releaseRequests)
    let (g1, g2) = try await (firstGroup, sameGroup)
    checkM2("M4.3 shared URL barcode release and group operations", g1 == .verified(group) && g2 == g1 && trace.read().count == 5 && Set(trace.read()).count == 5)

    let padded = try project(raw.replacingOccurrences(of: "196873402772", with: "0196873402772"))!
    trace.reset("direct")
    let warmGroup = try await releaseClient.releaseIdentity(native: padded, artist: artist, requests: releaseRequests)
    checkM2("M4.3 canonical barcode all warm zero network", warmGroup == g1 && trace.read().isEmpty)
    let wrongArtist = P.ArtistEvidence(nativeArtistID: native.artistID, decision: .verified(UUID(uuidString: M2Protocol.other)!))
    let wrongWarm = try await releaseClient.releaseIdentity(native: native, artist: wrongArtist, requests: releaseRequests)
    checkM2("M4.3 warm provider rows recheck native artist", wrongWarm == .unknown && trace.read().isEmpty)
    let secondNative = try project(raw.replacingOccurrences(of: "787248701", with: "947476781"), id: 947476781)!
    let secondGroup = try await releaseClient.releaseIdentity(native: secondNative, artist: artist, requests: releaseRequests)
    checkM2("M4.3 distinct native album only requests own URL", secondGroup == g1 && trace.read() == ["/ws/2/url"])

    let partialRequests = MusicBrainzReleaseEvidenceRequests()
    let partialClient = MusicBrainzClient(session: session, urlRelationRequests: .init())
    trace.reset("partial-release")
    let partialGroup = try await partialClient.releaseIdentity(native: native, artist: artist, requests: partialRequests)
    checkM2("M4.3 existing direct URL policy survives missing ordered codes", partialGroup == .verified(group) && trace.read().count == 5)
    trace.reset("direct")
    let completedGroup = try await partialClient.releaseIdentity(native: native, artist: artist, requests: partialRequests)
    checkM2("M4.3 partial release not retained", completedGroup == g1 && trace.read() == ["/ws/2/release/\(M2Protocol.first)"])

    let searchRequests = MusicBrainzReleaseEvidenceRequests()
    let searchClient = MusicBrainzClient(session: session, urlRelationRequests: .init())
    trace.reset("truncated")
    let truncatedGroup = try await searchClient.releaseIdentity(native: native, artist: artist, requests: searchRequests)
    checkM2("M4.3 truncated discovery abstains", truncatedGroup == .unknown && trace.read().count == 2)
    trace.reset("direct")
    let afterTruncated = try await searchClient.releaseIdentity(native: native, artist: artist, requests: searchRequests)
    checkM2("M4.3 truncated discovery never retained", afterTruncated == g1 && trace.read().count == 4 && trace.read().contains("/ws/2/release"))

    let emptyRequests = MusicBrainzReleaseEvidenceRequests()
    let emptyClient = MusicBrainzClient(session: session, urlRelationRequests: .init())
    trace.reset("empty-search")
    let emptySearch = try await emptyClient.releaseIdentity(native: native, artist: artist, requests: emptyRequests)
    checkM2("M4.3 empty candidate search preserves direct evidence", emptySearch == g1 && trace.read().count == 4)
    trace.reset("direct")
    let afterEmpty = try await emptyClient.releaseIdentity(native: native, artist: artist, requests: emptyRequests)
    checkM2("M4.3 empty discovery not retained", afterEmpty == g1 && trace.read().count == 2 && trace.read().contains("/ws/2/release"))

    let refusedRequests = MusicBrainzReleaseEvidenceRequests()
    let refusedClient = MusicBrainzClient(session: session, urlRelationRequests: .init())
    trace.reset("group-outage")
    do {
        _ = try await refusedClient.releaseIdentity(native: native, artist: artist, requests: refusedRequests)
        checkM2("M4.3 group failure stops without retry", false)
    } catch MusicBrainzError.http(503) { checkM2("M4.3 group failure stops without retry", trace.read().count == 4) }
    trace.reset("direct")
    let afterGroupFailure = try await refusedClient.releaseIdentity(native: native, artist: artist, requests: refusedRequests)
    checkM2("M4.3 group failure not retained", afterGroupFailure == g1 && trace.read().count == 2 && trace.read().contains("/ws/2/release-group/\(M2Protocol.group)"))

    let invalidRequests = MusicBrainzReleaseEvidenceRequests()
    let invalidClient = MusicBrainzClient(session: session, urlRelationRequests: .init())
    trace.reset("wrong-id")
    do {
        _ = try await invalidClient.releaseIdentity(native: native, artist: artist, requests: invalidRequests)
        checkM2("M4.3 mismatched release ID rejected", false)
    } catch MusicBrainzError.invalidResponse { checkM2("M4.3 mismatched release ID rejected", trace.read().count == 3) }
    trace.reset("direct")
    let afterInvalid = try await invalidClient.releaseIdentity(native: native, artist: artist, requests: invalidRequests)
    checkM2("M4.3 mismatched ID evidence not retained", afterInvalid == g1 && trace.read().count == 3 && trace.read().contains("/ws/2/release/\(M2Protocol.first)"))

    let unusedNative = DeezerUnifiedCatalogue { _ in fatalError("Unexpected native request in release lab") }
    let scope = CatalogIdentityRequestScope(catalogue: unusedNative, musicBrainzSession: session)
    trace.reset("direct")
    let artistFirst = try await scope.artistIdentity(artistID: native.artistID)
    let artistWarm = try await scope.artistIdentity(artistID: native.artistID)
    checkM2("M4.5 scoped artist URL shared", artistFirst == .verified(UUID(uuidString: M2Protocol.artist)!) && artistWarm == artistFirst && trace.read().count == 1)
    trace.reset("direct")
    let scopedFirst = try await scope.releaseIdentity(native: native, artist: artist)
    let scopedWarm = try await scope.releaseIdentity(native: native, artist: artist)
    checkM2("M4.5 scoped release reuses all exact provider requests", scopedFirst == .verified(group) && scopedWarm == scopedFirst && trace.read().count == 5)
    let proof = try await scope.verifiedArtist(artistID: native.artistID)
    guard let proof else { fatalError("Scoped artist proof missing") }
    checkM2("M4.6 live assembly carries direct artist path", proof.path == .artistURL && proof.mbid == UUID(uuidString: M2Protocol.artist)!)
    let verifiedRelease = try await scope.verifiedRelease(native: native, artist: proof)
    guard case .verified(let releaseProof) = verifiedRelease else { fatalError("Scoped release proof missing") }
    checkM2("M4.6 scoped release proof carries provider IDs and expiry", releaseProof.path == .releaseURL &&
        releaseProof.mbid == group && releaseProof.providerIDs.count == 2 && releaseProof.expiresAt <= proof.expiresAt && trace.read().count == 5)
    trace.reset("direct")
    let independentScope = CatalogIdentityRequestScope(catalogue: unusedNative, musicBrainzSession: session)
    let independent = try await independentScope.releaseIdentity(native: native, artist: artist)
    checkM2("M4.5 independent scope cold", independent == scopedFirst && trace.read().count == 5)
}
