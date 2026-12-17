import Foundation

private struct ReleaseFixture: Decodable {
    struct Evidence: Decodable {
        struct Capture: Decodable {
            struct Row: Decodable {
                struct Track: Decodable { let id: Int64 }
                let id: Int64
                let artistID: Int64
                let upc: String?
                let trackCount: Int
                let trackListComplete: Bool
                let tracks: [Track]
            }
            let releases: [Row]
        }
        let nativeCapture: Capture
    }
    let m2Evidence: Evidence
}

func runReleaseIdentityChecks() throws {
    typealias P = CatalogReleaseIdentityPolicy
    func uuid(_ s: String) -> UUID { UUID(uuidString: s)! }
    func checkRelease(_ name: String, _ result: Bool) {
        guard result else { fatalError("FAIL release identity: \(name)") }
        print("PASS release identity: \(name)")
    }
    let fixture = try JSONDecoder().decode(ReleaseFixture.self, from: Data(contentsOf: URL(fileURLWithPath: "scripts/metadata-identity/fixtures.json")))
    let rows = fixture.m2Evidence.nativeCapture.releases
    func native(_ id: Int64) -> P.NativeRelease {
        let r = rows.first { $0.id == id }!
        precondition(r.trackListComplete)
        return .init(id: r.id, artistID: r.artistID, upc: r.upc, trackCount: r.trackCount,
                     trackIDs: r.tracks.map(\.id), orderedISRCs: nil)
    }
    let modern = uuid("55814ae1-f5aa-4481-9878-05d9faf98c5a")
    let group = uuid("7e9b11f2-4625-45e9-96b3-247e8982a270")
    let oldGroup = uuid("90c51cee-0079-4d87-9fac-5c2683a438ac")
    let wrong = UUID()
    let a = native(787248701), b = native(947476781), old = native(124362732), unrelated = native(991511541)
    let artist = P.ArtistEvidence(nativeArtistID: a.artistID, decision: .verified(modern))
    func claim(_ id: UUID = UUID(), groupID: UUID? = nil, credit: UUID? = nil,
               link: String? = nil, upc: String? = nil, count: Int? = nil,
               codes: [String]? = nil) -> P.ReleaseEvidence {
        .init(releaseID: id, groupID: groupID ?? group, groupArtistIDs: [credit ?? modern], releaseArtistIDs: [credit ?? modern],
              deezerURLs: link.map { [URL(string: $0)!] } ?? [], barcode: upc,
              trackCount: count, orderedISRCs: codes)
    }
    func url(_ id: Int64) -> String { "https://www.deezer.com/album/\(id)" }
    func decide(_ n: P.NativeRelease, _ evidence: [P.ReleaseEvidence], who: P.ArtistEvidence? = nil,
                complete: Bool = true) -> P.Decision {
        P.identify(native: n, artist: who ?? artist, candidates: evidence, complete: complete)
    }
    // Offline reconstruction of recorded public relationships; the active
    // relation and complete response flags are premises, not new live proof.
    let linked = claim(uuid("2fe39570-22cf-4e88-b2c6-29cc76fc9be0"), link: url(a.id), upc: a.upc, count: 17)
    let replacement = claim(uuid("1296e39a-8982-42cf-9df7-1b8f14a17b3c"), upc: a.upc, count: 17)
    let candidate = claim(uuid("f3a90dc9-923f-4cd4-9f91-4fed24adb948"), upc: b.upc, count: 18)
    checkRelease("17-track group conditional on complete active relation", decide(a, [linked, replacement]) == .verified(group))
    checkRelease("18-track UPC and count alone abstain", decide(b, [candidate]) == .unknown)
    let oldClaim = claim(groupID: oldGroup, link: url(old.id), upc: old.upc, count: 7)
    checkRelease("old artist unverified abstains", decide(old, [oldClaim], who: .init(nativeArtistID: old.artistID, decision: .unknown)) == .unknown)
    checkRelease("same title unrelated artist abstains", decide(unrelated, [linked, candidate], who: .init(nativeArtistID: unrelated.artistID, decision: .verified(wrong))) == .unknown)
    checkRelease("native artist scope mismatch", decide(a, [linked], who: .init(nativeArtistID: old.artistID, decision: .verified(modern))) == .unknown)
    checkRelease("partial provider response abstains", decide(a, [linked], complete: false) == .unknown)
    checkRelease("direct URL group conflict", decide(a, [linked, claim(groupID: oldGroup, link: url(a.id))]) == .conflict)
    checkRelease("barcode competing group conflict", decide(a, [linked, claim(groupID: oldGroup, upc: a.upc)]) == .conflict)
    checkRelease("wrong release/group artist credit abstains", decide(a, [claim(credit: wrong, link: url(a.id))]) == .unknown)
    checkRelease("untrusted URL host abstains", decide(a, [claim(link: "https://example.org/album/\(a.id)")]) == .unknown)
    let syntheticCodes = ["USSM11915312", "USSM11915313"]
    let exact = P.NativeRelease(id: 12345, artistID: a.artistID, upc: a.upc, trackCount: 2, trackIDs: [101,102], orderedISRCs: syntheticCodes)
    let duplicate = P.NativeRelease(id: exact.id, artistID: a.artistID, upc: a.upc, trackCount: 2, trackIDs: [101,101], orderedISRCs: syntheticCodes)
    let short = P.NativeRelease(id: exact.id, artistID: a.artistID, upc: a.upc, trackCount: 2, trackIDs: [101], orderedISRCs: syntheticCodes)
    let exactClaim = claim(upc: a.upc, count: 2, codes: syntheticCodes)
    checkRelease("synthetic UPC plus exact ordered ISRC group", decide(exact, [exactClaim]) == .verified(group))
    checkRelease("reordered recordings abstain", decide(exact, [claim(upc: a.upc, count: 2, codes: Array(syntheticCodes.reversed()))]) == .unknown)
    checkRelease("incomplete recording evidence abstains", decide(exact, [claim(upc: a.upc, count: 2, codes: [syntheticCodes[0]])]) == .unknown)
    checkRelease("duplicate native tracks abstain", decide(duplicate, [exactClaim]) == .unknown)
    checkRelease("incomplete native inventory abstains", decide(short, [exactClaim]) == .unknown)
    // Synthetic future direct evidence for b. Do NOT imply it was observed.
    let hypothetical = claim(link: url(b.id), upc: b.upc, count: 18)
    checkRelease("shared group is not edition equivalence",
                 decide(a, [linked]) == .verified(group) && decide(b, [hypothetical]) == .verified(group)
                 && a.id != b.id && Set(a.trackIDs).isDisjoint(with: b.trackIDs)
                 && a.trackCount == 17 && b.trackCount == 18 && b.trackIDs.contains(3921591601))
}
