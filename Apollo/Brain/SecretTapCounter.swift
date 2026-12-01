import Foundation

/// Counts quick taps on a hidden spot (the app version in About). Seven taps,
/// each within 1.5 s of the previous one, flip the developer mode, which
/// shows the technical screens (radio and brain diagnostics).
struct SecretTapCounter: Sendable {
    static let tapsNeeded = 7
    static let maximumPause: TimeInterval = 1.5

    private(set) var taps = 0
    private var lastTap: Date?

    /// True when this tap completes the sequence; the count then restarts.
    mutating func tap(at date: Date) -> Bool {
        if let lastTap, date.timeIntervalSince(lastTap) > Self.maximumPause {
            taps = 0
        }
        lastTap = date
        taps += 1
        guard taps >= Self.tapsNeeded else { return false }
        taps = 0
        lastTap = nil
        return true
    }
}
