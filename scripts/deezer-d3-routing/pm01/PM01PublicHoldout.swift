import Foundation

private struct PublicPair: Decodable {
    let id, group, truth, sourceReference, candidateReference, note: String
    let source, candidate: PMTrack
    let provenance: [String]
}
private struct Tally {
    var sameAccept = 0, sameOther = 0, differentAccept = 0, differentOther = 0, inconclusive = 0
    mutating func add(_ truth: String, _ verdict: PMVerdict) {
        if verdict == .inconclusive { inconclusive += 1 }
        switch (truth, verdict == .accept) {
        case ("same", true): sameAccept += 1
        case ("same", false): sameOther += 1
        case ("different", true): differentAccept += 1
        case ("different", false): differentOther += 1
        default: fatalError("unknown public reference")
        }
    }
    var description: String {
        "sameAccepted=\(sameAccept) sameNotAccepted=\(sameOther) differentAccepted=\(differentAccept) differentNotAccepted=\(differentOther) inconclusive=\(inconclusive)"
    }
}
@main struct PM01PublicHoldout {
    private static func projected(_ t: PMTrack, code: Bool, audio: Bool) -> PMTrack {
        PMTrack(title:t.title,artists:t.artists,album:t.album,duration:t.duration,
                isrc:code ? t.isrc : nil,explicit:t.explicit,kind:audio ? "studio" : t.kind)
    }
    private static func m1(_ t: PMTrack) -> CanonicalTrack {
        CanonicalMetadataParser.parse(title:t.title,artists:t.artists,album:t.album,
                                      durationSeconds:t.duration.map{Double($0)},isrc:t.isrc)
    }
    static func main() throws {
        precondition(CommandLine.arguments.count == 2)
        let pairs = try JSONDecoder().decode([PublicPair].self,from:Data(contentsOf:URL(fileURLWithPath:CommandLine.arguments[1])))
        precondition(pairs.count == 16 && Set(pairs.map(\.id)).count == 16 && Set(pairs.map(\.group)).count == 4)
        precondition(pairs.allSatisfy {
            ($0.truth == "same" && $0.sourceReference == $0.candidateReference ||
             $0.truth == "different" && $0.sourceReference != $0.candidateReference) &&
             $0.source.kind == "unknown" && $0.candidate.kind == "unknown" &&
             !$0.provenance.isEmpty && !$0.note.isEmpty
        })
        print("PM01H_START pairs=16 groups=4 externalMetadata=true noAttestations=true codeProjection=recordingLevelWhereUnique")
        for includeCode in [false,true] {
            let arm = includeCode ? "recordingCodeProjection" : "noCode"
            var totals = [String:Tally]()
            for row in pairs {
                let s = projected(row.source,code:includeCode,audio:false)
                let c = projected(row.candidate,code:includeCode,audio:false)
                let audio = projected(c,code:includeCode,audio:true)
                let b = TextMatch.catalogueAudioRejection(
                    wantedTitle:s.title,wantedArtists:s.artists,wantedAlbum:s.album,wantedDuration:s.duration,
                    candidateTitle:c.title,candidateArtists:c.artists,candidateAlbum:c.album,candidateDuration:c.duration)
                let m = BlindadoMatcher.evaluate(source:m1(s),candidate:m1(c))
                let m2 = PMEvidentialPrototype.evaluate(s,audio)
                let m3 = PMContextualPrototype.evaluate(s,audio,attestations:[])
                let observed = PMContextualPrototype.evaluate(s,c,attestations:[])
                let results: [(String,PMVerdict,String)] = [
                    ("B0_TITLE_CREDIT_CORE",b == nil ? .accept : .reject,b?.rawValue ?? "eligible"),
                    ("M1",m.isAccepted ? .accept : .reject,m.veto?.rawValue ?? String(format:"score_%.6f",m.score)),
                    ("M2_CONDITIONAL_AUDIO",m2.verdict,m2.reason),
                    ("M3_CONDITIONAL_AUDIO",m3.verdict,m3.reason),
                    ("M3_OBSERVED_TYPE",observed.verdict,observed.reason)
                ]
                for (model,verdict,reason) in results {
                    totals[model,default:Tally()].add(row.truth,verdict)
                    print("PM01H_PAIR arm=\(arm) model=\(model) row=\(row.id) group=\(row.group) reference=\(row.truth) decision=\(verdict.rawValue) reason=\(reason)")
                }
            }
            for model in totals.keys.sorted() {
                print("PM01H_TOTAL arm=\(arm) model=\(model) \(totals[model]!.description)")
            }
        }
        print("PM01H_COMPLETE noNetwork=true noPlayback=true noIPA=true")
    }
}
