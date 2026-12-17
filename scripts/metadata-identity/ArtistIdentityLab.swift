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

@main private struct ArtistIdentityLab {
    static func main() async throws {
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
    }
}
