@main
struct ConfirmedSourceSamplerChecks {
    static func main() {
        var cases = 0
        for mask in 0..<16 {
            var s = ConfirmedSourceSampler()
            precondition(!s.observe(eligible: true, seekEpoch: 0, commandEpoch: 0, position: 1))
            let eligible = mask & 1 == 0
            let seek: UInt64 = mask & 2 == 0 ? 0 : 1
            let command: UInt64 = mask & 4 == 0 ? 0 : 1
            let pos = mask & 8 == 0 ? 1.25 : 0.5
            precondition(s.observe(eligible: eligible, seekEpoch: seek, commandEpoch: command, position: pos) == (mask == 0))
            cases += 2
        }
        var s = ConfirmedSourceSampler()
        for (p, expected) in [(0.0,false),(0.0625,false),(0.125,true),(0.5,false)] {
            precondition(s.observe(eligible: true, seekEpoch: 0, commandEpoch: 0, position: p) == expected)
            cases += 1
        }
        print("CONFIRMED_SOURCE_SAMPLER_PASS cases=\(cases)")
    }
}
