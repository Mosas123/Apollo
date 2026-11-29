import Foundation

struct RadioWaveAdjustment: Equatable, Sendable {
    let discovery: Double
    let variety: Double
    let energy: Double
    let phase: String
}

/// A 60-minute cycle: anchor, expand, return. Refills apply the offset to a
/// copy of the user's tuning so the visible controls never drift by themselves.
enum RadioWavePolicy {
    static let cycle: TimeInterval = 60 * 60

    static func adjustment(elapsed: TimeInterval) -> RadioWaveAdjustment {
        guard elapsed > 0 else {
            return RadioWaveAdjustment(discovery: 0, variety: 0, energy: 0, phase: "anchor")
        }
        let phaseTime = elapsed.truncatingRemainder(dividingBy: cycle)
        if phaseTime < 25 * 60 {
            return RadioWaveAdjustment(discovery: -0.08, variety: 0, energy: -0.03, phase: "anchor")
        }
        if phaseTime < 45 * 60 {
            return RadioWaveAdjustment(discovery: 0.12, variety: 0.10, energy: 0.03, phase: "expand")
        }
        return RadioWaveAdjustment(discovery: -0.03, variety: 0, energy: -0.02, phase: "return")
    }
}
