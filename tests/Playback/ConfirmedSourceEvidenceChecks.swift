@main
struct ConfirmedSourceEvidenceChecks {
    static func main() {
        var cases = 0
        let samples: [(Double, Double, Bool)] = [
            (0, 0.125, true), (1, 1.25, true), (0, 0.0625, false),
            (1, 1, false), (2, 1, false), (-1, 1, false),
            (.nan, 1, false), (0, .infinity, false), (0, .nan, false),
            (.infinity, .infinity, false)
        ]
        for mask in 0..<256 {
            func bit(_ n: Int) -> Bool { mask & (1 << n) != 0 }
            for (previous, current, progress) in samples {
                let actual = ConfirmedSourceEvidence.accepts(
                    selectionMatches: bit(0), backendMatches: bit(1),
                    identityMatches: bit(2), sourceMatches: bit(3),
                    playing: bit(4), aligned: bit(5), pendingSeek: bit(6),
                    cancelled: bit(7), previous: previous, current: current)
                precondition(actual == (mask == 63 && progress))
                cases += 1
            }
        }
        print("CONFIRMED_SOURCE_EVIDENCE_PASS cases=\(cases)")
    }
}
