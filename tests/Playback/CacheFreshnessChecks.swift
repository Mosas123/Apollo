import Foundation

@main
struct CacheFreshnessChecks {
    static func main() {
        var checks = 0
        for ttl: TimeInterval in [1, 90, 240, 600, 3600] {
            let cases: [(TimeInterval, Bool)] = [
                (-1, false), (0, true), (ttl / 2, true),
                (ttl.nextDown, true), (ttl, false), (ttl.nextUp, false),
                (.infinity, false), (-.infinity, false), (.nan, false)
            ]
            for (age, expected) in cases {
                precondition(PlaybackCachePolicy.isFresh(age: age, ttl: ttl) == expected)
                checks += 1
            }
        }
        for ttl: TimeInterval in [-1, 0, .infinity, -.infinity, .nan] {
            for age: TimeInterval in [0, 1, 240] {
                precondition(!PlaybackCachePolicy.isFresh(age: age, ttl: ttl))
                checks += 1
            }
        }
        print("CACHE_FRESHNESS_PASS checks=\(checks)")
    }
}
