import Foundation

enum MusicQualityMode: Sendable { case auto, off, high, cd, lossless }
enum EclipseStreamGate { enum Priority: Sendable { case normal } }
struct MusicAddonInstallation: Sendable {
    let fixture: ProviderFixture
    var key: String { "fixture" }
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
    init(direct: AddonTrack?, tracks: [AddonTrack], lookup: String?, streams: [String: AddonStream]) {
        self.direct = direct; self.tracks = tracks; self.lookup = lookup; self.streams = streams
    }
    func identity() -> AddonTrack? { calls.append("resolve"); return direct }
    func search() -> [AddonTrack] { calls.append("search"); return tracks }
    func isrc() -> String? { calls.append("isrc"); return lookup }
    func stream(_ id: String, quality: AddonStreamQuality) throws -> AddonStream {
        calls.append("stream:" + id + ":" + quality.rawValue)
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
    func search(_ query: String, limit: Int) async throws -> [AddonTrack] { await fixture.search() }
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
    }
}
