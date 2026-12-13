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
        print("ALBUM_RECORDING_B0_PASS cases=\(checks.count)")
    }
}
