import Foundation

private final class RecordingTrace: @unchecked Sendable {
    private let lock = NSLock()
    private var mode = ""
    private var paths: [String] = []
    func reset(_ value: String) { lock.withLock { mode = value; paths = [] } }
    func record(_ path: String) -> String { lock.withLock { paths.append(path); return mode } }
    func read() -> [String] { lock.withLock { paths } }
}

private final class RecordingIdentityProtocol: URLProtocol, @unchecked Sendable {
    static let trace = RecordingTrace()
    static let code = "USABC2600001"
    static let artist = "55814ae1-f5aa-4481-9878-05d9faf98c5a"
    static let guest = "10000000-0000-4000-8000-000000000002"
    static let recording = "682fcb93-48c1-4c7a-9771-3d5afddd001f"
    static let title = "Synthetic identity recording"
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url, url.host == "musicbrainz.org",
              request.value(forHTTPHeaderField: "User-Agent") == "Apollo/0.14.0 (https://github.com/Mosas123/Apollo)",
              request.value(forHTTPHeaderField: "Accept") == "application/json" else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse)); return
        }
        let mode = Self.trace.record(url.path)
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard url.path == "/ws/2/isrc/\(Self.code)",
              query.first(where: { $0.name == "inc" })?.value == "artist-credits+isrcs",
              query.first(where: { $0.name == "fmt" })?.value == "json" else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL)); return
        }
        var row: [String: Any] = ["id":Self.recording, "title":Self.title, "length":47000,
            "isrcs":[Self.code, "USABC2600002"],
            "artist-credit":[["name":"Display A","artist":["id":Self.artist]],["name":"Display B","artist":["id":Self.guest]]]]
        var status = 200
        switch mode {
        case "missing-code": row.removeValue(forKey:"isrcs")
        case "wrong-code": row["isrcs"] = ["USABC2600002"]
        case "missing-credit": row["artist-credit"] = [["name":"Display A","artist":["id":Self.artist]],["name":"Display B"]]
        case "missing-length": row.removeValue(forKey:"length")
        case "wrong-credit": row["artist-credit"] = [["name":"Display A","artist":["id":Self.guest]],["name":"Display B","artist":["id":Self.artist]]]
        case "206": status = 206
        case "503": status = 503
        case "429": status = 429
        case "404": status = 404
        case "good", "ambiguous", "truncated": break
        default: status = 400 // A misspelled fixture mode must never simulate success.
        }
        var payload: [String: Any] = ["recordings":[row]]
        if mode == "ambiguous" {
            var unrelated = row
            unrelated["id"] = "10000000-0000-4000-8000-000000000003"
            unrelated["title"] = "Different title"
            payload["recordings"] = [row, unrelated]
        }
        if mode == "truncated" { payload["recording-count"] = 2 }
        let response = HTTPURLResponse(url: url,statusCode:status,httpVersion:nil,
            headerFields:["Content-Type":"application/json"])!
        client?.urlProtocol(self,didReceive:response,cacheStoragePolicy:.notAllowed)
        client?.urlProtocol(self,didLoad:try! JSONSerialization.data(withJSONObject:payload))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

func runRecordingAssemblyChecks() async throws {
    typealias P = CatalogRecordingIdentityPolicy
    typealias ProtocolFixture = RecordingIdentityProtocol
    func checkAssembly(_ name: String, _ result: Bool) {
        guard result else { fatalError("FAIL recording assembly: \(name)") }
        FileHandle.standardOutput.write(Data("PASS recording assembly: \(name)\n".utf8))
    }
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [ProtocolFixture.self]
    let session = URLSession(configuration:config)
    defer { session.invalidateAndCancel() }
    let client = MusicBrainzClient(session:session)
    let artist = UUID(uuidString:ProtocolFixture.artist)!
    let guest = UUID(uuidString:ProtocolFixture.guest)!
    let recording = UUID(uuidString:ProtocolFixture.recording)!
    let evidence: [P.ArtistEvidence] = [
        .init(nativeArtistID:1,decision:.verified(artist)),
        .init(nativeArtistID:2,decision:.verified(artist)),
        .init(nativeArtistID:3,decision:.verified(guest))
    ]
    func track(id: Int64 = 10, album: Int64 = 100, artists: [Int64] = [1,3],
               code: String? = "USABC2600001", explicit: Bool? = true) -> P.NativeRecording {
        .init(trackID:id,albumID:album,artistIDs:artists,title:ProtocolFixture.title,isrc:code,
              durationMS:46000,explicit:explicit)
    }
    let left = track(), right = track(id:20,album:200,artists:[2,3],code:"US-ABC-26-00001")
    let trace = ProtocolFixture.trace
    trace.reset("good")
    let missing = try await client.recordingIdentity(left,track(code:nil),artists:evidence)
    checkAssembly("missing ISRC zero requests", missing == .unknown && trace.read().isEmpty)
    let explicit = try await client.recordingIdentity(left,track(explicit:false),artists:evidence)
    checkAssembly("explicit mismatch zero requests", explicit == .conflict && trace.read().isEmpty)
    let unknown = try await client.recordingIdentity(left,right,artists:[evidence[0],evidence[1]])
    checkAssembly("unverified collaborator zero requests", unknown == .unknown && trace.read().isEmpty)
    let subset = try await client.recordingIdentity(left,track(artists:[1]),artists:evidence)
    checkAssembly("missing collaborator zero requests", subset == .unknown && trace.read().isEmpty)
    let incompatible = try await client.recordingIdentity(left,track(artists:[3,1]),artists:evidence)
    checkAssembly("incompatible verified lead zero requests", incompatible == .conflict && trace.read().isEmpty)

    let legacyKey = "isrc|\(ProtocolFixture.code)|\(TextMatch.normalize(ProtocolFixture.title))|display a|46000"
    let cached = MusicBrainzRecording(id:ProtocolFixture.recording,title:ProtocolFixture.title,
        artistCredit:"Display A",lengthMS:46000,isrcs:[ProtocolFixture.code],releaseDate:nil,score:100)
    await MusicBrainzCache.shared.store(cached,for:legacyKey)
    let valid = try await client.recordingIdentity(left,right,artists:evidence)
    checkAssembly("compatible pair one exact request with complete verified ID credits", valid == .verified(recording) && trace.read().count == 1)
    trace.reset("good")
    let raw = try await client.exactIdentityRecording(isrc:ProtocolFixture.code)
    checkAssembly("returned ISRC list and atomic artist IDs preserved", raw?.isrcs == [ProtocolFixture.code,"USABC2600002"] && raw?.artistIDs == [artist,guest] && trace.read().count == 1)
    for mode in ["missing-code","wrong-code","missing-credit","missing-length","ambiguous","truncated","404"] {
        trace.reset(mode)
        let value = try await client.recordingIdentity(left,right,artists:evidence)
        checkAssembly("\(mode) abstains after one request", value == .unknown && trace.read().count == 1)
    }
    trace.reset("wrong-credit")
    let mismatch = try await client.recordingIdentity(left,right,artists:evidence)
    checkAssembly("wrong verified lead conflicts", mismatch == .conflict && trace.read().count == 1)
    for status in [206,429,503] {
        trace.reset(String(status))
        do {
            _ = try await client.recordingIdentity(left,right,artists:evidence)
            checkAssembly("HTTP \(status) propagated without retry", false)
        } catch MusicBrainzError.http(let observed) {
            checkAssembly("HTTP \(status) propagated without retry", observed == status && trace.read().count == 1)
        }
    }
    let legacy = await client.cachedExactRecording(isrc:ProtocolFixture.code,title:ProtocolFixture.title,artist:"Display A",durationMS:46000)
    let otherCache = await client.cachedExactRecording(isrc:ProtocolFixture.code,title:ProtocolFixture.title,artist:"Display B",durationMS:46000)
    checkAssembly("legacy cache remains untouched", legacy == cached && otherCache == nil)
}
