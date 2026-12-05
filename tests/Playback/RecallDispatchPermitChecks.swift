import Foundation
import Dispatch

@main struct RecallDispatchPermitChecks {
    typealias H = ConfirmedSourceHistory
    static let url = "https://example.invalid/audio"
    static func entry(_ identity: String = "track", _ provider: String = "qobuz",
                      _ quality: H.Quality = .cd) -> H.Entry {
        .init(identity: identity, provider: provider, quality: quality)
    }
    static func permit(reachable: Bool = true, deadline: Double = 100) -> RecallDispatchPermit {
        .init(receipt: .init(candidate: .init(entry: entry(), url: url, revision: 1),
                             intent: 7, checkedAt: 10, reachable: reachable), deadline: deadline)
    }
    final class Tally: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        func add(_ value: Bool) { lock.lock(); defer { lock.unlock() }; if value { count += 1 } }
        func value() -> Int { lock.lock(); defer { lock.unlock() }; return count }
    }
    static func main() async {
        var n = 0
        let times: [Double] = [9, 10, 10.999, 11, 11.999, 12, .nan, .infinity]
        let deadlines: [Double] = [10, 11, 12, 100, .nan, .infinity]
        for mask in 0..<256 {
            for now in times {
                for deadline in deadlines {
                    let p = permit(reachable: mask & 1 == 0, deadline: deadline)
                    if mask & 2 != 0 { p.revoke() }
                    let e: H.Entry? = mask & 4 != 0 ? nil : entry(
                        mask & 8 == 0 ? "track" : "other",
                        mask & 16 == 0 ? "qobuz" : "jiosaavn",
                        mask & 32 == 0 ? .cd : .hiRes)
                    let actual = p.consume(url: mask & 64 == 0 ? url : url + "?changed",
                        entry: e, generation: mask & 128 == 0 ? 7 : 8, now: now, cancelled: false)
                    let expected = mask == 0 && [10, 10.999, 11, 11.999].contains(now)
                        && [10, 11, 12, 100].contains(deadline) && now < deadline
                    precondition(actual == expected, "matrix mask=\(mask) now=\(now) deadline=\(deadline)")
                    n += 1
                    precondition(!p.consume(url: url, entry: entry(), generation: 7, now: 10, cancelled: false))
                    n += 1
                }
            }
        }
        for _ in 0..<128 {
            let p = permit()
            let tally = Tally()
            DispatchQueue.concurrentPerform(iterations: 32) { _ in
                tally.add(p.consume(url: url, entry: entry(), generation: 7, now: 10, cancelled: false))
            }
            precondition(tally.value() == 1); n += 1
            let revoked = permit()
            revoked.revoke()
            let denied = Tally()
            DispatchQueue.concurrentPerform(iterations: 32) { _ in
                denied.add(revoked.consume(url: url, entry: entry(), generation: 7, now: 10, cancelled: false))
            }
            precondition(denied.value() == 0); n += 1
            let race = permit()
            let winners = Tally()
            DispatchQueue.concurrentPerform(iterations: 32) { index in
                if index == 0 { race.revoke() }
                else { winners.add(race.consume(url: url, entry: entry(), generation: 7, now: 10, cancelled: false)) }
            }
            precondition(winners.value() <= 1); n += 1
            precondition(!race.consume(url: url, entry: entry(), generation: 7, now: 10, cancelled: false)); n += 1
        }
        let cancelled = permit()
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return cancelled.consume(url: url, entry: entry(), generation: 7, now: 10, cancelled: Task.isCancelled)
        }
        let result = await task.value
        precondition(!result); n += 1
        precondition(!cancelled.consume(url: url, entry: entry(), generation: 7, now: 10, cancelled: false)); n += 1
        print("RECALL_DISPATCH_PERMIT_PASS cases=\(n)")
    }
}
