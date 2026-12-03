import Foundation

enum PlaybackEventKind: String, Codable, Sendable {
    case play
    case pause
    case resume
    case skip
    case complete
    case save
}

/// Pure transition rules for playback events. One selection emits one `play`,
/// at most one pause/resume pair at a time, one terminal (skip or complete),
/// and one save per selection/session.
struct PlaybackEventPolicy {
    private(set) var currentSelectionID: String?
    private var terminalRecorded = false
    private var paused = false
    private var saved = Set<String>()

    mutating func begin(_ selectionID: String) -> Bool {
        guard !selectionID.isEmpty else { return false }
        if currentSelectionID == selectionID, !terminalRecorded {
            return false
        }
        currentSelectionID = selectionID
        terminalRecorded = false
        paused = false
        return true
    }

    mutating func pause(_ selectionID: String) -> Bool {
        guard isActive(selectionID), !paused else { return false }
        paused = true
        return true
    }

    mutating func resume(_ selectionID: String) -> Bool {
        guard isActive(selectionID), paused else { return false }
        paused = false
        return true
    }

    mutating func finish(_ selectionID: String, kind: PlaybackEventKind) -> Bool {
        guard kind == .skip || kind == .complete,
              isActive(selectionID) else { return false }
        terminalRecorded = true
        paused = false
        return true
    }

    mutating func save(_ selectionID: String) -> Bool {
        guard !selectionID.isEmpty, saved.insert(selectionID).inserted else { return false }
        return true
    }

    mutating func reset() {
        currentSelectionID = nil
        terminalRecorded = false
        paused = false
        saved.removeAll(keepingCapacity: true)
    }

    private func isActive(_ selectionID: String) -> Bool {
        currentSelectionID == selectionID && !terminalRecorded
    }
}

/// Whether a manual Next says something about the song. A selection whose
/// audio was never heard (it failed to load, or was still loading) is no
/// taste signal: in build 1057 songs that never loaded through a dead proxy
/// counted as skips at 0 s and rebuilt and re-centred a radio three times.
enum SkipFeedbackPolicy {
    /// A position past this proves audio played even if no player reported
    /// it (a restored session, a resume after a long pause).
    static let heardPosition: TimeInterval = 1

    static func counts(heardAudio: Bool, position: TimeInterval) -> Bool {
        heardAudio || (position.isFinite && position >= heardPosition)
    }
}
