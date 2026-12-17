import Foundation

// Real incident rows from device build 200, stripped of carrier IDs, URLs,
// request identifiers and transport data. Exact JACKBOYS details from #174.
private struct Row: Decodable {
    let title: String
    let artists: [String]
    let duration: Int?
    let isrc, album: String?
    let explicit: Bool?
}
private struct Candidate: Decodable {
    let provider: String
    let metadata: Row
    let reason: String?
}
private struct Incident: Decodable {
    let id: Int64
    let source: Row
    let candidates: [Candidate]
}

@main struct R8IncidentLab {
    private static func rejection(_ source: Row, _ c: Candidate,
                                  detail: DeezerRecordingEvidence? = nil) -> String? {
        let row = c.metadata
        let title = c.provider == "jio" ? TextMatch.decodeProviderEntities(row.title) : row.title
        let credits = c.provider == "jio" ? row.artists.map(TextMatch.decodeProviderEntities) : row.artists
        if let explicit = detail?.explicit ?? source.explicit,
           !MusicVersionPolicy.isCompatible(candidateTitle:title,requestedExplicit:explicit) { return "explicit" }
        return TextMatch.cataloguePlaybackRejection(
            wantedTitle:detail?.matchingTitle ?? source.title,
            wantedArtists:detail?.performers.map(\.name) ?? source.artists,
            wantedAlbum:detail?.album?.title ?? source.album,
            wantedDuration:detail?.durationSeconds ?? source.duration,
            wantedISRC:detail?.isrc ?? source.isrc,
            candidateTitle:title,candidateArtists:credits,candidateAlbum:row.album,
            candidateDuration:row.duration,candidateISRC:row.isrc,
            candidateCreditsAreAtomic:c.provider == "jio",requiresTiming:c.provider == "jio")
    }

    static func main() throws {
        let data = try Data(contentsOf: URL(fileURLWithPath:CommandLine.arguments[1]))
        let incidents = try JSONDecoder().decode([Incident].self,from:data)
        guard let raw = try JSONSerialization.jsonObject(with:data) as? [[String:Any]],
              raw.count == incidents.count, incidents.count == 10 else { fatalError("incident fixture invalid") }
        var detailed = 0
        var total = 0
        var recovered = 0
        for (incident, payload) in zip(incidents,raw) {
            let detail: Support?
            if let item = payload["detail"] {
                let bytes = try JSONSerialization.data(withJSONObject:item)
                let parsed = try DeezerDetailParser.parse(DeezerTrackDetail.self,data:bytes,expectedID:incident.id)
                let evidence = try DeezerRecordingEvidence(detail:parsed,expectedID:incident.id)
                detail = Support(evidence:evidence)
                detailed += 1
                precondition(evidence.catalogueID == "deezer:track:\(incident.id)")
                precondition(evidence.isrc == incident.source.isrc && evidence.durationSeconds == incident.source.duration)
            } else { detail = nil }
            var baselineEligible = 0
            var detailedEligible = 0
            for c in incident.candidates {
                total += 1
                let before = rejection(incident.source,c)
                let after = if let detail { rejection(incident.source,c,detail:detail.evidence) } else { before }
                if before == nil { baselineEligible += 1 }
                if after == nil { detailedEligible += 1 }
                // Test observed runtime decisions for central-matcher-only rows.
                // Provider-specific wrapper behavior remains separate evidence.
                print("R8_ROW id=\(incident.id) provider=\(c.provider) captured=\(c.reason ?? "eligible") baseline=\(before ?? "eligible") detail=\(detail == nil ? "notCaptured" : after ?? "eligible")")
            }
            if detail != nil {
                if [841897062,841897072,841897092,841897102,841897112,3640140922,3640140952].contains(incident.id) {
                    precondition(baselineEligible == 0 && detailedEligible > 0,"credit projection did not recover \(incident.id)")
                    recovered += 1
                }
                if incident.id == 841897072 { precondition(detailedEligible == 6, "redundant compound credit must be accepted") }
                if incident.id == 3640140942 {
                    precondition(detailedEligible > 0, "Berghain full credits must match")
                    recovered += 1
                }
                if incident.id == 841897112 {
                    let wrong = Candidate(provider:"jio",metadata:Row(title:"GATTI",artists:["Other Artist"],duration:181,isrc:incident.source.isrc,album:"JACKBOYS",explicit:true),reason:nil)
                    let solo = Candidate(provider:"jio",metadata:Row(title:"GATTI",artists:["JACKBOYS"],duration:181,isrc:incident.source.isrc,album:"JACKBOYS",explicit:true),reason:nil)
                    let live = Candidate(provider:"jio",metadata:Row(title:"GATTI (Live)",artists:detail!.evidence.performers.map(\.name),duration:181,isrc:incident.source.isrc,album:"JACKBOYS",explicit:true),reason:nil)
                    precondition(rejection(incident.source,wrong,detail:detail!.evidence) != nil)
                    precondition(rejection(incident.source,solo,detail:detail!.evidence) != nil)
                    precondition(rejection(incident.source,live,detail:detail!.evidence) != nil)
                }
                if incident.id == 841897052 {
                    precondition(baselineEligible > 0 && detailedEligible > 0,"JACKBOYS identity must remain eligible")
                }
                if incident.id == 841897042 {
                    precondition(detailedEligible == 3, "remix evidence must admit two addon rows and one Jio row, never the unlabeled edition")
                    let artists = detail!.evidence.performers.map(\.name)
                    func check(_ title: String, _ credits: [String], accepted: Bool) {
                        let observed = Candidate(provider:"jio",metadata:Row(title:title,artists:credits,duration:244,isrc:incident.source.isrc,album:nil,explicit:true),reason:nil)
                        precondition((rejection(incident.source,observed,detail:detail!.evidence) == nil) == accepted, "unexpected edition/credit decision: \(title)")
                    }
                    check("HIGHEST IN THE ROOM (REMIX) (feat. ROSALÍA & Lil Baby)", artists, accepted:true)
                    check("HIGHEST IN THE ROOM (REMIX)", artists + ["ROSALÍA & Lil Baby"], accepted:true)
                    check("HIGHEST IN THE ROOM (REMIX)", ["Travis Scott","ROSALÍA & Lil Baby"], accepted:false)
                    check("HIGHEST IN THE ROOM (REMIX)", artists + ["ROSALÍA & Other Artist"], accepted:false)
                    check("HIGHEST IN THE ROOM (Extended Remix)", artists, accepted:false)
                    check("HIGHEST IN THE ROOM (Named Remix)", artists, accepted:false)
                    check("HIGHEST IN THE ROOM", artists, accepted:false)
                    check("HIGHEST IN THE ROOM (REMIX) (Live)", artists, accepted:false)
                    precondition(TextMatch.catalogueCollaborationQuery(title:incident.source.title,artists:incident.source.artists) == nil)
                    recovered += 1
                }
            } else {
                precondition(incident.candidates.contains { rejection(incident.source,$0) == "performer" })
            }
            print("R8_INCIDENT id=\(incident.id) candidates=\(incident.candidates.count) baselineEligible=\(baselineEligible) detailEligible=\(detail == nil ? -1 : detailedEligible) detailCredits=\(detail?.evidence.performers.count ?? 0)")
        }
        precondition(detailed == 10 && recovered == 9 && total == 39, "fixture count drift")
        print("R8_INCIDENT_ROOT_PASS tracks=10 detailed=10 recoveredControls=9 metadataOnly=true")
    }
    private struct Support { let evidence: DeezerRecordingEvidence }
}
