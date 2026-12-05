import Foundation
@main struct FinalSourceAuthorizationChecks {
    static func main() {
        typealias H = ConfirmedSourceHistory
        let url = "https://example.invalid/audio"
        let entry = H.Entry(identity: "A", provider: "qobuz", quality: .cd)
        let candidate = H.Candidate(entry: entry, url: url, revision: 1)
        var n = 0
        // Independent oracle: every nonzero mutation mask must deny dispatch.
        for mask in 0..<4096 {
            for now in [9.0, 10, 11.999, 12, Double.nan, Double.infinity] {
                var gate = FinalSourceAuthorization()
                gate.begin(intent: 7)
                let receipt = H.CandidateReceipt(candidate: candidate, intent: 7, checkedAt: 10, reachable: mask & 1 == 0)
                gate.stage(.init(receipt: receipt, cacheRevision: 1, requestSerial: 3), intent: 7)
                let current = H.Candidate(entry: .init(identity: mask & 2 == 0 ? "A" : "B",
                    provider: mask & 4 == 0 ? "qobuz" : "jiosaavn", quality: mask & 8 == 0 ? .cd : .lossy),
                    url: mask & 16 == 0 ? url : "https://example.invalid/other", revision: mask & 32 == 0 ? 1 : 2)
                let actual = gate.consume(current: current, cacheRevision: mask & 64 == 0 ? 1 : 2,
                    requestSerial: mask & 128 == 0 ? 3 : 4, intent: 7,
                    currentIntent: mask & 256 == 0 ? 7 : 8,
                    finalURL: mask & 512 == 0 ? url : "file:///tmp/audio",
                    preferenceAllows: mask & 1024 == 0, cacheAge: 0, cacheTTL: 240,
                    now: now, cancelled: mask & 2048 != 0)
                precondition(actual == (mask == 0 && (now == 10 || now == 11.999)))
                n += 1
                precondition(!gate.consume(current: candidate, cacheRevision: 1, requestSerial: 3,
                    intent: 7, currentIntent: 7, finalURL: url, preferenceAllows: true,
                    cacheAge: 0, cacheTTL: 240, now: 10, cancelled: false))
                n += 1
            }
        }
        let ticket = FinalSourceAuthorization.Ticket(receipt: .init(candidate: candidate, intent: 7, checkedAt: 10, reachable: true), cacheRevision: 1, requestSerial: 3)
        for age in [-1.0,0,239,240,241,.nan,.infinity] {
            for ttl in [-1.0,0,240,.nan,.infinity] {
                var gate = FinalSourceAuthorization()
                gate.begin(intent: 7)
                gate.stage(ticket, intent: 7)
                precondition(gate.consume(current: candidate, cacheRevision: 1, requestSerial: 3,
                    intent: 7, currentIntent: 7, finalURL: url, preferenceAllows: true,
                    cacheAge: age, cacheTTL: ttl, now: 10, cancelled: false) == (ttl == 240 && (age == 0 || age == 239)))
                n += 1
            }
        }
        var gate = FinalSourceAuthorization()
        gate.begin(intent: 7)
        gate.stage(ticket, intent: 7)
        gate.reject(url: url, intent: 7)
        precondition(gate.pending == nil); n += 1
        precondition(!gate.allowsFallback(url: url, intent: 7)); n += 1
        precondition(gate.allowsFallback(url: "https://example.invalid/fresh", intent: 7)); n += 1
        gate.begin(intent: 7)
        precondition(!gate.allowsFallback(url: url, intent: 7)); n += 1
        gate.stage(ticket, intent: 7)
        precondition(gate.pending == nil); n += 1
        gate.begin(intent: 8)
        precondition(gate.allowsFallback(url: url, intent: 8)); n += 1
        gate.stage(ticket, intent: 8)
        precondition(gate.pending == nil); n += 1
        print("FINAL_SOURCE_AUTHORIZATION_PASS cases=\(n)")
    }
}
