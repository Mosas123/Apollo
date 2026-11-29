import Foundation

/// Pure sizing rules for the invisible radio buffer.
enum RadioRefillPolicy {
    static let upcomingThreshold = 3

    static func remaining(queueCount: Int, queueIndex: Int) -> Int {
        max(0, queueCount - queueIndex - 1)
    }

    static func batchSize(startedAt: Date, lastInteractionAt: Date, now: Date = Date()) -> Int {
        let elapsed = now.timeIntervalSince(startedAt)
        if elapsed >= 2 * 60 * 60 { return 18 } // long session: 15–25
        if now.timeIntervalSince(lastInteractionAt) < 10 * 60 { return 6 } // active listener
        return 10 // normal: 8–12
    }
}
