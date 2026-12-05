import Foundation
@main struct FinalSourceLifecycleChecks {
    typealias H = ConfirmedSourceHistory
    typealias G = FinalSourceAuthorization
    static func ticket(_ revision: UInt64, _ intent: Int = 7, _ url: String = "https://example.invalid/a", reachable: Bool = true) -> G.Ticket {
        .init(receipt: .init(candidate: .init(entry: .init(identity: "A", provider: "qobuz", quality: .cd), url: url, revision: revision), intent: intent, checkedAt: 10, reachable: reachable), cacheRevision: 1, requestSerial: 3)
    }
    static func consume(_ g: inout G, _ t: G.Ticket, cancelled: Bool = false) -> Bool {
        g.consume(current: t.receipt.candidate, cacheRevision: 1, requestSerial: 3,
            intent: t.receipt.intent, currentIntent: t.receipt.intent,
            finalURL: t.receipt.candidate.url, preferenceAllows: true,
            cacheAge: 0, cacheTTL: 240, now: 10, cancelled: cancelled)
    }
    static func main() {
        var n = 0
        for revision in UInt64(1)...64 {
            for cancelled in [false, true] {
                var g = G()
                g.begin(intent: 7)
                let a = ticket(revision)
                g.stage(a, intent: 7)
                precondition(consume(&g, a, cancelled: cancelled) == !cancelled); n += 1
                g.stage(a, intent: 7)
                precondition(g.pending == nil); n += 1
                for old in UInt64(0)...revision {
                    g.stage(ticket(old), intent: 7)
                    precondition(g.pending == nil); n += 1
                }
                let b = ticket(revision + 1)
                g.stage(b, intent: 7)
                for stale in [-1, 0, 6, 7] {
                    g.begin(intent: stale)
                    precondition(g.pending?.receipt.candidate == b.receipt.candidate); n += 1
                }
                g.stage(a, intent: 7)
                precondition(g.pending?.receipt.candidate == b.receipt.candidate); n += 1
                g.reject(url: a.receipt.candidate.url, intent: 6)
                precondition(g.pending?.receipt.candidate == b.receipt.candidate); n += 1
                precondition(consume(&g, b)); n += 1
                g.begin(intent: 8)
                g.stage(ticket(revision + 1, 8), intent: 8)
                precondition(g.pending == nil); n += 1
                let c = ticket(revision + 2, 8)
                g.stage(c, intent: 8)
                g.begin(intent: 7)
                precondition(consume(&g, c)); n += 1
            }
        }
        var g = G()
        g.begin(intent: 7)
        let urls = (0..<64).map { "https://example.invalid/\($0)" }
        for (i, url) in urls.enumerated() {
            g.reject(url: url, intent: 7)
            for (j, other) in urls.enumerated() {
                precondition(g.allowsFallback(url: other, intent: 7) == (j > i)); n += 1
            }
        }
        g.reject(url: urls[0], intent: 7)
        precondition(g.allowsFallback(url: "https://example.invalid/new", intent: 7)); n += 1
        g.reject(url: "https://example.invalid/overflow", intent: 7)
        precondition(!g.allowsFallback(url: "https://example.invalid/new", intent: 7)); n += 1
        g.begin(intent: 7)
        precondition(!g.allowsFallback(url: "https://example.invalid/new", intent: 7)); n += 1
        g.begin(intent: 8)
        for url in urls {
            precondition(g.allowsFallback(url: url, intent: 8)); n += 1
        }
        let bad = ticket(1, 8, reachable: false)
        g.stage(bad, intent: 8)
        precondition(g.pending == nil); n += 1
        g.stage(ticket(1, 8), intent: 8)
        precondition(g.pending == nil); n += 1
        let good = ticket(2, 8)
        g.stage(good, intent: 8)
        precondition(consume(&g, good)); n += 1
        print("FINAL_SOURCE_LIFECYCLE_PASS cases=\(n)")
    }
}
