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
