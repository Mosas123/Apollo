import Foundation

private enum AdapterError: Error { case unexpectedRequest }
private let detail = #"{"id":841897052,"title":"JACKBOYS","title_version":"","duration":46,"isrc":"USSM11915312","explicit_lyrics":true,"readable":true,"artist":{"id":249619382,"name":"Jackboys"},"contributors":[{"id":249619382,"name":"Jackboys","role":"Main"}],"album":{"id":124362732,"title":"JACKBOYS"}}"#

private func check(_ name: String, _ result: Bool) {
    guard result else { fatalError("FAIL \(name)") }
    print("PASS \(name)")
}

private func evidence(_ raw: String) throws -> DeezerRecordingEvidence {
    let detail = try DeezerDetailParser.parse(DeezerTrackDetail.self, data: Data(raw.utf8), expectedID: 841897052)
    return try DeezerRecordingEvidence(detail: detail, expectedID: 841897052)
}

@main private struct DeezerArtistIdentityLab {
    static func main() async throws {
        if CommandLine.arguments.contains("--live-apple") {
            try await runLiveAppleReleaseCapture()
            return
        }
        let catalogue = DeezerUnifiedCatalogue { request in
            guard request.url?.path == "/track/841897052" else { throw AdapterError.unexpectedRequest }
            return DeezerHTTPPayload(status: 200, mimeType: "application/json", body: Data(detail.utf8))
        }
        let loader = DeezerRecordingEvidenceLoader(catalogue: catalogue)
        let selected = try await loader.load(trackID:841897052)
        let native = selected.artistIdentityRecording
        check("exact native track sole credit projection",
              native?.artistID == 249619382 && native?.albumID == 124362732 &&
              native?.isrc == "USSM11915312" && native?.durationMS == 46000 && native?.title == "JACKBOYS")
        let missing = try evidence(detail.replacingOccurrences(of: #","contributors":[{"id":249619382,"name":"Jackboys","role":"Main"}]"#, with: ""))
        check("missing contributor rows abstain", missing.artistIdentityRecording == nil)
        let guest = try evidence(detail.replacingOccurrences(of: #"{"id":249619382,"name":"Jackboys","role":"Main"}"#,
                                                             with: #"{"id":249619382,"name":"Jackboys","role":"Main"},{"id":3,"name":"Guest","role":"Featured"}"#))
        check("collaboration cannot become sole witness", guest.artistIdentityRecording == nil)
        let unknownRole = try evidence(detail.replacingOccurrences(of: #""role":"Main""#, with: #""role":"Unknown""#))
        check("unknown role abstains", unknownRole.artistIdentityRecording == nil)
        let unknownDuration = try evidence(detail.replacingOccurrences(of: #","duration":46"#, with: ""))
        check("missing duration abstains", unknownDuration.artistIdentityRecording == nil)
        try runReleaseIdentityChecks()
        try await runReleaseAssemblyChecks()
        try await runAppleReleaseChecks()
        try runRecordingIdentityChecks()
        try await runRecordingAssemblyChecks()
    }
}
