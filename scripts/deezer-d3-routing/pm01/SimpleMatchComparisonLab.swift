import Foundation

private struct Candidate: Decodable {
    let track: SimpleMatchTrack
    let truth: String
}
private struct Scenario: Decodable {
    let id: String
    let source: SimpleMatchTrack
    let candidates: [Candidate]
}
private struct Pair: Decodable {
    let id: String
    let provider: String?
    let source, candidate: SimpleMatchTrack
    let truth: String
}
private struct Tally {
    var accepted = [String:Int]()
    var rejected = [String:Int]()
    mutating func add(_ truth:String, _ yes:Bool) {
        if yes { accepted[truth, default:0] += 1 }
        else { rejected[truth, default:0] += 1 }
    }
    var report:String {
        ["same","different","unknown"].map { key in
            "\(key)Accepted=\(accepted[key,default:0]) \(key)Rejected=\(rejected[key,default:0])"
        }.joined(separator:" ")
    }
}

@main
struct SimpleMatchComparisonLab {
    private static func value(_ model:String, _ wanted:SimpleMatchTrack,
                              _ row:SimpleMatchTrack, _ provider:String) -> Double? {
        switch model {
        case "BASELINE": return SimpleMatchExperiment.baseline(wanted,row,provider:provider)
        case "IMPORT_50_40_10": return SimpleMatchExperiment.reference(wanted,row)
        case "GUARDED_50_40_10": return SimpleMatchExperiment.guarded(wanted,row)
        case "CENTRAL_PLAYBACK":
            guard row.kind != "video" else { return nil }
            if let x = wanted.explicit, let y = row.explicit, x != y { return nil }
            if let x = wanted.explicit, !MusicVersionPolicy.isCompatible(candidateTitle:row.title,requestedExplicit:x) { return nil }
            guard TextMatch.cataloguePlaybackRejection(
                wantedTitle:wanted.title,wantedArtists:wanted.artists,wantedAlbum:wanted.album,
                wantedDuration:wanted.duration,wantedISRC:wanted.isrc,candidateTitle:row.title,
                candidateArtists:row.artists,candidateAlbum:row.album,candidateDuration:row.duration,
                candidateISRC:row.isrc,requiresTiming:provider == "jio") == nil else { return nil }
            return Double(TextMatch.cataloguePlaybackRank(wantedTitle:wanted.title,wantedAlbum:wanted.album,
                wantedDuration:wanted.duration,wantedISRC:wanted.isrc,candidateTitle:row.title,
                candidateAlbum:row.album,candidateDuration:row.duration,candidateISRC:row.isrc,wantedArtists:wanted.artists,candidateArtists:row.artists))
        case "STRICT_FIRST":
            if SimpleMatchExperiment.baseline(wanted,row,provider:provider) != nil { return 4 }
            guard let a = wanted.duration, let b = row.duration,
                  (1...86400).contains(a), (1...86400).contains(b), abs(a-b) <= 3,
                  !TextMatch.normalize(wanted.title).isEmpty,
                  TextMatch.normalize(wanted.title) == TextMatch.normalize(row.title) else { return nil }
            return SimpleMatchExperiment.guarded(wanted,row)
        default: fatalError("unknown model")
        }
    }
    private static func count(_ label:String, _ pairs:[Pair], _ models:[String]) {
        for p in pairs {
            let provider = p.provider ?? "addon"
            let baseline = value("BASELINE",p.source,p.candidate,provider) != nil
            let guarded = value("GUARDED_50_40_10",p.source,p.candidate,provider) != nil
            let strict = value("STRICT_FIRST",p.source,p.candidate,provider) != nil
            let central = value("CENTRAL_PLAYBACK",p.source,p.candidate,provider) != nil
            if baseline != central {
                print("R5_CENTRAL_DRIFT dataset=\(label) id=\(p.id) truth=\(p.truth) baseline=\(baseline) central=\(central)")
            }
            precondition(p.truth != "same" || !baseline || central, "central lost known positive \(p.id)")
            precondition(p.truth != "different" || !central || baseline, "central admitted new known negative \(p.id)")
            if baseline != guarded || baseline != strict {
                print("R5_SIMPLE_DRIFT dataset=\(label) id=\(p.id) truth=\(p.truth) baseline=\(baseline) guarded=\(guarded) strictFirst=\(strict)")
            }
            precondition(!baseline || strict, "strict-first lost existing candidate \(p.id)")
            precondition(p.truth != "different" || !strict || baseline, "strict-first admitted new known negative \(p.id)")
        }
        for model in models {
            var m = Tally()
            for p in pairs {
                let result = value(model,p.source,p.candidate,p.provider ?? "addon")
                m.add(p.truth,result != nil)
                if result != nil && p.truth == "different" {
                    print("R5_SIMPLE_FALSE_POSITIVE dataset=\(label) model=\(model) id=\(p.id)")
                }
                if model == "GUARDED_50_40_10", result != nil, p.truth == "same",
                   value("BASELINE",p.source,p.candidate,p.provider ?? "addon") == nil {
                    print("R5_SIMPLE_RECOVERED dataset=\(label) id=\(p.id)")
                }
            }
            print("R5_SIMPLE_METRICS dataset=\(label) model=\(model) \(m.report)")
        }
    }
    static func main() throws {
        precondition(CommandLine.arguments.count == 4)
        let decoder = JSONDecoder()
        let scenarios = try decoder.decode([Scenario].self,from:Data(contentsOf:URL(fileURLWithPath:CommandLine.arguments[1])))
        let real = try decoder.decode([Pair].self,from:Data(contentsOf:URL(fileURLWithPath:CommandLine.arguments[2])))
        let hold = try decoder.decode([Pair].self,from:Data(contentsOf:URL(fileURLWithPath:CommandLine.arguments[3])))
        precondition(scenarios.count == 53 && real.count == 35 && hold.count == 16)
        let fixtures = scenarios.flatMap { scenario in
            scenario.candidates.enumerated().map { i, c in
                Pair(id:"\(scenario.id):\(i)",provider:nil,source:scenario.source,candidate:c.track,truth:c.truth)
            }
        }
        precondition(fixtures.count == 79)
        let models = ["BASELINE","IMPORT_50_40_10","GUARDED_50_40_10","STRICT_FIRST","CENTRAL_PLAYBACK"]
        count("fixtures",fixtures,models)
        count("captured",real,models)
        count("public",hold,models)

        for model in models {
            var outcome = [String:Int]()
            for scenario in scenarios {
                let valid = scenario.candidates.enumerated().compactMap { i, c -> (Candidate,Double,Int)? in
                    guard let v = value(model,scenario.source,c.track,"addon") else { return nil }
                    return (c,v,i)
                }.sorted { $0.1 == $1.1 ? $0.2 < $1.2 : $0.1 > $1.1 }
                if model == "STRICT_FIRST",
                   let old = scenario.candidates.firstIndex(where: {
                       value("BASELINE",scenario.source,$0.track,"addon") != nil
                   }) {
                    precondition(valid.first?.2 == old, "strict-first displaced existing winner \(scenario.id)")
                }
                if let first = valid.first {
                    if model == "CENTRAL_PLAYBACK" {
                        precondition(first.0.truth != "different", "central selected known wrong recording \(scenario.id)")
                    }
                    // Scores equal within epsilon are ambiguous, not a reason
                    // to autoplay the arbitrary first row for guarded method.
                    if (model == "GUARDED_50_40_10" || (model == "STRICT_FIRST" && first.1 < 4)),
                       valid.count > 1, abs(first.1-valid[1].1) < 0.000001 {
                        outcome["tieAbstain",default:0] += 1
                    } else {
                        outcome[first.0.truth,default:0] += 1
                    }
                } else { outcome["noCandidate",default:0] += 1 }
            }
            print("R5_SIMPLE_SELECTION model=\(model) same=\(outcome["same",default:0]) different=\(outcome["different",default:0]) unknown=\(outcome["unknown",default:0]) ties=\(outcome["tieAbstain",default:0]) none=\(outcome["noCandidate",default:0])")
        }

        // Controls must not be weakened simply to improve the match rate.
        for id in ["same-isrc-other-artist","different-isrc","duration-18s","version-live","version-karaoke","version-instrumental","video","explicit-vs-clean","remaster-required","dracula-structured"] {
            guard let sc = scenarios.first(where:{$0.id == id}) else { fatalError("missing case \(id)") }
            precondition(sc.candidates.filter{$0.truth == "different"}.allSatisfy {
                SimpleMatchExperiment.guarded(sc.source,$0.track) == nil
            }, "guard regression \(id)")
        }
        guard let h10 = hold.first(where:{$0.id == "H10"}), let h13 = hold.first(where:{$0.id == "H13"}) else { fatalError("missing holdout") }
        precondition(SimpleMatchExperiment.guarded(h10.source,h10.candidate) != nil, "corroborated missing guest in reference experiment")
        precondition(value("CENTRAL_PLAYBACK",h10.source,h10.candidate,"addon") != nil, "corroborated missing guest in production")
        precondition(SimpleMatchExperiment.guarded(h13.source,h13.candidate) == nil, "conflicting ISRC")
        // Same recording in a different release with no ISRC. Explicit
        // collaboration and known contradictory ISRC still fail closed.
        for provider in ["addon","jio","youtube"] {
            for id in ["H01","H06","H14","H15"] {
                guard let row = hold.first(where:{$0.id == id}) else { fatalError("missing release case") }
                precondition(value("CENTRAL_PLAYBACK",row.source,row.candidate,provider) != nil, "cross-release \(provider) \(id)")
            }
            for id in ["H07","H08","H12","H13","H16"] {
                guard let row = hold.first(where:{$0.id == id}) else { fatalError("missing negative case") }
                precondition(value("CENTRAL_PLAYBACK",row.source,row.candidate,provider) == nil, "negative \(provider) \(id)")
            }
        }
        func conflict(_ code: String?, _ title: String = "Song", _ artists: [String] = ["Artist"], _ duration: Int? = 200) -> String? {
            TextMatch.cataloguePlaybackRejection(wantedTitle:"Song",wantedArtists:["Artist"],wantedAlbum:"Album",wantedDuration:200,wantedISRC:"USAAA2600001",candidateTitle:title,candidateArtists:artists,candidateAlbum:"Compilation",candidateDuration:duration,candidateISRC:code)
        }
        precondition(conflict("GBBBB2600002") == nil)
        precondition(conflict("USAAA2500002") == nil)
        precondition(conflict("USAAA2600002") == "isrc")
        precondition(conflict("GBBBB2600002","Song",["Artist"],nil) != nil)
        precondition(conflict("GBBBB2600002","Song",["Artist"],203) != nil)
        precondition(conflict("GBBBB2600002","Song",["Other"]) != nil)
        precondition(conflict("GBBBB2600002","Song (Remix)") != nil)
        precondition(conflict("GBBBB2600002","Song (Instrumental)") != nil)
        func rank(_ code: String?, _ duration: Int = 200) -> Int {
            TextMatch.cataloguePlaybackRank(wantedTitle:"Song",wantedAlbum:"Album",wantedDuration:200,wantedISRC:"USAAA2600001",candidateTitle:"Song",candidateAlbum:"Compilation",candidateDuration:duration,candidateISRC:code)
        }
        precondition(rank("USAAA2600001") > rank(nil) && rank(nil) > rank("GBBBB2600002"))
        precondition(rank(nil,200) > rank("USAAA2600001",205))
        precondition(conflict("USAAA2600002","Song",["Other"]) == "performer")
        print("R5_ISRC_FALLBACK_PASS controls=11")
        print("R5_CENTRAL_MATCH_LAB_PASS corpus=130 providerReleaseControls=27 metadataOnly=true")
    }
}
