import Foundation

/// A short-lived recovery checkpoint, scoped to the actual selected recording
/// and queue generation. Never use an optimistic seek target as evidence.
struct InterruptedPlaybackPosition {
    let videoId: String
    let generation: Int
    let position: TimeInterval
    let capturedAt: TimeInterval

    static let lifetime: TimeInterval = 45

    static func capture(raw: Double?, observed: Double?, aligned: Bool,
                        seekPending: Bool, duration: Double) -> Double? {
        guard aligned, !seekPending else { return nil }
        for value in [raw, observed] {
            if let value, valid(value, duration: duration) { return value }
        }
        return nil
    }

    static func valid(_ position: Double, duration: Double) -> Bool {
        position.isFinite && position > 0
            && (duration == 0 || (duration.isFinite && duration > 0 && position < duration))
    }

    func target(videoId: String?, generation: Int, now: Double, duration: Double) -> Double? {
        let age = now - capturedAt
        guard self.videoId == videoId, self.generation == generation,
              age.isFinite, age >= 0, age < Self.lifetime,
              Self.valid(position, duration: duration) else { return nil }
        return position
    }

    func confirmed(videoId: String?, generation: Int, now: Double,
                   duration: Double, observed: Double) -> Bool {
        guard let target = target(videoId: videoId, generation: generation, now: now, duration: duration),
              Self.valid(observed, duration: duration) else { return false }
        // Only an observed clock at/near the resume target clears the checkpoint.
        return abs(observed - target) <= 1 || observed > target
    }
}
