import Foundation

/// The current listener model, rebuilt from the on-device signal log when
/// it is more than ten minutes old (or when asked). Building is pure and
/// runs off the main actor.
actor BrainModelStore {
    static let shared = BrainModelStore()

    private static let maximumAge: TimeInterval = 10 * 60
    private var cached = ListenerModel.empty

    func model(now: Date = Date(), refresh: Bool = false) async -> ListenerModel {
        if !refresh, now.timeIntervalSince(cached.builtAt) < Self.maximumAge {
            return cached
        }
        let signals = await BrainSignalLog.shared.all(now: now)
        cached = ListenerModelPolicy.build(from: signals, now: now)
        return cached
    }

    /// Forgets the model (the memory reset in Settings).
    func reset() {
        cached = .empty
    }
}
