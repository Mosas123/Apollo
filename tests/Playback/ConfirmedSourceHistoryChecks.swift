@main
struct ConfirmedSourceHistoryChecks {
    static func main() {
        typealias H = ConfirmedSourceHistory
        var count = 0
        let ages: [Double] = [-1, 0, 89, 239, 240, 241, .nan, .infinity]
        for old in H.Quality.allCases {
            for new in H.Quality.allCases {
                for mask in 0..<16 {
                    for age in ages {
                        var h = H(capacity: 2)
                        h.record(.init(identity: "A", provider: "P", quality: old), confirmed: mask & 1 == 0)
                        let sameID = mask & 2 == 0
                        let sameProvider = mask & 4 == 0
                        let allowed = mask & 8 == 0
                        let accepted: Bool
                        switch (old, new) {
                        case (.lossy,.lossy),(.lossy,.cd),(.lossy,.hiRes),(.cd,.cd),(.cd,.hiRes),(.hiRes,.hiRes),(.atmos,.atmos): accepted = true
                        default: accepted = false
                        }
                        for verified in [false,true] {
                            let expected: H.Decision = mask != 0 || !accepted ? .reject : (!age.isFinite || age < 0 || age >= 240 ? .resolveFresh : (verified ? .reuseCandidate : .verifyURL))
                            precondition(h.decision(identity: sameID ? "A":"B", provider: sameProvider ? "P":"Q", quality: new, preferenceAllows: allowed, age: age, ttl: 240, verified: verified) == expected)
                            count += 1
                        }
                    }
                }
            }
        }
        var h = H(capacity: 2)
        for id in ["A","B","A","C"] { h.record(.init(identity:id,provider:"P",quality:.hiRes),confirmed:true) }
        precondition(h.entries.map { $0.identity } == ["A","C"]); count += 1
        h.record(.init(identity:"D",provider:"P",quality:.cd),confirmed:false)
        precondition(h.entries.map { $0.identity } == ["A","C"]); count += 1
        for ttl in [0.0,-1,.nan,.infinity] {
            precondition(h.decision(identity:"A",provider:"P",quality:.hiRes,preferenceAllows:true,age:0,ttl:ttl,verified:true) == .resolveFresh); count += 1
        }
        print("CONFIRMED_SOURCE_HISTORY_PASS cases=\(count)")
    }
}
