import Foundation

// Explicit suspension handshake, no sleeps or probabilistic ordering.
actor TestBarrier {
    private var opened = false
    private var waiter: CheckedContinuation<Void, Never>?
    func wait() async {
        if opened { return }
        await withCheckedContinuation { waiter = $0 }
    }
    func open() {
        opened = true
        waiter?.resume()
        waiter = nil
    }
}
@main struct FinalSourceDispatchOwnerChecks {
    static let url = "https://example.invalid/audio"
    static func issue(_ owner: FinalSourceDispatchOwner, _ generation: Int = 7) async -> FinalSourceDispatchOwner.Handle {
        guard let h = await owner.issue(identity: "A", provider: "qobuz", quality: "qobuz-cd", url: url, generation: generation) else { fatalError("issue") }
        return h
    }
    static func check(_ value: Bool) { precondition(value) }
    static func main() async {
        var n = 0
        for mode in 0..<4 {
            for action in 0..<4 {
                for i in 0..<32 {
                    let owner = FinalSourceDispatchOwner()
                    await owner.begin(7)
                    await owner.replaceCache()
                    let a = await issue(owner)
                    let ready = TestBarrier()
                    let release = TestBarrier()
                    let stale = Task {
                        await ready.open()
                        await release.wait()
                        switch action {
                        case 0: return await owner.complete(a, reachable: i % 2 == 0, checkedAt: 10)
                        case 1: return await owner.dispatch(a, url: url, now: 10)
                        case 2: await owner.cancel(a); return false
                        default: return await owner.complete(a, reachable: false, checkedAt: 10)
                        }
                    }
                    await ready.wait()
                    if mode == 1 || mode == 3 { await owner.replaceCache() }
                    if mode == 2 || mode == 3 { await owner.begin(8) }
                    let b = await issue(owner, mode >= 2 ? 8 : 7)
                    check(await owner.complete(b, reachable: true, checkedAt: 10)); n += 1
                    await release.open()
                    check(await stale.value == false); n += 1
                    check(await owner.dispatch(b, url: url, now: 10)); n += 1
                    check(await owner.dispatch(b, url: url, now: 10) == false); n += 1
                }
            }
        }
        let owner = FinalSourceDispatchOwner()
        let other = FinalSourceDispatchOwner()
        for o in [owner, other] { await o.begin(7); await o.replaceCache() }
        let a = await issue(owner)
        let b = await issue(other)
        check(await owner.complete(b, reachable: true, checkedAt: 10) == false); n += 1
        check(await owner.dispatch(a, url: url, now: 10) == false); n += 1
        check(await owner.complete(a, reachable: true, checkedAt: 10)); n += 1
        check(await owner.complete(a, reachable: false, checkedAt: 10) == false); n += 1
        check(await owner.dispatch(b, url: url, now: 10) == false); n += 1
        check(await owner.dispatch(a, url: url, now: 10)); n += 1
        check(await other.complete(b, reachable: true, checkedAt: 10)); n += 1
        check(await other.dispatch(b, url: url, now: 10)); n += 1
        print("FINAL_SOURCE_ACTOR_OWNER_PASS cases=\(n)")
    }
}
