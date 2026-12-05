// Experimental pure policy. No production call sites yet.
import Foundation

struct FinalSourceAuthorization {
    typealias H = ConfirmedSourceHistory
    struct Ticket {
        let receipt: H.CandidateReceipt
        let cacheRevision: UInt64
        let requestSerial: UInt64
    }
    private(set) var pending: Ticket?
    private var rejectedURLs: Set<String> = []
    private var rejectionOverflow = false
    private var selection: Int?
    private var highestStagedRevision: UInt64 = 0
    static let rejectionCapacity = 64

    // Revisions must originate from one monotonic owner for this gate's lifetime.
    // Older events must never disturb a newer selection or pending ticket.
    mutating func begin(intent: Int) {
        guard intent >= 0, selection.map({ intent > $0 }) ?? true else { return }
        selection = intent
        rejectedURLs.removeAll(keepingCapacity: true)
        rejectionOverflow = false
        pending = nil
    }

    mutating func reject(url: String, intent: Int) {
        guard selection == intent, !url.isEmpty else { return }
        pending = nil
        if rejectedURLs.contains(url) { return }
        guard rejectedURLs.count < Self.rejectionCapacity else {
            rejectionOverflow = true
            return
        }
        rejectedURLs.insert(url)
    }

    func allowsFallback(url: String, intent: Int) -> Bool {
        selection == intent && !url.isEmpty && !rejectionOverflow && !rejectedURLs.contains(url)
    }

    mutating func stage(_ ticket: Ticket, intent: Int) {
        guard selection == intent, ticket.receipt.intent == intent,
              ticket.receipt.candidate.revision > highestStagedRevision else { return }
        highestStagedRevision = ticket.receipt.candidate.revision
        pending = nil
        guard ticket.receipt.reachable, ticket.cacheRevision > 0,
              ticket.requestSerial > 0,
              allowsFallback(url: ticket.receipt.candidate.url, intent: intent) else { return }
        pending = ticket
    }

    // Called synchronously by the final dispatch owner. A ticket is single-use,
    // including on rejection. Route transformations are not authorized here.
    mutating func consume(current: H.Candidate, cacheRevision: UInt64,
                          requestSerial: UInt64, intent: Int, currentIntent: Int,
                          finalURL: String, preferenceAllows: Bool,
                          cacheAge: Double, cacheTTL: Double,
                          now: Double, cancelled: Bool) -> Bool {
        guard selection == intent, let ticket = pending else { return false }
        pending = nil
        return ticket.cacheRevision == cacheRevision
            && ticket.requestSerial == requestSerial
            && finalURL == current.url
            && allowsFallback(url: finalURL, intent: intent)
            && preferenceAllows
            && cacheAge.isFinite && cacheTTL.isFinite
            && cacheAge >= 0 && cacheTTL > 0 && cacheAge < cacheTTL
            && ticket.receipt.authorizes(current, intent: intent,
                currentIntent: currentIntent, now: now, maxAge: 2,
                cancelled: cancelled)
    }
}
