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
