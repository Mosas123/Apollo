import Foundation

/// A YouTube upload may only play a catalogue track when they share a
/// performer (bug: "Ahora y Siempre" by Quevedo played Rolando Laserie's).
@main
struct AudioCarrierMatchChecks {
    static func main() {
        let wanted = ["Quevedo", "Linton"]
        precondition(!TextMatch.sharePerformer(wanted, ["Rolando Laserie"]), "same title, other performer")
        precondition(TextMatch.sharePerformer(wanted, ["Quevedo - Topic"]), "auto-generated channel")
        precondition(TextMatch.sharePerformer(wanted, ["QuevedoVEVO"]), "VEVO channel")
        precondition(TextMatch.sharePerformer(["Quevedo, Linton"], ["Linton"]), "any credited act counts")
        precondition(TextMatch.sharePerformer(["Bad Bunny"], ["Bad Bunny & Jhayco"]), "joined credits")
        precondition(TextMatch.sharePerformer(["The Weeknd"], ["Weeknd"]), "leading 'the'")
        precondition(TextMatch.sharePerformer(["Beyoncé"], ["Beyonce"]), "diacritics fold")
        precondition(!TextMatch.sharePerformer(["Drake"], ["Drake Bell"]), "a one-word name never matches a longer one")
        precondition(!TextMatch.sharePerformer(["Quevedo"], []), "no credits fails closed")
        precondition(!TextMatch.sharePerformer(["Quevedo"], [""]), "empty credits fail closed")
        precondition(!TextMatch.sharePerformer([], ["Quevedo"]), "nothing wanted, nothing shared")
        precondition(TextMatch.performerActs(["KAROL G, Judeline, rusowsky"]) == ["karol g", "judeline", "rusowsky"])

        // Synthetic collaboration fixture: search variants never change identity.
        let queries = TextMatch.carrierSearchQueries(title: "GANG GANG", artists: ["JACKBOYS", "Sheck Wes", "Other collaborator"], album: "JACKBOYS")
        precondition(queries == ["GANG GANG jackboys", "GANG GANG sheck wes", "GANG GANG jackboys JACKBOYS"])
        precondition(TextMatch.carrierSearchQueries(title: "Track", artists: ["Artist", "Artist"], album: " ") == ["Track artist"])
        precondition(TextMatch.carrierSearchQueries(title: " ", artists: ["Artist"], album: "Album").isEmpty)
        precondition(TextMatch.sharePerformer(["JACKBOYS", "Sheck Wes"], ["Sheck Wes - Topic"]))
        precondition(!TextMatch.sharePerformer(["JACKBOYS", "Sheck Wes"], ["Unrelated Artist"]))
        precondition(!TextMatch.sameRecordingVersion("GANG GANG", "GANG GANG (Remix)"))

        // Same title, another recording (bug: the original played the remix).
        precondition(!TextMatch.sameRecordingVersion("7 Lágrimas", "7 Lágrimas (Remix)"), "remix is not the original")
        precondition(TextMatch.sameRecordingVersion("7 Lágrimas (Remix)", "7 LAGRIMAS REMIX"), "remix matches remix")
        precondition(TextMatch.sameRecordingVersion("7 Lágrimas", "7 Lágrimas (Video Oficial)"), "upload labels are fine")
        precondition(!TextMatch.sameRecordingVersion("Song", "Song (Live at Wembley)"), "live is not studio")
        precondition(TextMatch.sameRecordingVersion("Song - Live", "Song (En Vivo)"), "live matches en vivo")
        precondition(!TextMatch.sameRecordingVersion("Song", "Song (Sped Up)"), "sped up is not the original")
        precondition(TextMatch.sameRecordingVersion("Song - Remastered 2011", "Song"), "a remaster is the same performance")
        precondition(TextMatch.sameRecordingVersion("Song", "Song (Explicit)"), "explicit is decided elsewhere")
        precondition(TextMatch.sameRecordingVersion("Live Your Life", "Live Your Life"), "a word of the title itself")

        // Music videos with intros or skits are not the track.
        precondition(TextMatch.carrierDurationFits(wanted: 159, candidate: 162, isVideo: true), "a few seconds is fine")
        precondition(!TextMatch.carrierDurationFits(wanted: 159, candidate: 185, isVideo: true), "a video intro is not")
        precondition(TextMatch.carrierDurationFits(wanted: 159, candidate: 185, isVideo: false), "audio has more room")
        precondition(!TextMatch.carrierDurationFits(wanted: 159, candidate: 210, isVideo: false), "but not 50 s")
        precondition(TextMatch.carrierDurationFits(wanted: 0, candidate: 300, isVideo: true), "unknown duration passes")

        // DJ mixes (bug: "No Te Quieren Conmigo" played "TODAS PERREAN POR MI RKT").
        precondition(!TextMatch.sameRecordingVersion("No Te Quieren Conmigo", "No Te Quieren Conmigo RKT"), "RKT edit")
        precondition(TextMatch.sameRecordingVersion("Todas Perrean Por Mi RKT", "TODAS PERREAN POR MI RKT"), "RKT on both")
        precondition(!TextMatch.sameRecordingVersion("Song", "Enganchado Song 2025"), "medley upload")
        precondition(!TextMatch.partialTitleDurationFits(wanted: 197, candidate: 0, isVideo: false), "unknown length")
        precondition(!TextMatch.partialTitleDurationFits(wanted: 197, candidate: 1800, isVideo: false), "a 30 min mix")
        precondition(TextMatch.partialTitleDurationFits(wanted: 197, candidate: 199, isVideo: false), "a longer upload name")

        // A linked artist whose name is a number is a credit (bug: "Amber" by 311 showed no artist).
        let band: [String: Any] = [
            "text": "311",
            "navigationEndpoint": ["browseEndpoint": ["browseId": "UC311"]]
        ]
        precondition(ArtistCredits.isArtistLink(band), "a channel link names a performer")
        precondition(ArtistCredits.parse(runs: [band]).map(\.name) == ["311"], "311 is kept")
        precondition(ArtistCredits.parse(runs: [["text": "311"]]).isEmpty, "an unlinked number is a count")
        let album: [String: Any] = [
            "text": "1999",
            "navigationEndpoint": ["browseEndpoint": ["browseId": "MPREb_1999"]]
        ]
        precondition(!ArtistCredits.isArtistLink(album), "an album link is not an artist")
        print("Audio carrier match checks passed")
    }
}
