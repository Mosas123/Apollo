import Foundation

// Experimental only. No production acceptance changes.
// A rejected performer match may be recovered using explicitly credited acts,
// exact release identity and close known duration. Never infer group membership.
private enum CollaborationA1 {
    typealias P = MusicRecordingSelectionPolicy
    static func accepts(wanted: P.WantedRecording, credits: [String], candidate: P.CandidateRecording) -> Bool {
        let rejection = P.albumAudioRejection(wanted: wanted, candidate: candidate)
        if rejection == nil { return true }
        guard rejection == .performerMismatch else { return false }
        // Preserve atomic artist names as well as parsed combined credits.
        let expected = Set(TextMatch.performerActs([wanted.artist] + credits))
        let observed = Set(TextMatch.performerActs(candidate.artists))
        guard !expected.isEmpty, !observed.isEmpty,
              !expected.isDisjoint(with: observed),
              observed.isSubset(of: expected) else { return false }
        let release = TextMatch.normalize(wanted.album ?? "")
        guard !release.isEmpty, release == TextMatch.normalize(candidate.album ?? ""),
              wanted.duration > 0, candidate.duration > 0,
              abs(wanted.duration - candidate.duration) <= 5 else { return false }
        // Re-evaluate every other original gate with a proven shared credit.
        let shared = expected.intersection(observed).sorted().first!
        let remapped = P.WantedRecording(title: wanted.title, artist: shared, album: wanted.album, duration: wanted.duration, originalWasVideo: wanted.originalWasVideo)
        let verified = P.CandidateRecording(title: candidate.title, artists: [shared], album: candidate.album, duration: candidate.duration, type: candidate.type)
        return P.verifiedAlbumAudio(wanted: remapped, candidate: verified)
    }
}

@main
struct AlbumCollaborativeMatchingA1 {
    static func main() {
        typealias P = MusicRecordingSelectionPolicy
        let atv = "MUSIC_VIDEO_TYPE_ATV"
        let wanted = P.WantedRecording(title: "Track", artist: "JACKBOYS", album: "JACKBOYS", duration: 240, originalWasVideo: false)
        func accepts(_ artists: [String], _ album: String? = "JACKBOYS", _ duration: Int = 240, _ title: String = "Track", _ type: String? = atv, credits: [String] = ["JACKBOYS", "Sheck Wes", "Travis Scott"]) -> Bool {
            CollaborationA1.accepts(wanted: wanted, credits: credits, candidate: .init(title: title, artists: artists, album: album, duration: duration, type: type))
        }
        // Probe ambiguous parsing, including atomic band names and case-sensitive separators.
        let boundary: [(String, P.WantedRecording, [String], P.CandidateRecording)] = [
            ("atomic band split", .init(title: "Track", artist: "Primary", album: "Release", duration: 240, originalWasVideo: false), ["Earth, Wind & Fire"], .init(title: "Track", artists: ["Earth"], album: "Release", duration: 240, type: atv)),
            ("uppercase separator", wanted, ["JACKBOYS", "Sheck Wes"], .init(title: "Track", artists: ["Sheck Wes FEAT Other Artist"], album: "JACKBOYS", duration: 240, type: atv)),
            ("empty primary", .init(title: "Track", artist: " ", album: "Release", duration: 240, originalWasVideo: false), ["Sheck Wes"], .init(title: "Track", artists: ["Sheck Wes"], album: "Release", duration: 240, type: atv)),
            ("normalized empty release", .init(title: "Track", artist: "Primary", album: "---", duration: 240, originalWasVideo: false), ["Sheck Wes"], .init(title: "Track", artists: ["Sheck Wes"], album: "---", duration: 240, type: atv)),
            ("primary plus unrelated", wanted, ["JACKBOYS", "Sheck Wes"], .init(title: "Track", artists: ["JACKBOYS", "Other Artist"], album: "JACKBOYS", duration: 240, type: atv))
        ]
        for (name, target, credits, candidate) in boundary {
            let baseline = P.verifiedAlbumAudio(wanted: target, candidate: candidate)
            let experimental = CollaborationA1.accepts(wanted: target, credits: credits, candidate: candidate)
            print("ALBUM_A1_BOUNDARY case=\(name) baseline=\(baseline) experimental=\(experimental)")
        }
        print("ALBUM_A1_BOUNDARY_OBSERVED cases=\(boundary.count)")
        let checks: [(String, Bool, Bool)] = [
            ("primary", accepts(["JACKBOYS"]), true),
            ("reordered", accepts(["Sheck Wes", "JACKBOYS"]), true),
            ("secondary", accepts(["Sheck Wes"]), true),
            ("third credit", accepts(["Travis Scott"]), true),
            ("combined", accepts(["Sheck Wes, JACKBOYS"]), true),
            ("combined ampersand", accepts(["Sheck Wes & Travis Scott"]), true),
            ("topic", accepts(["Sheck Wes - Topic"]), true),
            ("uncredited", accepts(["Sheck Wes"], credits: ["JACKBOYS"]), false),
            ("unknown artist", accepts(["Other Artist"]), false),
            ("tribute", accepts(["Sheck Wes Tribute"]), false),
            ("mixed unrelated", accepts(["Sheck Wes, Other Artist"]), false),
            ("empty credit", accepts([]), false),
            ("missing release", accepts(["Sheck Wes"], nil), false),
            ("wrong release", accepts(["Sheck Wes"], "Other Album"), false),
            ("substring release", accepts(["Sheck Wes"], "JACKBOYS Other"), false),
            ("missing duration", accepts(["Sheck Wes"], "JACKBOYS", 0), false),
            ("five seconds", accepts(["Sheck Wes"], "JACKBOYS", 245), true),
            ("six seconds", accepts(["Sheck Wes"], "JACKBOYS", 246), false),
            ("remix", accepts(["Sheck Wes"], "JACKBOYS", 240, "Track (Remix)"), false),
            ("live", accepts(["Sheck Wes"], "JACKBOYS", 240, "Track (Live)"), false),
            ("cover", accepts(["Sheck Wes"], "JACKBOYS", 240, "Track (Cover)"), false),
            ("wrong title", accepts(["Sheck Wes"], "JACKBOYS", 240, "Another Track"), false),
            ("video", accepts(["Sheck Wes"], "JACKBOYS", 240, "Track", "MUSIC_VIDEO_TYPE_OMV"), false),
            ("unknown type", accepts(["Sheck Wes"], "JACKBOYS", 240, "Track", nil), false)
        ]
        for (name, actual, expected) in checks {
            precondition(actual == expected, "A1 mismatch: \(name)")
            print("ALBUM_A1 case=\(name) accepted=\(actual)")
        }
        print("ALBUM_COLLABORATION_A1_PASS cases=\(checks.count)")
    }
}
