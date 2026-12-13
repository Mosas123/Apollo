import Foundation

// S9.3.2 B0: synthetic fixtures exercising the actual production policy.
// These are not captured provider responses and do not prove live track identity.
@main
struct AlbumRecordingRejectionBaseline {
    static func main() {
        typealias P = MusicRecordingSelectionPolicy
        let atv = "MUSIC_VIDEO_TYPE_ATV"
        let wanted = P.WantedRecording(title: "GANG GANG", artist: "JACKBOYS", album: "JACKBOYS", duration: 240, originalWasVideo: false)
        func accepts(_ title: String = "GANG GANG", _ artists: [String] = ["JACKBOYS"], _ album: String? = "JACKBOYS", _ duration: Int = 240, _ type: String? = atv) -> Bool {
            P.verifiedAlbumAudio(wanted: wanted, candidate: .init(title: title, artists: artists, album: album, duration: duration, type: type))
        }
        let checks: [(String, Bool, Bool)] = [
            ("exact", accepts(), true),
            ("reordered credits", accepts("GANG GANG", ["Sheck Wes", "JACKBOYS"]), true),
            ("secondary-only credit", accepts("GANG GANG", ["Sheck Wes"]), false),
            ("combined credits", accepts("GANG GANG", ["Sheck Wes, JACKBOYS"]), false),
            ("unrelated performer", accepts("GANG GANG", ["Unrelated Artist"]), false),
            ("tribute performer", accepts("GANG GANG", ["JACKBOYS Tribute"]), false),
            ("remix", accepts("GANG GANG (Remix)"), false),
            ("cover", accepts("GANG GANG (Cover)"), false),
            ("video", accepts("GANG GANG", ["JACKBOYS"], "JACKBOYS", 240, "MUSIC_VIDEO_TYPE_OMV"), false),
            ("unknown type", accepts("GANG GANG", ["JACKBOYS"], "JACKBOYS", 240, nil), false),
            ("different release", accepts("GANG GANG", ["JACKBOYS"], "Other Album"), false),
            ("missing duration with release", accepts("GANG GANG", ["JACKBOYS"], "JACKBOYS", 0), true),
            ("missing duration and release", accepts("GANG GANG", ["JACKBOYS"], nil, 0), false),
            ("duration mismatch", accepts("GANG GANG", ["JACKBOYS"], "JACKBOYS", 301), false),
            ("duration boundary", accepts("GANG GANG", ["JACKBOYS"], "JACKBOYS", 300), true),
            ("no release close duration", accepts("GANG GANG", ["JACKBOYS"], nil, 260), true),
            ("no release long duration", accepts("GANG GANG", ["JACKBOYS"], nil, 261), false),
            ("shared performer on joined credits", TextMatch.sharePerformer(["JACKBOYS", "Sheck Wes"], ["Sheck Wes"]), true),
            ("shared performer unrelated", TextMatch.sharePerformer(["JACKBOYS", "Sheck Wes"], ["Unrelated Artist"]), false)
        ]
        for (name, actual, expected) in checks {
            precondition(actual == expected, "B0 mismatch: \(name)")
            print("ALBUM_B0 case=\(name) accepted=\(actual)")
        }
        let reasons: [(P.CandidateRecording, P.AlbumAudioRejection?)] = [
            (.init(title: "GANG GANG", artists: ["JACKBOYS"], album: "JACKBOYS", duration: 240, type: atv), nil),
            (.init(title: "GANG GANG", artists: ["JACKBOYS"], album: "JACKBOYS", duration: 240, type: nil), .nonATV),
            (.init(title: "GANG GANG", artists: ["Sheck Wes"], album: "JACKBOYS", duration: 240, type: atv), .performerMismatch),
            (.init(title: "GANG GANG (Remix)", artists: ["JACKBOYS"], album: "JACKBOYS", duration: 240, type: atv), .recordingMismatch),
            (.init(title: "GANG GANG", artists: ["JACKBOYS"], album: "Other Album", duration: 240, type: atv), .releaseMismatch),
            (.init(title: "GANG GANG", artists: ["JACKBOYS"], album: nil, duration: 0, type: atv), .missingDuration),
            (.init(title: "GANG GANG", artists: ["JACKBOYS"], album: "JACKBOYS", duration: 301, type: atv), .durationMismatch)
        ]
        for (candidate, expected) in reasons {
            let actual = P.albumAudioRejection(wanted: wanted, candidate: candidate)
            precondition(actual == expected)
            precondition(P.verifiedAlbumAudio(wanted: wanted, candidate: candidate) == (expected == nil))
        }
        let absent = P.WantedRecording(title: "GANG GANG", artist: "", album: "JACKBOYS", duration: 240, originalWasVideo: false)
        precondition(P.albumAudioRejection(wanted: absent, candidate: reasons[0].0) == .missingArtist)
        let suspicious = P.WantedRecording(title: "Track (Instrumental)", artist: "Artist", album: "Album", duration: 240, originalWasVideo: false)
        let instrumental = P.CandidateRecording(title: "Track (Instrumental)", artists: ["Artist"], album: "Album", duration: 240, type: atv)
        precondition(P.albumAudioRejection(wanted: suspicious, candidate: instrumental) == .suspiciousVersion)
        print("ALBUM_REJECTION_DIAGNOSTICS_PASS cases=9")
        print("ALBUM_RECORDING_B0_PASS cases=\(checks.count)")
    }
}
