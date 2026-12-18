import Foundation

func runRecordingIdentityChecks() throws {
    typealias P = CatalogRecordingIdentityPolicy
    func checkM3(_ name: String, _ result: Bool) {
        guard result else { fatalError("FAIL recording identity: \(name)") }
        print("PASS recording identity: \(name)")
    }
    let artist = UUID(uuidString:"55814ae1-f5aa-4481-9878-05d9faf98c5a")!
    let guest = UUID(uuidString:"10000000-0000-4000-8000-000000000002")!
    let other = UUID(uuidString:"10000000-0000-4000-8000-000000000003")!
    let recording = UUID(uuidString:"682fcb93-48c1-4c7a-9771-3d5afddd001f")!
    let code = "USSM11915312"
    let mappings: [P.ArtistEvidence] = [
        .init(nativeArtistID:249619382, decision:.verified(artist)),
        .init(nativeArtistID:81764332, decision:.verified(artist)),
        .init(nativeArtistID:13200787, decision:.verified(guest)),
        .init(nativeArtistID:372565261, decision:.verified(other))
    ]
    func native(id: Int64 = 841897052, album: Int64 = 124362732,
                artists: [Int64] = [249619382], title: String = "JACKBOYS",
                isrc: String? = "USSM11915312", duration: Int? = 46000, explicit: Bool? = true) -> P.NativeRecording {
        .init(trackID:id, albumID:album, artistIDs:artists, title:title, isrc:isrc, durationMS:duration, explicit:explicit)
    }
    func witness(artists: [UUID]? = nil, title: String = "JACKBOYS",
                 codes: [String]? = nil, duration: Int? = 47000) -> P.Witness {
        .init(id:recording, title:title, artistIDs:artists ?? [artist], isrcs:codes ?? [code], durationMS:duration)
    }
    func decide(_ a: P.NativeRecording, _ b: P.NativeRecording,
                with evidence: [P.ArtistEvidence]? = nil, rows: [P.Witness]? = nil,
                complete: Bool = true) -> P.Decision {
        P.identify(a,b,artists:evidence ?? mappings,witnesses:rows ?? [witness()],complete:complete)
    }
    let left = native()
    // Hypothetical cross-edition pair, not a real captured second recording.
    // Artist mapping for the old ID is an explicitly synthetic premise.
    let right = native(id:900001,album:900002,artists:[81764332],isrc:"US-SM1-19-15312")
    checkM3("same exact recording preserves track and album IDs",
            decide(left,right) == .verified(recording) && left.trackID != right.trackID && left.albumID != right.albumID)
    checkM3("unverified old artist abstains", decide(left,right,with:[mappings[1]]) == .unknown)
    checkM3("homonymous verified artist conflicts", decide(left,native(artists:[372565261])) == .conflict)
    checkM3("different ISRC abstains", decide(left,native(isrc:"USSM11914990")) == .unknown)
    checkM3("missing ISRC abstains", decide(left,native(isrc:nil)) == .unknown)
    checkM3("clean/explicit conflict", decide(left,native(explicit:false)) == .conflict)
    checkM3("unknown explicit abstains", decide(left,native(explicit:nil)) == .unknown)
    checkM3("remix mismatch conflicts", decide(left,native(title:"JACKBOYS (Remix)")) == .conflict)
    checkM3("remaster marker mismatch conflicts", decide(left,native(title:"JACKBOYS (Remastered)")) == .conflict)
    checkM3("duration mismatch conflicts", decide(left,native(duration:50000)) == .conflict)
    checkM3("missing duration abstains", decide(left,native(duration:nil)) == .unknown)
    let collab = native(artists:[249619382,13200787])
    let collabRight = native(id:900003,album:900004,artists:[81764332,13200787])
    checkM3("all atomic collaborators required", decide(collab,collabRight,rows:[witness(artists:[artist,guest])]) == .verified(recording))
    checkM3("missing collaborator abstains", decide(collab,right) == .unknown)
    checkM3("missing provider collaborator abstains", decide(collab,collabRight) == .unknown)
    checkM3("multiple provider records abstain", decide(left,right,rows:[witness(),witness(artists:[other])]) == .unknown)
    checkM3("provider code not returned abstains", decide(left,right,rows:[witness(codes:[])]) == .unknown)
    checkM3("provider version conflict", decide(left,right,rows:[witness(title:"JACKBOYS (Live)")]) == .conflict)
    checkM3("partial provider response abstains", decide(left,right,complete:false) == .unknown)
    checkM3("ambiguous artist evidence abstains", decide(left,right,with:mappings + [mappings[0]]) == .unknown)
    // Actual album-list IDs share descriptions but have no track ISRCs.
    let realA = native(id:3457399781,album:787248701,artists:[81764332],title:"JB2 RADIO",isrc:nil,duration:32000)
    let realB = native(id:3921591431,album:947476781,artists:[81764332],title:"JB2 RADIO",isrc:nil,duration:32000)
    checkM3("captured 2025 rows without ISRC stay separate", decide(realA,realB) == .unknown)

    let raw = #"{"id":841897062,"title":"GANG GANG","duration":244,"isrc":"USSM11914990","explicit_lyrics":true,"artist":{"id":249619382,"name":"Jackboys"},"contributors":[{"id":249619382,"name":"Jackboys","role":"Main"},{"id":13200787,"name":"Sheck Wes","role":"Main"}],"album":{"id":124362732,"title":"JACKBOYS"}}"#
    func project(_ json: String) throws -> P.NativeRecording? {
        let detail = try DeezerDetailParser.parse(DeezerTrackDetail.self,data:Data(json.utf8),expectedID:841897062)
        return try DeezerRecordingEvidence(detail:detail,expectedID:841897062).recordingIdentitySelection
    }
    let selected = try project(raw)
    checkM3("native main collaboration preserved", selected?.trackID == 841897062 && selected?.albumID == 124362732 &&
            selected?.artistIDs == [249619382,13200787] && selected?.isrc == "USSM11914990")
    let missing = try project(raw.replacingOccurrences(of:#","contributors":[{"id":249619382,"name":"Jackboys","role":"Main"},{"id":13200787,"name":"Sheck Wes","role":"Main"}]"#,with:""))
    checkM3("missing contributor inventory abstains", missing == nil)
    let unknown = try project(raw.replacingOccurrences(of:#""name":"Sheck Wes","role":"Main""#,with:#""name":"Sheck Wes","role":"Unknown""#))
    checkM3("unknown contributor role abstains", unknown == nil)
}
