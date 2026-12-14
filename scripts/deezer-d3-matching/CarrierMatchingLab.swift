import Foundation

enum MatchingLabError: Error { case assertion(String) }
func check(_ value: Bool, _ message: String) throws {
    guard value else { throw MatchingLabError.assertion(message) }
}
func wanted(title: String = "GANG GANG", performers: [String] = ["JACKBOYS","Sheck Wes","Travis Scott"], album: String? = "JACKBOYS", duration: Int? = 240, isrc: String? = "USSM12503074", explicit: Bool? = true) -> CatalogueRecordingRequest {
    CatalogueRecordingRequest(catalogueID: "deezer:track:9", title: title, performers: performers, album: album, durationSeconds: duration, isrc: isrc, explicit: explicit)
}
func carrier(id: String = "AbCdEf12345", title: String = "GANG GANG", performers: [String] = ["JACKBOYS"], album: String? = "JACKBOYS", duration: Int? = 240, isrc: String? = "USSM12503074", explicit: Bool? = true, kind: CatalogueCarrierKind = .studioAudio) -> CatalogueCarrierCandidate {
    CatalogueCarrierCandidate(playbackID: id, title: title, performers: performers, album: album, durationSeconds: duration, isrc: isrc, explicit: explicit, kind: kind)
}
func rejected(_ request: CatalogueRecordingRequest, _ candidate: CatalogueCarrierCandidate, _ expected: CatalogueCarrierRejection) throws {
    guard case .failure(let actual) = CatalogueCarrierMatching.evaluate(request, candidate), actual == expected else {
        throw MatchingLabError.assertion("expected \(expected)")
    }
}
func accepted(_ request: CatalogueRecordingRequest, _ candidate: CatalogueCarrierCandidate) throws -> CatalogueAcceptedCarrier {
    try CatalogueCarrierMatching.evaluate(request, candidate).get()
}
@main struct CarrierMatchingLab {
    static func test(_ name: String, _ body: () throws -> Void) throws {
        try body()
        print("PASS \(name)")
    }
    static func main() {
        do {
            try test("separate catalogue and carrier IDs") {
                let r = try accepted(wanted(), carrier())
                try check(r.catalogueID == "deezer:track:9" && r.carrierID.playbackID == "AbCdEf12345" && r.exactISRC && r.matchedPrimary, "identity")
                let a = try accepted(wanted(), carrier(id: "addon:track:9", kind: .declaredAudio))
                try check(a.carrierID.playbackID == "addon:track:9" && a.catalogueID == r.catalogueID, "addon")
                for id in ["deezer:track:9","spotify:track:9","podcast:episode","pencari:track","jamendo:123","https://example.invalid/a","addon:https://example.invalid/a","bad","addon:"] {
                    try rejected(wanted(), carrier(id: id), .invalidCarrier)
                }
            }
            try test("studio audio is not a music video or unknown source") {
                for kind in [CatalogueCarrierKind.unknown,.video,.declaredAudio] {
                    try rejected(wanted(), carrier(kind: kind), .unverifiedAudio)
                }
                try rejected(wanted(), carrier(id: "qobuz:9", kind: .video), .unverifiedAudio)
            }
            try test("ISRC mismatch fails and exact code never bypasses metadata") {
                try rejected(wanted(), carrier(isrc: "USSM12503075"), .isrcMismatch)
                try rejected(wanted(), carrier(performers: ["Other"]), .performerMismatch)
                let r = try accepted(wanted(), carrier(isrc: "us-sm1-25-03074"))
                try check(r.exactISRC, "hyphenated")
                let missing = try accepted(wanted(), carrier(isrc: nil))
                try check(!missing.exactISRC, "missing is not exact")
            }
            try test("collaboration evidence is atomic and requires release and timing") {
                let r = try accepted(wanted(), carrier(performers: ["Sheck Wes - Topic"]))
                try check(!r.matchedPrimary, "secondary")
                _ = try accepted(wanted(), carrier(performers: ["Sheck Wes & Travis Scott"], duration: 245))
                try rejected(wanted(), carrier(performers: ["Sheck Wes"], duration: 246), .durationMismatch)
                try rejected(wanted(), carrier(performers: ["Sheck Wes"], album: nil), .missingCorroboration)
                try rejected(wanted(), carrier(performers: ["Sheck Wes","Unknown"]), .performerMismatch)
                try rejected(wanted(performers: ["Earth, Wind & Fire"]), carrier(performers: ["Earth"]), .performerMismatch)
                _ = try accepted(wanted(performers: ["Earth, Wind & Fire"]), carrier(performers: ["Earth, Wind & Fire"]))
            }
            try test("recording versions and exact title are checked") {
                try rejected(wanted(), carrier(title: "GANG GANG (Remix)"), .versionMismatch)
                try rejected(wanted(), carrier(title: "GANG GANG (Live)"), .versionMismatch)
                try rejected(wanted(), carrier(title: "Another Song"), .titleMismatch)
                _ = try accepted(wanted(), carrier(title: "GANG GANG (Official Audio)"))
            }
            try test("explicit evidence is not inferred from missing values") {
                try rejected(wanted(), carrier(explicit: false), .explicitMismatch)
                try rejected(wanted(), carrier(title: "GANG GANG (Clean)", explicit: nil), .explicitMismatch)
                _ = try accepted(wanted(explicit: nil), carrier(explicit: nil))
            }
            try test("release and duration boundaries") {
                try rejected(wanted(), carrier(album: "Other Album"), .releaseMismatch)
                try rejected(wanted(), carrier(duration: 249), .durationMismatch)
                _ = try accepted(wanted(), carrier(duration: 248))
                _ = try accepted(wanted(duration: nil), carrier(duration: nil))
                try rejected(wanted(album: nil, duration: nil), carrier(album: nil, duration: nil), .missingCorroboration)
                try rejected(wanted(), carrier(duration: -1), .durationMismatch)
            }
            try test("enriched Deezer evidence feeds neutral matcher without audio access") {
                let json = #"{"id":9,"title":"GANG GANG","duration":240,"explicit_lyrics":true,"isrc":"USSM12503074","artist":{"id":2,"name":"JACKBOYS"},"album":{"id":7,"title":"JACKBOYS"},"contributors":[{"id":3,"name":"Sheck Wes","role":"Featured"}]}"#
                let detail = try DeezerDetailParser.parse(DeezerTrackDetail.self, data: Data(json.utf8), expectedID: 9)
                let evidence = try DeezerRecordingEvidence(detail: detail, expectedID: 9)
                let result = try accepted(evidence.carrierRequest, carrier(performers: ["Sheck Wes"]))
                try check(result.catalogueID == evidence.catalogueID && !result.matchedPrimary, "bridge")
                try rejected(evidence.carrierRequest, carrier(performers: ["Uncredited"]), .performerMismatch)
            }
            print("D3.2 PASS: 8/8 cases")
        } catch {
            print("D3.2 FAIL: \(error)")
            exit(1)
        }
    }
}
