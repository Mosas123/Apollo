import Foundation

struct RadioFatigueAdjustment: Equatable, Sendable {
    let discovery: Double
    let variety: Double
    let energy: Double
    let fatigued: Bool
}

/// Detect a sustained skip spike after a long session and soften the next
/// batch. The caller applies its own cooldown so this cannot oscillate.
enum RadioFatiguePolicy {
    static func adjustment(
        elapsed: TimeInterval,
        recentSkips: Int,
        recentTracks: Int
    ) -> RadioFatigueAdjustment {
        guard elapsed >= 2 * 60 * 60, recentTracks >= 8 else {
            return RadioFatigueAdjustment(discovery: 0, variety: 0, energy: 0, fatigued: false)
        }
        let rate = Double(recentSkips) / Double(recentTracks)
        guard rate >= 0.5 else {
            return RadioFatigueAdjustment(discovery: 0, variety: 0, energy: 0, fatigued: false)
        }
        return RadioFatigueAdjustment(discovery: 0.12, variety: 0.10, energy: -0.12, fatigued: true)
    }
}
