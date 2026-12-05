// Experimental pure evidence gate; not wired to playback yet.
enum ConfirmedSourceEvidence {
    static func accepts(selectionMatches: Bool, backendMatches: Bool,
                        identityMatches: Bool, sourceMatches: Bool,
                        playing: Bool, aligned: Bool, pendingSeek: Bool,
                        cancelled: Bool, previous: Double, current: Double) -> Bool {
        guard selectionMatches, backendMatches, identityMatches, sourceMatches,
              playing, aligned, !pendingSeek, !cancelled,
              previous.isFinite, current.isFinite, previous >= 0,
              current > previous else { return false }
        return current - previous >= 0.125
    }
}

// A monitor-local, one-shot observer. Epoch changes discard the previous sample.
struct ConfirmedSourceSampler {
    private var previous: Double?
    private var seekEpoch: UInt64?
    private var commandEpoch: UInt64?
    private var emitted = false
    mutating func reset() { previous = nil; seekEpoch = nil; commandEpoch = nil }
    mutating func observe(eligible: Bool, seekEpoch: UInt64, commandEpoch: UInt64, position: Double) -> Bool {
        guard !emitted else { return false }
        guard eligible, position.isFinite, position >= 0 else { reset(); return false }
        if self.seekEpoch != seekEpoch || self.commandEpoch != commandEpoch { reset() }
        self.seekEpoch = seekEpoch; self.commandEpoch = commandEpoch
        guard let old = previous else { previous = position; return false }
        if position < old { previous = position; return false }
        if ConfirmedSourceEvidence.accepts(selectionMatches: true, backendMatches: true,
            identityMatches: true, sourceMatches: true, playing: true, aligned: true,
            pendingSeek: false, cancelled: false, previous: old, current: position) {
            emitted = true; return true
        }
        return false
    }
}
