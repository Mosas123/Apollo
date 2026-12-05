// Pure experimental policy; no URLs or provider credentials retained.
struct ConfirmedSourceHistory {
    enum Quality: CaseIterable { case unknown, lossy, cd, hiRes, atmos
        static func declared(_ raw: String) -> Self {
            switch raw.lowercased() {
            case "qobuz-cd", "addon-cd": return .cd
            case "qobuz-hi-res", "addon-hi-res": return .hiRes
            case "addon-atmos": return .atmos
            case "jiosaavn-320", "addon-aac-320": return .lossy
            default: return .unknown
            }
        }
        func preserves(_ previous: Self) -> Bool {
            switch previous {
            case .unknown: return false
            case .lossy: return self == .lossy || self == .cd || self == .hiRes
            case .cd: return self == .cd || self == .hiRes
            case .hiRes: return self == .hiRes
            case .atmos: return self == .atmos
            }
        }
    }
    struct Entry: Equatable {
        let identity: String
        let provider: String
        let quality: Quality
    }
    static func dispatchEntry(intent: Int?, currentGeneration: Int, identity: String?,
                              provider: String?, rawQuality: String?) -> Entry? {
        guard intent == currentGeneration, let identity, !identity.isEmpty,
              let provider, !provider.isEmpty, let rawQuality else { return nil }
        let quality = Quality.declared(rawQuality)
        guard quality != .unknown else { return nil }
        return .init(identity: identity, provider: provider, quality: quality)
    }
    // Ephemeral verification receipt, never stored in history.
    struct Verification {
        let url: String
        let intent: Int
        let identity: String
        let checkedAt: Double
        let succeeded: Bool
        func matches(url: String, intent: Int, identity: String, now: Double, maxAge: Double) -> Bool {
            guard succeeded, !url.isEmpty, !identity.isEmpty,
                  self.url == url, self.intent == intent, self.identity == identity,
                  checkedAt.isFinite, now.isFinite, maxAge.isFinite,
                  checkedAt >= 0, now >= checkedAt, maxAge > 0 else { return false }
            return now - checkedAt < maxAge
        }
    }
    func boundDecision(identity: String, provider: String, quality: Quality,
                       preferenceAllows: Bool, age: Double, ttl: Double,
                       url: String, intent: Int, currentIntent: Int,
                       now: Double, verificationMaxAge: Double, verification: Verification?) -> Decision {
        guard intent == currentIntent, !url.isEmpty else { return .reject }
        return decision(identity: identity, provider: provider, quality: quality,
                        preferenceAllows: preferenceAllows, age: age, ttl: ttl,
                        verified: verification?.matches(url: url, intent: intent, identity: identity,
                            now: now, maxAge: verificationMaxAge) == true)
    }
    // A reachability probe is not proof of recording identity. Bind its receipt
    // to the exact resolver candidate and recheck ownership after suspension.
    struct Candidate: Equatable {
        let entry: Entry
        let url: String
        let revision: UInt64
    }
    struct CandidateReceipt {
        let candidate: Candidate
        let intent: Int
        let checkedAt: Double
        let reachable: Bool

        func authorizes(_ current: Candidate, intent: Int, currentIntent: Int,
                        now: Double, maxAge: Double, cancelled: Bool) -> Bool {
            guard !cancelled, reachable, self.intent == intent,
                  intent == currentIntent, candidate == current,
                  !current.entry.identity.isEmpty, !current.entry.provider.isEmpty,
                  current.entry.quality != .unknown, !current.url.isEmpty,
                  checkedAt.isFinite, now.isFinite, maxAge.isFinite,
                  checkedAt >= 0, now >= checkedAt, maxAge > 0 else { return false }
            return now - checkedAt < maxAge
        }
    }
    func candidateDecision(_ candidate: Candidate, preferenceAllows: Bool,
                           age: Double, ttl: Double, intent: Int, currentIntent: Int,
                           now: Double, maxAge: Double, cancelled: Bool,
                           receipt: CandidateReceipt?) -> Decision {
        guard !cancelled, intent == currentIntent, !candidate.url.isEmpty else { return .reject }
        return decision(identity: candidate.entry.identity, provider: candidate.entry.provider,
                        quality: candidate.entry.quality, preferenceAllows: preferenceAllows,
                        age: age, ttl: ttl,
                        verified: receipt?.authorizes(candidate, intent: intent,
                            currentIntent: currentIntent, now: now, maxAge: maxAge,
                            cancelled: cancelled) == true)
    }
    enum Decision: Equatable { case reject, resolveFresh, verifyURL, reuseCandidate }
    private(set) var entries: [Entry] = []
    let capacity: Int
    mutating func record(_ entry: Entry, confirmed: Bool) {
        guard confirmed, capacity > 0, !entry.identity.isEmpty, !entry.provider.isEmpty,
              entry.quality != .unknown else { return }
        entries.removeAll { $0.identity == entry.identity }
        entries.append(entry)
        if entries.count > capacity { entries.removeFirst(entries.count - capacity) }
    }
    func decision(identity: String, provider: String, quality: Quality,
                  preferenceAllows: Bool, age: Double, ttl: Double, verified: Bool) -> Decision {
        guard let entry = entries.first(where: { $0.identity == identity }),
              entry.provider == provider, quality.preserves(entry.quality), preferenceAllows else { return .reject }
        guard age.isFinite, ttl.isFinite, age >= 0, ttl > 0, age < ttl else { return .resolveFresh }
        return verified ? .reuseCandidate : .verifyURL
    }
}

import Foundation

// One outstanding candidate per playback actor. Receipts cannot survive
// replacement, even if a resolver returns the same URL again.
struct SourceCandidateOwner {
    private(set) var current: ConfirmedSourceHistory.Candidate?
    private var revision: UInt64 = 0

    mutating func issue(entry: ConfirmedSourceHistory.Entry, url: String) -> ConfirmedSourceHistory.Candidate? {
        current = nil
        guard revision < UInt64.max, !entry.identity.isEmpty, !entry.provider.isEmpty,
              entry.quality != .unknown, StrictSourceProbe.validURL(url) != nil else { return nil }
        revision += 1
        let candidate = ConfirmedSourceHistory.Candidate(entry: entry, url: url, revision: revision)
        current = candidate
        return candidate
    }

    mutating func invalidate() { current = nil }

    func receipt(for candidate: ConfirmedSourceHistory.Candidate, intent: Int,
                 currentIntent: Int, checkedAt: Double, reachable: Bool,
                 cancelled: Bool) -> ConfirmedSourceHistory.CandidateReceipt? {
        guard !cancelled, intent == currentIntent, current == candidate,
              reachable, checkedAt.isFinite, checkedAt >= 0 else { return nil }
        return .init(candidate: candidate, intent: intent, checkedAt: checkedAt, reachable: true)
    }
}

// Strict recall probe only. Legacy resolver behavior is deliberately unchanged.
enum StrictSourceProbe {
    static func validURL(_ raw: String) -> URL? {
        guard let url = URL(string: raw), let host = url.host, !host.isEmpty,
              url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
              url.port == nil || url.port == 443 else { return nil }
        return url
    }

    static func accepts(status: Int, type: String?, range: String?, encoding: String?, count: Int) -> Bool {
        guard status == 206, count == 2,
              encoding == nil || encoding?.lowercased() == "identity",
              let mime = type?.split(separator: ";").first?.trimmingCharacters(in: .whitespaces).lowercased(),
              mime.hasPrefix("audio/") || ["application/octet-stream", "application/flac", "video/mp4"].contains(mime),
              let range, range.hasPrefix("bytes 0-1/") else { return false }
        let total = range.dropFirst("bytes 0-1/".count)
        return !total.isEmpty && total.utf8.allSatisfy { (48...57).contains($0) }
            && (UInt64(total) ?? 0) >= 2
    }

    // Use an ephemeral session and cancel the body after a third byte or on
    // scope exit. Do not retain a redirected signed URL or log credentials.
    static func reachable(_ raw: String) async -> Bool {
        guard !Task.isCancelled, let url = validURL(raw) else { return false }
        return await perform(url, configuration: .ephemeral)
    }

    // Internal transport seam for an isolated loopback fixture. The public
    // recall entry point always applies the HTTPS policy above.
    static func perform(_ url: URL, configuration config: URLSessionConfiguration) async -> Bool {
        guard !Task.isCancelled else { return false }
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 8
        config.urlCache = nil
        config.httpShouldSetCookies = false
        let session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url)
        request.setValue("bytes=0-1", forHTTPHeaderField: "Range")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        do {
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse,
                  http.url == url,
                  accepts(status: http.statusCode, type: http.value(forHTTPHeaderField: "Content-Type"),
                          range: http.value(forHTTPHeaderField: "Content-Range"),
                          encoding: http.value(forHTTPHeaderField: "Content-Encoding"), count: 2) else { return false }
            var count = 0
            for try await _ in bytes {
                count += 1
                guard count <= 2, !Task.isCancelled else { return false }
            }
            return count == 2 && !Task.isCancelled
        } catch { return false }
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}


// Shared, revocable one-shot handoff. No lock is held across an await.
// The final controller checks this at the synchronous load boundary.
final class RecallDispatchPermit: @unchecked Sendable {
    private let lock = NSLock()
    private var valid = true
    private let receipt: ConfirmedSourceHistory.CandidateReceipt
    private let deadline: Double
    init(receipt: ConfirmedSourceHistory.CandidateReceipt, deadline: Double) {
        self.receipt = receipt
        self.deadline = deadline
    }
    func revoke() {
        lock.lock()
        defer { lock.unlock() }
        valid = false
    }
    func consume(url: String, entry: ConfirmedSourceHistory.Entry?, generation: Int,
                 now: Double, cancelled: Bool) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard valid else { return false }
        valid = false
        guard let entry, entry == receipt.candidate.entry,
              url == receipt.candidate.url, deadline.isFinite, now < deadline else { return false }
        return receipt.authorizes(receipt.candidate, intent: generation,
            currentIntent: generation, now: now, maxAge: 2, cancelled: cancelled)
    }
}


// Dispatch outcome is independent of audible playback confirmation.
// Once the controller owns recovery, the resolver must not publish the
// failed result or initiate a second failure path.
enum PlaybackDispatchOutcome: CaseIterable, Sendable {
    case accepted
    case rejected
    case superseded
    case failureHandled

    enum RecallAction: Equatable {
        case publish
        case reject
        case stop
    }
    var recallAction: RecallAction {
        switch self {
        case .accepted: return .publish
        case .rejected: return .reject
        case .superseded, .failureHandled: return .stop
        }
    }
}
