import Foundation

// Offline experiment only. A1 is an independent approximation of the public
// Monochrome playlist-import heuristic, not its backend or a playback policy.
// B0 = first candidate accepted by the real D3.2 validator (order baseline).
// A2 = strict D3.2 acceptance followed by evidence-based ranking/abstention.
enum AdaptiveExperiment {
    enum Model: String, CaseIterable { case B0, A1, A2 }

    static func compact(_ value: String) -> String {
        String(value.lowercased().filter { $0.isLetter || $0.isNumber })
    }
    static func words(_ value: String) -> Set<String> {
        Set(value.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init))
    }
    static func similarity(_ a: String, _ b: String) -> Double {
        let x = compact(a), y = compact(b)
        guard !x.isEmpty, !y.isEmpty else { return 0 }
        if x == y { return 1 }
        if x.contains(y) || y.contains(x) { return 0.85 }
        let lhs = words(a), rhs = words(b)
        guard !lhs.isEmpty, !rhs.isEmpty else { return 0 }
        return Double(lhs.intersection(rhs).count) / Double(max(lhs.count, rhs.count))
    }
    static func looseCode(_ code: String?) -> String {
        guard let code else { return "" }
        return String(code.uppercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) })
    }
    static func score(_ w: CatalogueRecordingRequest, _ c: CatalogueCarrierCandidate) -> (total: Double, title: Double, artist: Double, album: Double) {
        let title = similarity(w.title, c.title)
        let artist = w.performers.flatMap { a in c.performers.map { similarity(a, $0) } }.max() ?? 0
        let album = similarity(w.album ?? "", c.album ?? "")
        return (0.5 * title + 0.4 * artist + 0.1 * album, title, artist, album)
    }
    static func choose(_ model: Model, _ w: CatalogueRecordingRequest, _ candidates: [CatalogueCarrierCandidate]) -> String? {
        switch model {
        case .B0:
            return candidates.first {
                if case .success = CatalogueCarrierMatching.evaluate(w, $0) { return true }
                return false
            }?.playbackID
        case .A1:
            let code = looseCode(w.isrc)
            if !code.isEmpty, let exact = candidates.first(where: { looseCode($0.isrc) == code }) { return exact.playbackID }
            var best: (String, Double)?
            for c in candidates {
                let s = score(w,c)
                guard s.title >= 0.5, s.artist >= 0.5, s.total >= 0.55 else { continue }
                if best == nil || s.total > best!.1 { best = (c.playbackID,s.total) }
            }
            return best?.0
        case .A2:
            // Ranking cannot turn any D3.2 rejection into an acceptance.
            // Prefer corroborated ISRC, release, timing, primary and textual
            // similarity; equal strongest evidence on distinct IDs abstains.
            var bestID: String?
            var bestRank: [Int]?
            var tied = false
            for c in candidates {
                guard case .success(let proof) = CatalogueCarrierMatching.evaluate(w,c) else { continue }
                let release = TextMatch.normalize(w.album ?? "")
                let sameRelease = !release.isEmpty && release == TextMatch.normalize(c.album ?? "")
                let timing: Int
                if let a = w.durationSeconds, let b = c.durationSeconds, a > 0, b > 0 {
                    timing = max(0, 100 - min(abs(a-b),100))
                } else { timing = 0 }
                let rank = [proof.exactISRC ? 1 : 0, sameRelease ? 1 : 0, timing,
                            proof.matchedPrimary ? 1 : 0, Int((score(w,c).total * 1000).rounded())]
                if bestRank == nil || bestRank!.lexicographicallyPrecedes(rank) {
                    bestRank = rank
                    bestID = c.playbackID
                    tied = false
                } else if rank == bestRank!, c.playbackID != bestID {
                    tied = true
                }
            }
            return tied ? nil : bestID
        }
    }
}
struct Scenario {
    let name: String
    let wanted: CatalogueRecordingRequest
    let candidates: [CatalogueCarrierCandidate]
    let correct: Set<String>
    let expected: [String?]
}
func wanted(title: String = "GANG GANG", performers: [String] = ["JACKBOYS","Sheck Wes"], album: String? = "JACKBOYS", duration: Int? = 240, isrc: String? = "USSM12503074", explicit: Bool? = true) -> CatalogueRecordingRequest {
    .init(catalogueID: "deezer:track:9", title: title, performers: performers, album: album, durationSeconds: duration, isrc: isrc, explicit: explicit)
}
func candidate(_ id: String, title: String = "GANG GANG", performers: [String] = ["JACKBOYS"], album: String? = "JACKBOYS", duration: Int? = 240, isrc: String? = nil, explicit: Bool? = true, kind: CatalogueCarrierKind = .studioAudio) -> CatalogueCarrierCandidate {
    .init(playbackID: id, title: title, performers: performers, album: album, durationSeconds: duration, isrc: isrc, explicit: explicit, kind: kind)
}
struct Counts {
    var correct = 0
    var wrong = 0
    var missed = 0
    var safeAbstain = 0
    mutating func record(_ choice: String?, truth: Set<String>) {
        if let choice {
            if truth.contains(choice) { correct += 1 } else { wrong += 1 }
        } else if truth.isEmpty { safeAbstain += 1 } else { missed += 1 }
    }
}
@main struct AdaptiveMatchingLab {
    static func main() {
        let a = "AAAAAAAAAAA", b = "BBBBBBBBBBB", c = "CCCCCCCCCCC"
        let exact = candidate(b,isrc:"USSM12503074")
        // Labels are synthetic ground truth, not measured provider accuracy.
        let cases: [Scenario] = [
            .init(name:"exact",wanted:wanted(),candidates:[exact],correct:[b],expected:[b,b,b]),
            .init(name:"later exact ISRC",wanted:wanted(),candidates:[candidate(a),exact],correct:[b],expected:[a,b,b]),
            .init(name:"wrong artist with same ISRC",wanted:wanted(),candidates:[candidate(a,performers:["Other"],isrc:"USSM12503074"),exact],correct:[b],expected:[b,a,b]),
            .init(name:"live versus studio",wanted:wanted(),candidates:[candidate(a,title:"GANG GANG (Live)",isrc:"USSM12503074")],correct:[],expected:[nil,a,nil]),
            .init(name:"clean versus explicit",wanted:wanted(),candidates:[candidate(a,isrc:"USSM12503074",explicit:false)],correct:[],expected:[nil,a,nil]),
            .init(name:"collaboration",wanted:wanted(),candidates:[candidate(a,performers:["Sheck Wes - Topic"])],correct:[a],expected:[a,a,a]),
            .init(name:"atomic band",wanted:wanted(performers:["Earth, Wind & Fire"]),candidates:[candidate(a,performers:["Earth"],isrc:"USSM12503074")],correct:[],expected:[nil,a,nil]),
            .init(name:"long duration",wanted:wanted(),candidates:[candidate(a,duration:300)],correct:[],expected:[nil,a,nil]),
            .init(name:"video instead of studio",wanted:wanted(),candidates:[candidate(a,kind:.video)],correct:[],expected:[nil,a,nil]),
            .init(name:"exact release beats missing release",wanted:wanted(),candidates:[candidate(a,album:nil),candidate(b)],correct:[b],expected:[a,b,b]),
            .init(name:"closer duration wins",wanted:wanted(),candidates:[candidate(a,duration:248),candidate(b,duration:240)],correct:[b],expected:[a,a,b]),
            .init(name:"indistinguishable candidates",wanted:wanted(),candidates:[candidate(a),candidate(b)],correct:[],expected:[a,a,nil]),
            .init(name:"one candidate with conflicting ISRC",wanted:wanted(),candidates:[candidate(a,isrc:"USSM12503075")],correct:[],expected:[nil,a,nil]),
            .init(name:"empty retrieval",wanted:wanted(),candidates:[],correct:[],expected:[nil,nil,nil]),
            .init(name:"promotional title",wanted:wanted(title:"Say It Ain't So",performers:["Weezer"],album:"Weezer",duration:258,isrc:nil),candidates:[candidate(c,title:"Say It Ain't So (Official Audio)",performers:["Weezer"],album:"Weezer",duration:258)],correct:[c],expected:[c,c,c])
        ]
        run(cases, label: "D3.2B")
        // D3.2C deliberately exposes limitations instead of tuning A2 to pass
        // only favorable examples. Correct labels remain independent of the
        // decision; a PASS means expected behavior, not perfect accuracy.
        let adversarial: [Scenario] = [
            .init(name:"two legitimate carriers tie",wanted:wanted(),candidates:[candidate(a),candidate(b)],correct:[a,b],expected:[a,a,nil]),
            .init(name:"duplicate rows for one carrier are not ambiguity",wanted:wanted(),candidates:[exact,exact],correct:[b],expected:[b,b,b]),
            .init(name:"legitimate secondary credit missing release",wanted:wanted(),candidates:[candidate(a,performers:["Sheck Wes"],album:nil)],correct:[a],expected:[nil,a,nil]),
            .init(name:"legitimate artist spelling difference with exact ISRC",wanted:wanted(performers:["Weezer"]),candidates:[candidate(a,performers:["Wezer"],isrc:"USSM12503074")],correct:[a],expected:[nil,a,nil]),
            .init(name:"wrong release even with matching ISRC",wanted:wanted(),candidates:[candidate(a,album:"Other Album",isrc:"USSM12503074")],correct:[],expected:[nil,a,nil]),
            .init(name:"legitimate declared addon audio",wanted:wanted(),candidates:[candidate("addon:track:9",kind:.declaredAudio)],correct:["addon:track:9"],expected:["addon:track:9","addon:track:9","addon:track:9"]),
            .init(name:"single deceptive carrier indistinguishable by metadata",wanted:wanted(),candidates:[exact],correct:[],expected:[b,b,b]),
            .init(name:"deceptive exact code outranks legitimate missing code",wanted:wanted(),candidates:[candidate(a),exact],correct:[a],expected:[a,b,b])
        ]
        run(adversarial, label: "D3.2C")
    }

    static func run(_ cases: [Scenario], label: String) {
        var totals = Array(repeating: Counts(), count: AdaptiveExperiment.Model.allCases.count)
        var nanos = Array(repeating: Double(0), count: totals.count)
        let clock = ContinuousClock()
        for scenario in cases {
            for (i, model) in AdaptiveExperiment.Model.allCases.enumerated() {
                let start = clock.now
                let result = AdaptiveExperiment.choose(model,scenario.wanted,scenario.candidates)
                let elapsed = start.duration(to:clock.now).components
                nanos[i] += Double(elapsed.seconds)*1e9 + Double(elapsed.attoseconds)/1e9
                guard result == scenario.expected[i] else {
                    print("\(label) FAIL \(scenario.name) \(model.rawValue) got=\(result ?? "nil") expected=\(scenario.expected[i] ?? "nil")")
                    exit(1)
                }
                totals[i].record(result,truth:scenario.correct)
                if model == .A2, let result {
                    guard scenario.candidates.contains(where: { candidate in
                        guard candidate.playbackID == result else { return false }
                        if case .success = CatalogueCarrierMatching.evaluate(scenario.wanted,candidate) { return true }
                        return false
                    }) else { print("\(label) FAIL strict gate"); exit(1) }
                }
                // The hybrid must be independent of candidate order.
                if model == .A2 {
                    let reversed = AdaptiveExperiment.choose(model,scenario.wanted,Array(scenario.candidates.reversed()))
                    guard reversed == result else { print("\(label) FAIL order dependence"); exit(1) }
                }
            }
            print("PASS \(scenario.name)")
        }
        for (i,model) in AdaptiveExperiment.Model.allCases.enumerated() {
            let s = totals[i]
            print("ADAPTIVE_METRICS cohort=\(label) model=\(model.rawValue) correct=\(s.correct) wrong=\(s.wrong) missed=\(s.missed) safeAbstain=\(s.safeAbstain) localMeanUs=\(nanos[i]/Double(cases.count)/1000) networkRequests=0")
        }
        print("\(label) PASS: \(cases.count)/\(cases.count) scenarios")
    }
}
