import Foundation

private struct Candidate: Codable {
    let track: PMTrack
    let truth: String
    let note: String
}
private struct Scenario: Codable {
    let id: String
    let group: String
    let source: PMTrack
    let candidates: [Candidate]
    let note: String
}
private enum Model: String, CaseIterable {
    case baseline = "B0_148"
    case supplied = "M1_SUPPLIED"
    case evidence = "M2_EVIDENCE"
}
private struct PairResult {
    let verdict: PMVerdict
    let reason: String
    let score: Double?
}
private struct Metrics {
    var tp = 0, fp = 0, fn = 0, tn = 0
    var unknownPairs = 0, unknownAccepted = 0, inconclusive = 0
    var correct = 0, wrong = 0, unknownSelected = 0, missed = 0, noKnownPositiveAbstain = 0
    var orderChanged = 0, truthChanged = 0
    var elapsed: [UInt64] = []
    mutating func pair(_ result: PairResult, truth: String) {
        if result.verdict == .inconclusive { inconclusive += 1 }
        let accepted = result.verdict == .accept
        switch truth {
        case "same": if accepted { tp += 1 } else { fn += 1 }
        case "different": if accepted { fp += 1 } else { tn += 1 }
        default: unknownPairs += 1; if accepted { unknownAccepted += 1 }
        }
    }
    mutating func query(_ scenario: Scenario, selected: Int?) {
        if let selected {
            switch scenario.candidates[selected].truth {
            case "same": correct += 1
            case "different": wrong += 1
            default: unknownSelected += 1
            }
        } else if scenario.candidates.contains(where: { $0.truth == "same" }) { missed += 1 }
        else { noKnownPositiveAbstain += 1 }
    }
    private func ratio(_ numerator: Int, _ denominator: Int) -> String {
        guard denominator > 0 else { return "NA" }
        return String(format:"%.4f",Double(numerator)/Double(denominator))
    }
    func report(_ model: Model) {
        let sorted = elapsed.sorted()
        func percentile(_ q: Double) -> UInt64 {
            guard !sorted.isEmpty else { return 0 }
            let i = max(0,min(sorted.count-1,Int(ceil(Double(sorted.count)*q))-1))
            return sorted[i]/1000
        }
        print("PM01_METRICS model=\(model.rawValue) pairTP=\(tp) pairFP=\(fp) pairFN=\(fn) pairTN=\(tn) unknownPairs=\(unknownPairs) unknownAccepted=\(unknownAccepted) inconclusive=\(inconclusive) pairPrecision=\(ratio(tp,tp+fp)) pairRecall=\(ratio(tp,tp+fn))")
        print("PM01_SELECTION model=\(model.rawValue) correct=\(correct) wrong=\(wrong) unknown=\(unknownSelected) missed=\(missed) noKnownPositiveAbstain=\(noKnownPositiveAbstain) knownSelectionPrecision=\(ratio(correct,correct+wrong)) orderChanged=\(orderChanged) truthChanged=\(truthChanged) p50us=\(percentile(0.50)) p95us=\(percentile(0.95))")
    }
}
@main struct PM01MatchingLab {
    private static func sourceSong(_ track: PMTrack, index: Int) -> SongItem {
        let id = "deezer:track:\(index+1)"
        return song(track,id:id,catalogueID:id)
    }
    private static func candidateSong(_ track: PMTrack, index: Int) -> SongItem {
        song(track,id:String(format:"P%010d",index+1),catalogueID:nil)
    }
    private static func song(_ t: PMTrack, id: String, catalogueID: String?) -> SongItem {
        SongItem(videoId:id,title:t.title,artists:t.artists.map { YTArtist(name:$0,id:nil) },
            album:t.album,duration:t.duration ?? 0,isExplicit:t.explicit ?? false,
            musicVideoType:t.kind == "studio" ? "MUSIC_VIDEO_TYPE_ATV" : (t.kind == "video" ? "MUSIC_VIDEO_TYPE_OMV" : nil),
            catalogID:catalogueID,isrc:t.isrc)
    }
    private static func supplied(_ t: PMTrack) -> CanonicalTrack {
        CanonicalMetadataParser.parse(title:t.title,artists:t.artists,album:t.album,
            durationSeconds:t.duration.map { Double($0) },isrc:t.isrc)
    }
    private static func pair(_ m: Model, source: PMTrack, candidate: PMTrack, si: Int, ci: Int) -> PairResult {
        switch m {
        case .baseline:
            let reason = DeezerCarrierHandoff.rejection(sourceSong(source,index:si),candidateSong(candidate,index:ci))
            return .init(verdict:reason == nil ? .accept : .reject,reason:reason ?? "accepted",score:nil)
        case .supplied:
            let e = BlindadoMatcher.evaluate(source:supplied(source),candidate:supplied(candidate))
            return .init(verdict:e.isAccepted ? .accept : .reject,reason:e.veto?.rawValue ?? "score",score:e.score)
        case .evidence:
            let e = PMEvidentialPrototype.evaluate(source,candidate)
            return .init(verdict:e.verdict,reason:e.reason,score:nil)
        }
    }
    private static func select(_ m: Model, _ s: Scenario, si: Int, order: [Int]) -> Int? {
        switch m {
        case .baseline:
            let songs = order.map { candidateSong(s.candidates[$0].track,index:$0) }
            guard let chosen = DeezerCarrierHandoff.candidates(for:sourceSong(s.source,index:si),rows:songs).first else { return nil }
            return order.first { candidateSong(s.candidates[$0].track,index:$0).videoId == chosen.videoId }
        case .supplied:
            return BlindadoMatcher.selectBest(for:supplied(s.source),from:order.map { (item:$0,track:supplied(s.candidates[$0].track)) }).best?.item
        case .evidence:
            return PMEvidentialPrototype.select(order.map { ($0,PMEvidentialPrototype.evaluate(s.source,s.candidates[$0].track)) })
        }
    }
    static func main() throws {
        guard CommandLine.arguments.count == 2 else { fatalError("Usage: PM01MatchingLab corpus.json") }
        let data = try Data(contentsOf:URL(fileURLWithPath:CommandLine.arguments[1]))
        let scenarios = try JSONDecoder().decode([Scenario].self,from:data)
        precondition(!scenarios.isEmpty && Set(scenarios.map(\.id)).count == scenarios.count)
        for s in scenarios {
            precondition(!s.note.isEmpty && !s.group.isEmpty && s.candidates.allSatisfy {
                ["same","different","unknown"].contains($0.truth) && !$0.note.isEmpty
            })
        }
        let pairCount = scenarios.reduce(0) { $0+$1.candidates.count }
        print("PM01_START syntheticScenarios=\(scenarios.count) syntheticPairs=\(pairCount) productionBaseline=623bbe0 probabilityCalibrated=false")
        // Warm up regex and parsers before timing. No network in this lab.
        for m in Model.allCases {
            if let s = scenarios.first, let c = s.candidates.first { _ = pair(m,source:s.source,candidate:c.track,si:0,ci:0) }
        }
        for m in Model.allCases {
            var metrics = Metrics()
            for (si,s) in scenarios.enumerated() {
                let order = Array(s.candidates.indices)
                let start = DispatchTime.now().uptimeNanoseconds
                let evaluated = order.map { pair(m,source:s.source,candidate:s.candidates[$0].track,si:si,ci:$0) }
                let selected = select(m,s,si:si,order:order)
                metrics.elapsed.append(DispatchTime.now().uptimeNanoseconds-start)
                for (ci,e) in zip(order,evaluated) {
                    metrics.pair(e,truth:s.candidates[ci].truth)
                    let score = e.score.map { String(format:"%.6f",$0) } ?? "NA"
                    print("PM01_PAIR \(m.rawValue) \(s.id) index=\(ci) truth=\(s.candidates[ci].truth) decision=\(e.verdict.rawValue) reason=\(e.reason) score=\(score)")
                }
                metrics.query(s,selected:selected)
                let reversed = select(m,s,si:si,order:Array(order.reversed()))
                if selected != reversed { metrics.orderChanged += 1 }
                let truth = selected.map { s.candidates[$0].truth } ?? "abstain"
                let reverseTruth = reversed.map { s.candidates[$0].truth } ?? "abstain"
                if truth != reverseTruth { metrics.truthChanged += 1 }
                print("PM01_QUERY \(m.rawValue) \(s.id) selected=\(selected.map { String($0) } ?? "-") truth=\(truth) reversedTruth=\(reverseTruth)")
                // Only enforce independently stated harness invariants, not a
                // manufactured requirement that a model win this small corpus.
                if m == .evidence && s.id == "dracula-structured" {
                    precondition(selected == 1 && reversed == 1,"collaboration negative control")
                }
                if m == .evidence && s.id == "ambiguous-identical" {
                    precondition(selected == nil && reversed == nil,"ambiguous identical metadata must abstain")
                }
            }
            metrics.report(m)
        }
        print("PM01_LAB_COMPLETE noNetwork=true noPlayback=true")
    }
}
