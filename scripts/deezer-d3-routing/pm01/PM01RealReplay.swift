import Foundation

private struct Row: Decodable {
    let id, group, provider: String
    let source, candidate: PMTrack
    let observedB0, observedReason, truth, note: String
}
private struct Counts {
    var sameAccepted = 0, sameNotAccepted = 0, differentAccepted = 0, differentNotAccepted = 0
    var unknownAccepted = 0, unknownNotAccepted = 0, inconclusive = 0
    mutating func add(_ truth: String, _ verdict: PMVerdict) {
        if verdict == .inconclusive { inconclusive += 1 }
        switch (truth, verdict == .accept) {
        case ("same", true): sameAccepted += 1
        case ("same", false): sameNotAccepted += 1
        case ("different", true): differentAccepted += 1
        case ("different", false): differentNotAccepted += 1
        case ("unknown", true): unknownAccepted += 1
        case ("unknown", false): unknownNotAccepted += 1
        default: fatalError("unexpected reference label")
        }
    }
    var report: String {
        "sameAccepted=\(sameAccepted) sameNotAccepted=\(sameNotAccepted) differentAccepted=\(differentAccepted) differentNotAccepted=\(differentNotAccepted) unknownAccepted=\(unknownAccepted) unknownNotAccepted=\(unknownNotAccepted) inconclusive=\(inconclusive)"
    }
}
@main struct PM01RealReplay {
    private static func supplied(_ t: PMTrack) -> CanonicalTrack {
        CanonicalMetadataParser.parse(title:t.title,artists:t.artists,album:t.album,
            durationSeconds:t.duration.map { Double($0) },isrc:t.isrc)
    }
    // Provider search rows are audio catalogue candidates, not acoustically
    // verified studio recordings. Report M2 in both observed and conditional modes.
    private static func assumingStudio(_ t: PMTrack) -> PMTrack {
        PMTrack(title:t.title,artists:t.artists,album:t.album,duration:t.duration,
                isrc:t.isrc,explicit:t.explicit,kind:"studio")
    }
    static func main() throws {
        precondition(CommandLine.arguments.count == 3)
        let rows = try JSONDecoder().decode([Row].self,from:Data(contentsOf:URL(fileURLWithPath:CommandLine.arguments[1])))
        precondition(rows.count == 35 && Set(rows.map(\.id)).count == 35)
        precondition(Set(rows.map(\.group)).count == 7)
        precondition(rows.allSatisfy {
            ["same","different","unknown"].contains($0.truth) &&
            ["addon","jio"].contains($0.provider) &&
            ["accept","reject"].contains($0.observedB0) &&
            !$0.note.isEmpty && $0.candidate.kind == "unknown" && $0.candidate.explicit == nil
        })
        let attestations = try JSONDecoder().decode([PMRecordingAttestation].self,from:Data(contentsOf:URL(fileURLWithPath:CommandLine.arguments[2])))
        PMContextualChecks.run()
        let models = ["B0_OBSERVED","M1_SUPPLIED","M2_OBSERVED_TYPE","M2_CONDITIONAL_AUDIO","M3_OBSERVED_TYPE","M3_CONDITIONAL_NO_ATTESTATION","M3_CONDITIONAL_ATTESTED"]
        var totals = [String:Counts]()
        var groups = [String:Counts]()
        print("PM01B_START curatedIncidentPairs=\(rows.count) groups=7 independentHoldout=false reference=metadata_not_acoustic")
        for row in rows {
            let m1 = BlindadoMatcher.evaluate(source:supplied(row.source),candidate:supplied(row.candidate))
            let m2 = PMEvidentialPrototype.evaluate(row.source,row.candidate)
            let m2Conditional = PMEvidentialPrototype.evaluate(row.source,assumingStudio(row.candidate))
            let m3 = PMContextualPrototype.evaluate(row.source,row.candidate,attestations:attestations)
            let m3Unassisted = PMContextualPrototype.evaluate(row.source,assumingStudio(row.candidate),attestations:[])
            let m3Attested = PMContextualPrototype.evaluate(row.source,assumingStudio(row.candidate),attestations:attestations)
            let results: [(PMVerdict,String)] = [
                (row.observedB0 == "accept" ? .accept : .reject,row.observedReason),
                (m1.isAccepted ? .accept : .reject,m1.veto?.rawValue ?? String(format:"score_%.6f",m1.score)),
                (m2.verdict,m2.reason),
                (m2Conditional.verdict,m2Conditional.reason),
                (m3.verdict,m3.reason),
                (m3Unassisted.verdict,m3Unassisted.reason),
                (m3Attested.verdict,m3Attested.reason)
            ]
            for (model,result) in zip(models,results) {
                totals[model,default:Counts()].add(row.truth,result.0)
                groups[model + ":" + row.group,default:Counts()].add(row.truth,result.0)
                print("PM01B_PAIR model=\(model) id=\(row.id) group=\(row.group) provider=\(row.provider) reference=\(row.truth) decision=\(result.0.rawValue) reason=\(result.1)")
            }
        }
        for model in models {
            print("PM01B_TOTAL model=\(model) \(totals[model]!.report)")
            for group in Set(rows.map(\.group)).sorted() {
                print("PM01B_GROUP model=\(model) group=\(group) \(groups[model + ":" + group]!.report)")
            }
        }
        print("PM01B_REAL_REPLAY_COMPLETE noNetwork=true noPlayback=true noIPA=true")
    }
}
