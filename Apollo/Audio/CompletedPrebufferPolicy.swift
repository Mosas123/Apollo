import Foundation

struct CompletedPrebufferUnavailable: Error {}

/// Narrow first-stage port of Claude's completed-file policy. Existing
/// files only; never opt a lossless/Atmos selection into a lossy source.
enum CompletedPrebufferPolicy {
    static let waitSeconds: Double = 0.9

    static func mayReuse(mode: String, hasAddonPreference: Bool, prefers320: Bool,
                         client: String, quality: String, age: Double) -> Bool {
        let tier = quality.lowercased()
        return age.isFinite && age >= 0
            && prefers320 && (mode.lowercased() == "high" || (mode.lowercased() == "auto" && !hasAddonPreference))
            && client.lowercased() == "jiosaavn" && tier.contains("jiosaavn")
            && !tier.contains("lossless") && !tier.contains("atmos") && !tier.contains("hi-res")
    }

    static func mayJoin(client: String, quality: String, duration: Double) -> Bool {
        let tier = quality.lowercased()
        return duration.isFinite && duration > 0 && duration <= 600
            && client.lowercased() == "jiosaavn" && tier.contains("jiosaavn")
            && !tier.contains("lossless") && !tier.contains("atmos") && !tier.contains("hi-res")
    }
}
