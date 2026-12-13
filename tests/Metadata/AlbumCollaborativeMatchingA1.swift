import Foundation

// Experimental only. No production acceptance changes.
// A rejected performer match may be recovered using explicitly credited acts,
// exact release identity and close known duration. Never infer group membership.
private enum CollaborationA3 {
    typealias P = MusicRecordingSelectionPolicy
    static func accepts(wanted: P.WantedRecording, credits: [String], candidate: P.CandidateRecording) -> Bool {
        let rejection = P.albumAudioRejection(wanted: wanted, candidate: candidate)
        guard rejection == nil || rejection == .performerMismatch else { return false }
        // Requested credits must be structured, atomic artist names.
        // Never split them into inferred group members.
        func atomic(_ name: String) -> String {
            TextMatch.normalize(name.replacingOccurrences(
                of: "\\s+-\\s*topic\\s*$", with: "",
                options: [.regularExpression, .caseInsensitive]))
        }
        guard !atomic(wanted.artist).isEmpty else { return false }
        let expected = Set(([wanted.artist] + credits).map(atomic).filter { !$0.isEmpty })
        var observed = Set<String>()
        for name in candidate.artists {
            let whole = atomic(name)
            guard !whole.isEmpty else { return false }
            if expected.contains(whole) {
                observed.insert(whole)
                continue
            }
            let separated = name.replacingOccurrences(
                of: "(?i)\\s+(?:featuring|feat\\.?|ft\\.?|&|x)\\s+|,",
                with: "|", options: .regularExpression)
            let parts = separated.components(separatedBy: "|").map(atomic)
            guard parts.count > 1, parts.allSatisfy({ !$0.isEmpty && expected.contains($0) }) else { return false }
            observed.formUnion(parts)
        }
        guard !observed.isEmpty else { return false }
        // With independently structured requested credits, even a baseline
        // acceptance must not introduce an unrelated artist. Otherwise retain
        // baseline behavior until credit completeness is established upstream.
        if rejection == nil { return true }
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
            CollaborationA3.accepts(wanted: wanted, credits: credits, candidate: .init(title: title, artists: artists, album: album, duration: duration, type: type))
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
            let experimental = CollaborationA3.accepts(wanted: target, credits: credits, candidate: candidate)
            // Existing baseline acceptance is unchanged; recovery cannot add these false positives.
            precondition(experimental == false, "A3 boundary mismatch: \(name)")
            print("ALBUM_A3_BOUNDARY case=\(name) baseline=\(baseline) experimental=\(experimental)")
        }
        print("ALBUM_A3_BOUNDARY_PASS cases=\(boundary.count)")
        let checks: [(String, Bool, Bool)] = [
            ("primary", accepts(["JACKBOYS"]), true),
            ("reordered", accepts(["Sheck Wes", "JACKBOYS"]), true),
            ("primary with unknown separate credit", accepts(["JACKBOYS", "Other Artist"]), false),
            ("primary with unknown joined credit", accepts(["JACKBOYS FEAT Other Artist"]), false),
            ("primary with known joined credit", accepts(["JACKBOYS FEAT Sheck Wes"]), true),
            ("primary with empty extra credit", accepts(["JACKBOYS", ""]), false),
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
        print("ALBUM_COLLABORATION_A3_PASS cases=\(checks.count)")
        // S9.3.2.10: completeness is supplied independently, never inferred
        // from the number of artist names. Incomplete input preserves baseline.
        func gated(_ complete: Bool, _ credits: [String], _ names: [String], _ title: String = "Track", _ album: String? = "JACKBOYS", _ duration: Int = 240, _ type: String? = atv) -> Bool {
            let candidate = P.CandidateRecording(title: title, artists: names, album: album, duration: duration, type: type)
            guard complete else { return P.verifiedAlbumAudio(wanted: wanted, candidate: candidate) }
            return CollaborationA3.accepts(wanted: wanted, credits: credits, candidate: candidate)
        }
        let known = ["JACKBOYS", "Sheck Wes", "Travis Scott"]
        let matrix: [(String, Bool, Bool)] = [
            ("complete secondary", gated(true, known, ["Sheck Wes"]), true),
            ("incomplete secondary", gated(false, known, ["Sheck Wes"]), false),
            ("complete unrelated extra", gated(true, known, ["JACKBOYS", "Other Artist"]), false),
            ("incomplete unrelated extra baseline", gated(false, known, ["JACKBOYS", "Other Artist"]), true),
            ("complete primary", gated(true, known, ["JACKBOYS"]), true),
            ("incomplete primary", gated(false, [], ["JACKBOYS"]), true),
            ("complete unlisted", gated(true, ["JACKBOYS"], ["Sheck Wes"]), false),
            ("complete reversed", gated(true, known, ["Travis Scott", "Sheck Wes"]), true),
            ("complete remix", gated(true, known, ["Sheck Wes"], "Track (Remix)"), false),
            ("complete wrong album", gated(true, known, ["Sheck Wes"], "Track", "Other Album"), false),
            ("complete missing duration", gated(true, known, ["Sheck Wes"], "Track", "JACKBOYS", 0), false),
            ("complete video", gated(true, known, ["Sheck Wes"], "Track", "JACKBOYS", 240, "MUSIC_VIDEO_TYPE_OMV"), false)
        ]
        for (name, actual, expected) in matrix {
            precondition(actual == expected, "A3 completeness mismatch: \(name)")
            print("ALBUM_A3_COMPLETENESS case=\(name) accepted=\(actual)")
        }
        print("ALBUM_A3_COMPLETENESS_PASS cases=\(matrix.count)")

        // S9.3.2.12: provenance and completeness are independent.
        enum CreditOrigin { case directTrack, inheritedAlbum, inheritedTrack, scalar, unknown }
        enum CreditCoverage { case confirmedComplete, partial, unknown }
        func provenanceGate(_ origin: CreditOrigin, _ coverage: CreditCoverage, _ credits: [String], _ names: [String], ids: [String?] = []) -> Bool {
            // IDs are optional metadata, not proof of completeness.
            let complete = origin == .directTrack && coverage == .confirmedComplete
                && !credits.isEmpty && credits.allSatisfy { !TextMatch.normalize($0).isEmpty }
            return gated(complete, credits, names)
        }
        let provenance: [(String, Bool, Bool)] = [
            ("direct confirmed", provenanceGate(.directTrack, .confirmedComplete, known, ["Sheck Wes"]), true),
            ("direct partial", provenanceGate(.directTrack, .partial, known, ["Sheck Wes"]), false),
            ("direct unknown", provenanceGate(.directTrack, .unknown, known, ["Sheck Wes"]), false),
            ("album inherited", provenanceGate(.inheritedAlbum, .confirmedComplete, known, ["Sheck Wes"]), false),
            ("other track inherited", provenanceGate(.inheritedTrack, .confirmedComplete, known, ["Sheck Wes"]), false),
            ("scalar", provenanceGate(.scalar, .confirmedComplete, known, ["Sheck Wes"]), false),
            ("unknown origin", provenanceGate(.unknown, .confirmedComplete, known, ["Sheck Wes"]), false),
            ("direct no ids", provenanceGate(.directTrack, .confirmedComplete, known, ["Sheck Wes"], ids: [nil, nil, nil]), true),
            ("direct ids unknown coverage", provenanceGate(.directTrack, .unknown, known, ["Sheck Wes"], ids: ["a", "b", "c"]), false),
            ("empty credits", provenanceGate(.directTrack, .confirmedComplete, [], ["Sheck Wes"]), false),
            ("blank credit", provenanceGate(.directTrack, .confirmedComplete, known + [" "], ["Sheck Wes"]), false),
            ("inherited baseline primary", provenanceGate(.inheritedAlbum, .unknown, known, ["JACKBOYS"]), true),
            ("direct rejects unrelated", provenanceGate(.directTrack, .confirmedComplete, known, ["JACKBOYS", "Other Artist"]), false),
            ("partial preserves baseline", provenanceGate(.directTrack, .partial, known, ["JACKBOYS", "Other Artist"]), true)
        ]
        for (name, actual, expected) in provenance {
            precondition(actual == expected, "A3 provenance mismatch: \(name)")
            print("ALBUM_A3_PROVENANCE case=\(name) accepted=\(actual)")
        }
        print("ALBUM_A3_PROVENANCE_PASS cases=\(provenance.count)")

        // S9.3.2.13: test-only transport contract; never certify parser output.
        struct CreditEnvelope: Codable, Equatable {
            let names: [String]
            let origin: String
            let coverageConfirmed: Bool
        }
        struct TransportRow: Codable {
            var artists: [String]
            var evidence: CreditEnvelope?
            var eligible: Bool {
                guard let evidence, evidence.origin == "directTrack",
                      evidence.coverageConfirmed, !artists.isEmpty,
                      artists == evidence.names else { return false }
                return artists.allSatisfy { !TextMatch.normalize($0).isEmpty }
            }
        }
        let direct = CreditEnvelope(names: known, origin: "directTrack", coverageConfirmed: true)
        let row = TransportRow(artists: known, evidence: direct)
        let encoded = try! JSONEncoder().encode(row)
        let roundTrip = try! JSONDecoder().decode(TransportRow.self, from: encoded)
        let legacy = try! JSONDecoder().decode(TransportRow.self, from: Data(#"{"artists":["JACKBOYS"]}"#.utf8))
        let transport: [(String, Bool, Bool)] = [
            ("direct fixture", row.eligible, true),
            ("codable roundtrip", roundTrip.eligible && roundTrip.evidence == direct, true),
            ("legacy no evidence", legacy.eligible, false),
            ("carrier replaces credits", TransportRow(artists: ["Sheck Wes"], evidence: direct).eligible, false),
            ("added credit", TransportRow(artists: known + ["Other Artist"], evidence: direct).eligible, false),
            ("reordered snapshot", TransportRow(artists: Array(known.reversed()), evidence: direct).eligible, false),
            ("album fallback", TransportRow(artists: known, evidence: .init(names: known, origin: "inheritedAlbum", coverageConfirmed: true)).eligible, false),
            ("other track fallback", TransportRow(artists: known, evidence: .init(names: known, origin: "inheritedTrack", coverageConfirmed: true)).eligible, false),
            ("scalar source", TransportRow(artists: known, evidence: .init(names: known, origin: "scalar", coverageConfirmed: true)).eligible, false),
            ("direct unconfirmed", TransportRow(artists: known, evidence: .init(names: known, origin: "directTrack", coverageConfirmed: false)).eligible, false),
            ("empty snapshot", TransportRow(artists: [], evidence: .init(names: [], origin: "directTrack", coverageConfirmed: true)).eligible, false),
            ("blank snapshot", TransportRow(artists: [" "], evidence: .init(names: [" "], origin: "directTrack", coverageConfirmed: true)).eligible, false)
        ]
        for (name, actual, expected) in transport {
            precondition(actual == expected, "A3 transport mismatch: \(name)")
            print("ALBUM_A3_TRANSPORT case=\(name) eligible=\(actual)")
        }
        print("ALBUM_A3_TRANSPORT_PASS cases=\(transport.count)")

        // S9.3.2.14: exercise the actual production ArtistCredits parser
        // with synthetic provider-shaped runs, not live responses.
        func linked(_ name: String, _ id: String) -> [String: Any] {
            ["text": name, "navigationEndpoint": ["browseEndpoint": ["browseId": id]]]
        }
        func plain(_ name: String) -> [String: Any] { ["text": name] }
        let parserFixtures: [(String, [[String: Any]], [ArtistCredit])] = [
            ("collaboration", [linked("JACKBOYS", "UCjack"), plain(" & "), linked("Sheck Wes", "UCsheck")], [.init(name: "JACKBOYS", browseId: "UCjack"), .init(name: "Sheck Wes", browseId: "UCsheck")]),
            ("atomic band", [linked("Earth, Wind & Fire", "UCband")], [.init(name: "Earth, Wind & Fire", browseId: "UCband")]),
            ("unlinked artist", [plain("Sheck Wes")], [.init(name: "Sheck Wes", browseId: nil)]),
            ("album link", [linked("JACKBOYS", "MPREb_album")], []),
            ("playlist link", [linked("Playlist name", "VLplaylist")], []),
            ("numeric linked", [linked("311", "UC311")], [.init(name: "311", browseId: "UC311")]),
            ("numeric unlinked", [plain("311")], []),
            ("duplicate upgrades id", [plain("Sheck Wes"), linked("Sheck Wes", "UCsheck")], [.init(name: "Sheck Wes", browseId: "UCsheck")]),
            ("topic suffix", [linked("Sheck Wes - Topic", "UCtopic")], [.init(name: "Sheck Wes", browseId: "UCtopic")]),
            ("stats and labels", [plain("Song"), plain("•"), plain("3:21"), plain("2026"), plain("100K views")], []),
            ("empty input", [], []),
            ("joined text stays atomic", [plain("JACKBOYS feat. Sheck Wes")], [.init(name: "JACKBOYS feat. Sheck Wes", browseId: nil)]),
            ("conflicting duplicate IDs retained first", [linked("Artist", "UCfirst"), linked("Artist", "UCsecond")], [.init(name: "Artist", browseId: "UCfirst")]),
            ("unlinked release indistinguishable", [plain("Release Name")], [.init(name: "Release Name", browseId: nil)])
        ]
        for (name, runs, expected) in parserFixtures {
            let parsed = ArtistCredits.parse(runs: runs)
            precondition(parsed == expected, "A3 parser mismatch: \(name)")
            // No coverage guarantee exists on parser output, even with IDs.
            let observed = TransportRow(artists: parsed.map(\.name), evidence: nil)
            precondition(!observed.eligible, "Parser must not certify coverage: \(name)")
            print("ALBUM_A3_PARSER case=\(name) count=\(parsed.count) eligible=\(observed.eligible)")
        }
        print("ALBUM_A3_PARSER_PASS cases=\(parserFixtures.count)")

        // S9.3.2.15: experimental diagnostics on raw runs before deduplication.
        // A clean diagnostic is NOT a certificate of complete track credits.
        func ambiguity(_ runs: [[String: Any]]) -> Set<String> {
            var flags = Set<String>()
            var idsByName: [String: Set<String>] = [:]
            var namesByID: [String: Set<String>] = [:]
            for run in runs {
                for credit in ArtistCredits.parse(runs: [run]) {
                    let name = credit.name.lowercased()
                    if let id = credit.browseId, ArtistCredits.isArtistLink(run) {
                        idsByName[name, default: []].insert(id)
                        namesByID[id, default: []].insert(name)
                    } else {
                        flags.insert("unverifiedLink")
                        if credit.name.range(of: "(?i)\\s+(?:feat\\.?|featuring|ft\\.?)\\s+", options: .regularExpression) != nil {
                            flags.insert("joinedText")
                        }
                    }
                }
            }
            if idsByName.values.contains(where: { $0.count > 1 }) { flags.insert("conflictingIDs") }
            if namesByID.values.contains(where: { $0.count > 1 }) { flags.insert("conflictingNames") }
            if ArtistCredits.parse(runs: runs).isEmpty { flags.insert("noCredits") }
            return flags
        }
        let ambiguous: [(String, [[String: Any]], Set<String>)] = [
            ("same name different IDs", [linked("Artist", "UCfirst"), linked("Artist", "UCsecond")], ["conflictingIDs"]),
            ("different names same ID", [linked("Artist", "UCfirst"), linked("Other", "UCfirst")], ["conflictingNames"]),
            ("duplicate same ID", [linked("Artist", "UCfirst"), linked("Artist", "UCfirst")], []),
            ("case duplicate", [linked("Artist", "UCfirst"), linked("ARTIST", "UCfirst")], []),
            ("topic normalized", [linked("Artist", "UCfirst"), linked("Artist - Topic", "UCfirst")], []),
            ("plain credit", [plain("Artist")], ["unverifiedLink"]),
            ("plain joined credit", [plain("Artist feat. Other")], ["unverifiedLink", "joinedText"]),
            ("linked atomic band", [linked("Earth, Wind & Fire", "UCband")], []),
            ("unlinked release", [plain("Release Name")], ["unverifiedLink"]),
            ("album link only", [linked("Album", "MPREb_album")], ["noCredits"]),
            ("empty", [], ["noCredits"]),
            ("two distinct linked collaborators", [linked("JACKBOYS", "UCjack"), plain("&"), linked("Sheck Wes", "UCsheck")], [])
        ]
        for (name, runs, expected) in ambiguous {
            let actual = ambiguity(runs)
            precondition(actual == expected, "A3 ambiguity mismatch: \(name)")
            print("ALBUM_A3_AMBIGUITY case=\(name) flags=\(actual.sorted())")
        }
        print("ALBUM_A3_AMBIGUITY_PASS cases=\(ambiguous.count)")

        // S9.3.2.16: production audit API must preserve legacy parser output.
        for (name, runs, expected) in ambiguous {
            let audit = ArtistCredits.audit(runs: runs)
            precondition(audit.flags == expected, "Production audit flags mismatch: \(name)")
            precondition(audit.credits == ArtistCredits.parse(runs: runs), "Production audit changed credits: \(name)")
        }
        for (name, runs, expected) in parserFixtures {
            precondition(ArtistCredits.audit(runs: runs).credits == expected, "Production audit parser parity mismatch: \(name)")
        }
        print("ALBUM_A3_AUDIT_PARITY_PASS cases=\(ambiguous.count + parserFixtures.count)")






    }
}
