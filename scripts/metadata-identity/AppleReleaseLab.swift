import Foundation

private final class AppleReleaseTrace: @unchecked Sendable {
    private let lock = NSLock()
    private var requests: [String] = []
    func record(_ value: String) { lock.withLock { requests.append(value) } }
    func reset() { lock.withLock { requests = [] } }
    func read() -> [String] { lock.withLock { requests } }
}

private final class AppleReleaseProtocol: URLProtocol, @unchecked Sendable {
    static let trace = AppleReleaseTrace()
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url, url.host == "itunes.apple.com", url.path == "/lookup" else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL)); return
        }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard query.first(where: { $0.name == "entity" })?.value == "song",
              query.first(where: { $0.name == "limit" })?.value == "100",
              let country = query.first(where: { $0.name == "country" })?.value,
              ["US", "GB", "CA"].contains(country),
              let upc = query.first(where: { $0.name == "upc" })?.value else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL)); return
        }
        Self.trace.record("\(country)|\(upc)")
        let album: [String: Any] = ["wrapperType":"collection","collectionType":"Album",
            "collectionId":1492785997,"artistId":1492785998,"artistName":"JACKBOYS",
            "collectionName":"JACKBOYS","trackCount":2]
        func track(_ id: Int, _ title: String, _ position: Int, _ duration: Int, _ explicit: String,
                   collection: Int = 1492785997) -> [String: Any] {
            ["wrapperType":"track","kind":"song","trackId":id,"collectionId":collection,
             "artistId":1492785998,"trackName":title,"trackTimeMillis":duration,
             "trackExplicitness":explicit,"discNumber":1,"trackNumber":position]
        }
        var rows = [album, track(1002,"SECOND",2,180000,"notExplicit"),track(1001,"FIRST",1,46000,"explicit")]
        var status = 200
        var count: Int? = nil
        switch upc {
        case "886448209393": break
        case "196873402772": rows[1] = track(1002,"SECOND",2,180000,"notExplicit",collection: 99)
        case "196874255995": rows.removeLast()
        case "827425613499": status = 503
        case "0886448209393": rows.append(album)
        case "0196873402772": rows[1] = track(1001,"SECOND",2,180000,"notExplicit")
        case "0196874255995": count = 100
        case "0827425613499": rows[1] = track(1002,"SECOND",1,180000,"notExplicit")
        default: status = 400
        }
        if country == "CA" { status = 206 }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil,
                                       headerFields: ["Content-Type":"application/json"])!
        let body: [String: Any] = ["resultCount": count ?? rows.count, "results": rows]
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: try! JSONSerialization.data(withJSONObject: body))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

func runAppleReleaseChecks() async throws {
    func checkApple(_ name: String, _ result: Bool) {
        guard result else { fatalError("FAIL Apple release: \(name)") }
        FileHandle.standardOutput.write(Data("PASS Apple release: \(name)\n".utf8))
    }
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [AppleReleaseProtocol.self]
    let session = URLSession(configuration: config)
    defer { session.invalidateAndCancel() }
    let client = AppleCatalogClient(session: session)
    let good = try await client.releaseEvidence(upc: "886448209393")!
    checkApple("exact lookup retains collection artist and ordered track IDs",
        good.collectionID == 1492785997 && good.artistID == 1492785998 &&
        good.tracks.map(\.id) == [1001,1002] && good.queriedUPC == "0886448209393" && good.country == "US")
    let raw = #"{"id":124362732,"title":"JACKBOYS","upc":"886448209393","artist":{"id":249619382,"name":"Jackboys"},"nb_tracks":2,"tracks":{"total":2,"data":[{"id":841897052,"title":"FIRST","duration":46,"explicit_lyrics":true},{"id":841897062,"title":"SECOND","duration":180,"explicit_lyrics":false}]}}"#
    func corroborates(_ json: String, expectedID: Int64 = 124362732) throws -> Bool {
        let album = try JSONDecoder().decode(DeezerCatalogueAlbumDetail.self, from: Data(json.utf8))
        return good.corroborates(album, expectedID: expectedID)
    }
    let agrees = try corroborates(raw)
    checkApple("UPC complete descriptive inventory corroborates only", agrees)
    let wrongID = try corroborates(raw, expectedID: 999)
    checkApple("wrong native ID abstains", !wrongID)
    let wrongName = try corroborates(raw.replacingOccurrences(of: #""name":"Jackboys""#, with: #""name":"Other""#))
    checkApple("homonym artist mismatch abstains", !wrongName)
    let variant = try corroborates(raw.replacingOccurrences(of: #""title":"SECOND""#, with: #""title":"SECOND (Live)","title_version":"(Live)""#))
    checkApple("version mismatch abstains", !variant)
    let duration = try corroborates(raw.replacingOccurrences(of: #""duration":180"#, with: #""duration":184"#))
    checkApple("duration mismatch abstains", !duration)
    let explicit = try corroborates(raw.replacingOccurrences(of: #""explicit_lyrics":true"#, with: #""explicit_lyrics":false"#))
    checkApple("explicit/clean mismatch abstains", !explicit)
    let missing = try corroborates(raw.replacingOccurrences(of: #","explicit_lyrics":true"#, with: ""))
    checkApple("missing explicit evidence abstains", !missing)
    let wrongUPC = try corroborates(raw.replacingOccurrences(of: "886448209393", with: "196873402772"))
    checkApple("different UPC abstains", !wrongUPC)
    let wrongCollection = try await client.releaseEvidence(upc: "196873402772")
    checkApple("foreign collection track abstains", wrongCollection == nil)
    let partial = try await client.releaseEvidence(upc: "196874255995")
    checkApple("partial release abstains", partial == nil)
    let duplicateAlbum = try await client.releaseEvidence(upc: "0886448209393")
    checkApple("ambiguous collections abstain", duplicateAlbum == nil)
    let duplicateTrack = try await client.releaseEvidence(upc: "0196873402772")
    checkApple("duplicate track IDs abstain", duplicateTrack == nil)
    let duplicatePosition = try await client.releaseEvidence(upc: "0827425613499")
    checkApple("duplicate positions abstain", duplicatePosition == nil)
    let invalid = try await client.releaseEvidence(upc: "invalid")
    checkApple("invalid UPC abstains before network", invalid == nil)
    do {
        _ = try await client.releaseEvidence(upc: "0196874255995")
        checkApple("broken result count rejected", false)
    } catch AppleCatalogError.invalidResponse { checkApple("broken result count rejected", true) }
    do {
        _ = try await client.releaseEvidence(upc: "827425613499")
        checkApple("503 surfaced", false)
    } catch AppleCatalogError.http(let status) { checkApple("503 surfaced", status == 503) }

    let requests = AppleReleaseEvidenceRequests()
    let trace = AppleReleaseProtocol.trace
    trace.reset()
    async let first = client.releaseEvidence(upc: "886448209393", requests: requests)
    async let same = client.releaseEvidence(upc: " 886448209393 ", country: "us", requests: requests)
    let (one, two) = try await (first, same)
    checkApple("M4 equivalent UPC/storefront requests share one call",
        one?.collectionID == 1492785997 && two?.collectionID == one?.collectionID && trace.read() == ["US|886448209393"])
    let cached = try await client.releaseEvidence(upc: "886448209393", requests: requests)
    checkApple("M4 complete inventory no warm request", cached?.tracks.count == 2 && trace.read().count == 1)
    let british = try await client.releaseEvidence(upc: "886448209393", country: "GB", requests: requests)
    checkApple("M4 storefront scoped independently", british?.country == "GB" && trace.read().last == "GB|886448209393" && trace.read().count == 2)
    let ambiguous = try await client.releaseEvidence(upc: "0886448209393", requests: requests)
    checkApple("M4 distinct wire UPC form cannot borrow evidence", ambiguous == nil && trace.read().last == "US|0886448209393" && trace.read().count == 3)
    let again = try await client.releaseEvidence(upc: "0886448209393", requests: requests)
    checkApple("M4 ambiguous result not retained", again == nil && trace.read().count == 4)
    let invalidCountry = try await client.releaseEvidence(upc: "886448209393", country: "USA", requests: requests)
    checkApple("M4 invalid storefront zero network", invalidCountry == nil && trace.read().count == 4)
    for _ in 0..<2 {
        do {
            _ = try await client.releaseEvidence(upc: "886448209393", country: "CA", requests: requests)
            fatalError("FAIL Apple release: HTTP 206 accepted")
        } catch AppleCatalogError.http(206) {}
    }
    checkApple("M4 HTTP 206 not accepted or retained", trace.read().filter { $0 == "CA|886448209393" }.count == 2)
    for _ in 0..<2 {
        do {
            _ = try await client.releaseEvidence(upc: "827425613499", requests: requests)
            fatalError("FAIL Apple release: HTTP 503 accepted")
        } catch AppleCatalogError.http(503) {}
    }
    checkApple("M4 HTTP 503 not retained or automatically retried", trace.read().filter { $0 == "US|827425613499" }.count == 2)
    let unusedNative = DeezerUnifiedCatalogue { _ in fatalError("Unexpected native request in Apple lab") }
    let scope = CatalogIdentityRequestScope(catalogue: unusedNative, appleSession: session)
    trace.reset()
    let scopedUS = try await scope.appleReleaseEvidence(upc: "886448209393")
    let scopedWarm = try await scope.appleReleaseEvidence(upc: "886448209393", country: "us")
    checkApple("M4.5 scoped Apple lookup warm", scopedUS?.collectionID == 1492785997 && scopedWarm?.collectionID == scopedUS?.collectionID && trace.read().count == 1)
    let scopedGB = try await scope.appleReleaseEvidence(upc: "886448209393", country: "GB")
    checkApple("M4.5 scoped Apple storefront isolation", scopedGB?.country == "GB" && trace.read().count == 2)
    let independent = CatalogIdentityRequestScope(catalogue: unusedNative, appleSession: session)
    _ = try await independent.appleReleaseEvidence(upc: "886448209393")
    checkApple("M4.5 independent Apple scope cold", trace.read().count == 3)
}

/// Explicit one-off capture against public iTunes, independent of MusicBrainz.
/// Record only typed metadata evidence; never infer an identity from the response.
func runLiveAppleReleaseCapture() async throws {
    let client = AppleCatalogClient()
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    let codes = ["886448209393","196873402772","196874255995","827425613499"]
    for (index, upc) in codes.enumerated() {
        if index > 0 { try await Task.sleep(for: .seconds(3)) }
        print("M2_APPLE request UPC=\(upc) country=US")
        if let evidence = try await client.releaseEvidence(upc: upc) {
            print("M2_APPLE_RELEASE \(String(decoding: try encoder.encode(evidence), as: UTF8.self))")
        } else {
            print("M2_APPLE_UNKNOWN UPC=\(upc)")
        }
    }
}
