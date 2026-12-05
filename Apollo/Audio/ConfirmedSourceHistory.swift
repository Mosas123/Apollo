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
