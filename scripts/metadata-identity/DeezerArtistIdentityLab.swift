import Foundation

private enum AdapterError: Error { case unexpectedRequest }
private let detail = #"{"id":841897052,"title":"JACKBOYS","title_version":"","duration":46,"isrc":"USSM11915312","explicit_lyrics":true,"readable":true,"artist":{"id":249619382,"name":"Jackboys"},"contributors":[{"id":249619382,"name":"Jackboys","role":"Main"}],"album":{"id":124362732,"title":"JACKBOYS"}}"#

private func check(_ name: String, _ result: Bool) {
    guard result else { fatalError("FAIL \(name)") }
    FileHandle.standardOutput.write(Data("PASS \(name)\n".utf8))
}

private func evidence(_ raw: String) throws -> DeezerRecordingEvidence {
    let detail = try DeezerDetailParser.parse(DeezerTrackDetail.self, data: Data(raw.utf8), expectedID: 841897052)
    return try DeezerRecordingEvidence(detail: detail, expectedID: 841897052)
}

@main private struct DeezerArtistIdentityLab {
    static func main() async throws {
        if CommandLine.arguments.contains("--live-apple") {
            try await runLiveAppleReleaseCapture()
            return
        }
        let catalogue = DeezerUnifiedCatalogue { request in
            guard request.url?.path == "/track/841897052" else { throw AdapterError.unexpectedRequest }
            return DeezerHTTPPayload(status: 200, mimeType: "application/json", body: Data(detail.utf8))
        }
        let loader = DeezerRecordingEvidenceLoader(catalogue: catalogue)
        let selected = try await loader.load(trackID:841897052)
        let native = selected.artistIdentityRecording
        check("exact native track sole credit projection",
              native?.artistID == 249619382 && native?.albumID == 124362732 &&
              native?.isrc == "USSM11915312" && native?.durationMS == 46000 && native?.title == "JACKBOYS")
        let missing = try evidence(detail.replacingOccurrences(of: #","contributors":[{"id":249619382,"name":"Jackboys","role":"Main"}]"#, with: ""))
        check("missing contributor rows abstain", missing.artistIdentityRecording == nil)
        let guest = try evidence(detail.replacingOccurrences(of: #"{"id":249619382,"name":"Jackboys","role":"Main"}"#,
                                                             with: #"{"id":249619382,"name":"Jackboys","role":"Main"},{"id":3,"name":"Guest","role":"Featured"}"#))
        check("collaboration cannot become sole witness", guest.artistIdentityRecording == nil)
        let unknownRole = try evidence(detail.replacingOccurrences(of: #""role":"Main""#, with: #""role":"Unknown""#))
        check("unknown role abstains", unknownRole.artistIdentityRecording == nil)
        let unknownDuration = try evidence(detail.replacingOccurrences(of: #","duration":46"#, with: ""))
        check("missing duration abstains", unknownDuration.artistIdentityRecording == nil)
        try runReleaseIdentityChecks()
        try await runReleaseAssemblyChecks()
        try await runAppleReleaseChecks()
        try runRecordingIdentityChecks()
        try await runRecordingAssemblyChecks()
        try await runNativeSharingChecks()
    }
}

private actor NativeShareFixture {
    private var paths: [String] = []
    private var holdNext = false
    private var waiting: CheckedContinuation<Void, Never>?
    private var status = 200
    private var wrongID = false

    func hold() { holdNext = true }
    func blocked() -> Bool { waiting != nil }
    func release() { waiting?.resume(); waiting = nil }
    func calls() -> [String] { paths }
    func setStatus(_ value: Int) { status = value }
    func setWrongID(_ value: Bool) { wrongID = value }

    func exchange(_ request: URLRequest) async throws -> DeezerHTTPPayload {
        guard let path = request.url?.path else { throw AdapterError.unexpectedRequest }
        paths.append(path)
        if holdNext {
            holdNext = false
            await withCheckedContinuation { waiting = $0 }
        }
        let body: String
        switch path {
        case "/track/841897052", "/track/isrc:USSM11915312":
            body = wrongID ? detail.replacingOccurrences(of: "\"id\":841897052", with: "\"id\":1") : detail
        case "/album/124362732", "/album/upc:0886448209393":
            body = #"{"id":124362732,"title":"JACKBOYS","upc":"886448209393"}"#
        case "/artist/249619382":
            body = #"{"id":249619382,"name":"Jackboys"}"#
        case "/search/track":
            body = #"{"data":[],"total":0}"#
        default: throw AdapterError.unexpectedRequest
        }
        return .init(status: status, mimeType: "application/json", body: Data(body.utf8))
    }
}

private func runNativeSharingChecks() async throws {
    func until(_ predicate: @escaping @Sendable () async -> Bool) async throws {
        let deadline = ContinuousClock().now.advanced(by: .seconds(3))
        while !(await predicate()) {
            guard ContinuousClock().now < deadline else { fatalError("Native request synchronization timeout") }
            try await Task.sleep(for: .milliseconds(1))
        }
    }
    let fixture = NativeShareFixture()
    let sharing = DeezerNativeEvidenceSharing()
    let catalogue = DeezerUnifiedCatalogue(exchange: { try await fixture.exchange($0) },
        maxConcurrent: 1, exactRequestSharing: sharing)
    let loader = DeezerRecordingEvidenceLoader(catalogue: catalogue)
    let trackKey = try DeezerPublicRoutes.detail(.track, id: 841897052).url!.absoluteString

    await fixture.hold()
    let first = Task { try await loader.load(trackID: 841897052) }
    try await until { await fixture.blocked() }
    let second = Task { try await catalogue.detail(.track, id: 841897052) }
    try await until { await sharing.pendingWaiters(for: trackKey) == 2 }
    check("M4.4 loader and detail share one native HTTP operation", await fixture.calls() == ["/track/841897052"])
    do {
        _ = try await catalogue.detail(.artist, id: 249619382)
        check("M4.4 distinct exact request respects existing global admission", false)
    } catch DeezerSearchCacheError.busy { check("M4.4 distinct exact request respects existing global admission", true) }
    do {
        _ = try await catalogue.search(.track, query: "JACKBOYS", window: .init())
        check("M4.4 search shares existing global admission", false)
    } catch DeezerSearchCacheError.busy { check("M4.4 search shares existing global admission", true) }
    first.cancel()
    do {
        _ = try await first.value
        check("M4.4 cancel one waiter leaves other request alive", false)
    } catch is CancellationError { check("M4.4 cancel one waiter leaves other request alive", true) }
    await fixture.release()
    guard case .track(let row) = try await second.value else { fatalError("Wrong native result") }
    check("M4.4 surviving detail retains exact ID", row.id == 841897052)
    let warm = try await loader.load(trackID: 841897052)
    let warmCalls = await fixture.calls()
    check("M4.4 native cache warm hit makes no request", warm.catalogueID == "deezer:track:841897052" && warmCalls.count == 1)

    let scope = CatalogIdentityRequestScope(catalogue: catalogue)
    let scopedNative = try await scope.nativeRecording(trackID: 841897052)
    let scopedNativeCalls = await fixture.calls()
    check("M4.5 scope uses the existing native cache", scopedNative.catalogueID == warm.catalogueID && scopedNativeCalls.count == 1)
    let artist = try await catalogue.detail(.artist, id: 249619382)
    guard case .artist(let artistRow) = artist else { fatalError("Wrong artist result") }
    let artistCalls = await fixture.calls()
    check("M4.4 distinct artist route stays scoped", artistRow.id == 249619382 && artistCalls.count == 2)
    let code = try await catalogue.exact(.isrc("ussm11915312"))
    let codeWarm = try await catalogue.exact(.isrc("USSM11915312"))
    guard case .track(let codeRow) = code, case .track(let codeWarmRow) = codeWarm else { fatalError("Wrong ISRC result") }
    let codeCalls = await fixture.calls()
    check("M4.4 exact ISRC normalized but separate from track ID", codeRow.id == codeWarmRow.id && codeCalls.count == 3)
    let upc = try await catalogue.exact(.upc("886448209393"))
    let padded = try await catalogue.exact(.upc("0886448209393"))
    guard case .album(let upcRow) = upc, case .album(let paddedRow) = padded else { fatalError("Wrong UPC result") }
    let upcCalls = await fixture.calls()
    check("M4.4 canonical native UPC shares existing cache", upcRow.id == paddedRow.id && upcCalls.count == 4)
    _ = try await catalogue.detail(.album, id: 124362732)
    check("M4.4 album ID and UPC remain distinct request scopes", (await fixture.calls()).count == 5)

    let errorFixture = NativeShareFixture()
    let errors = DeezerUnifiedCatalogue(exchange: { try await errorFixture.exchange($0) },
        exactRequestSharing: DeezerNativeEvidenceSharing())
    await errorFixture.setStatus(503)
    do {
        _ = try await errors.detail(.track, id: 841897052)
        check("M4.4 provider refusal propagated", false)
    } catch DeezerHTTPError.http(503) { check("M4.4 provider refusal propagated", (await errorFixture.calls()).count == 1) }
    await errorFixture.setStatus(200)
    await errorFixture.setWrongID(true)
    do {
        _ = try await errors.detail(.track, id: 841897052)
        check("M4.4 mismatched ID rejected", false)
    } catch DeezerDetailError.identityMismatch { check("M4.4 mismatched ID rejected", (await errorFixture.calls()).count == 2) }
    await errorFixture.setWrongID(false)
    _ = try await errors.detail(.track, id: 841897052)
    check("M4.4 failures do not poison native cache", (await errorFixture.calls()).count == 3)

    let drainFixture = NativeShareFixture()
    let drainSharing = DeezerNativeEvidenceSharing()
    let drainCatalogue = DeezerUnifiedCatalogue(exchange: { try await drainFixture.exchange($0) },
        exactRequestSharing: drainSharing)
    await drainFixture.hold()
    let canceled = Task { try await drainCatalogue.detail(.track, id: 841897052) }
    try await until { await drainFixture.blocked() }
    canceled.cancel()
    do {
        _ = try await canceled.value
        check("M4.4 last waiter cancellation exits promptly", false)
    } catch is CancellationError { check("M4.4 last waiter cancellation exits promptly", true) }
    await drainFixture.release()
    try await until { !(await drainSharing.hasFlight(for: trackKey)) }
    _ = try await drainCatalogue.detail(.track, id: 841897052)
    check("M4.4 canceled response not cached and admission released", (await drainFixture.calls()).count == 2)

    let zeroFixture = NativeShareFixture()
    let zero = DeezerUnifiedCatalogue(exchange: { try await zeroFixture.exchange($0) },
        ttl: .zero, exactRequestSharing: DeezerNativeEvidenceSharing())
    _ = try await zero.detail(.track, id: 841897052)
    _ = try await zero.detail(.track, id: 841897052)
    check("M4.4 sharing does not create second retained cache", (await zeroFixture.calls()).count == 2)

    let legacyFixture = NativeShareFixture()
    let legacy = DeezerUnifiedCatalogue(exchange: { try await legacyFixture.exchange($0) })
    await legacyFixture.hold()
    let old = Task { try await legacy.detail(.track, id: 841897052) }
    try await until { await legacyFixture.blocked() }
    do {
        _ = try await legacy.detail(.track, id: 841897052)
        check("M4.4 existing non-opt-in duplicate behavior unchanged", false)
    } catch DeezerSearchCacheError.duplicateInFlight { check("M4.4 existing non-opt-in duplicate behavior unchanged", true) }
    await legacyFixture.release()
    _ = try await old.value
}
