import Foundation

@main
struct AddonRateLimitChecks {
    static func main() async {
        let health = AddonHealth()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        await health.recordRateLimit("A", retryAfter: "30", now: now)
        let active = await health.isRateLimited("A", now: now.addingTimeInterval(29))
        let isolated = await health.isRateLimited("B", now: now)
        precondition(active && !isolated)
        await health.recordSuccess("A", latency: 1)
        await health.recordRateLimit("A", retryAfter: "1", now: now.addingTimeInterval(2))
        let retained = await health.isRateLimited("A", now: now.addingTimeInterval(29))
        let expired = await health.isRateLimited("A", now: now.addingTimeInterval(30))
        precondition(retained && !expired)
        await health.recordRateLimit("B", retryAfter: nil, now: now)
        let defaultActive = await health.isRateLimited("B", now: now.addingTimeInterval(19))
        let defaultExpired = await health.isRateLimited("B", now: now.addingTimeInterval(20))
        precondition(defaultActive && !defaultExpired)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        await health.recordRateLimit("C", retryAfter: formatter.string(from: now.addingTimeInterval(60)), now: now)
        let dateActive = await health.isRateLimited("C", now: now.addingTimeInterval(59))
        let dateExpired = await health.isRateLimited("C", now: now.addingTimeInterval(60))
        precondition(dateActive && !dateExpired)
        await health.recordRateLimit("D", retryAfter: "invalid", now: now)
        let invalidActive = await health.isRateLimited("D", now: now.addingTimeInterval(19))
        let invalidExpired = await health.isRateLimited("D", now: now.addingTimeInterval(20))
        precondition(invalidActive && !invalidExpired)
        print("ADDON_RATE_LIMIT_PASS isolation, expiry, late success, delta, HTTP date, invalid header")
    }
}
