import Foundation

@main
struct PM01CaptureChecks {
    static func main() throws {
        precondition(PM01Capture.trace("deezer:track:3818963601", .youtube, .search) != nil)
        for id in ["841897042","841897052","841897062","841897072","841897092","841897102","841897112",
                   "64501104","686071602","686087472","13192526","686087482","687809822","429988262"] {
            precondition(PM01Capture.trace("deezer:track:" + id, .addon, .handoff) != nil)
        }
        for id in ["42","3640140922","3640140942","3640140952","88374145","978430292","99978438"] {
            precondition(PM01Capture.trace("deezer:track:" + id, .youtube, .search) != nil)
        }
        for bad in ["deezer:album:42","deezer:track:0","deezer:track:","deezer:track:12/34","deezer:track:٤٢","deezer:track:12345678901234567890","deezer:track:9999999999999999999","https://example.com","youtube:track:42"] {
            precondition(PM01Capture.trace(bad, .addon, .search) == nil)
        }
        precondition(PM01Capture.trace(nil, .addon, .search) == nil)
        precondition(PM01Capture.text("https://example.com?token=secret") == nil)
        precondition(PM01Capture.text("Bearer secret") == nil)
        precondition(PM01Capture.text("cookie=secret") == nil)
        precondition(PM01Capture.text(String(repeating: "x", count: 300))?.count == 160)
        precondition(PM01Capture.text("one\ntwo") == "onetwo")
        precondition(PM01Capture.isrc("US-RC1-26-12345") == "USRC12612345")
        precondition(PM01Capture.isrc("secret") == nil)
        precondition(PM01Capture.duration("3:29") == 209)
        precondition(PM01Capture.duration(Double.infinity) == nil)
        precondition(PM01Capture.duration("99999999:00") == nil)
        precondition(PM01Capture.publicID("DXO288FnB-A", provider: .youtube) == "DXO288FnB-A")
        precondition(PM01Capture.publicID("https://example.com", provider: .jio) == nil)
        precondition(PM01Capture.publicID("private-installation", provider: .addon) == nil)

        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("capture.jsonl")
        let store = PM01CaptureStore(url: file, byteLimit: 4096, eventLimit: 2)
        let a = store.opaqueID(installation: "private-installation", id: "secret-id")
        let b = store.opaqueID(installation: "private-installation", id: "secret-id")
        let c = store.opaqueID(installation: "different-private-installation", id: "secret-id")
        precondition(a == b && a != c && a == "addon-row-1")
        let metadata = PM01Capture.Metadata(id: a, title: "Track", artists: ["Artist"],
            creditForm: "parsedFlattened", album: "https://example.com?token=secret", duration: 209,
            isHiRes: true, isAtmos: false, isAtmosOnly: false, metadataConflicts: ["isrc","secret"])
        precondition(metadata.album == nil && metadata.truncated)
        let trace = PM01Capture.trace("deezer:track:3818963601", .addon, .search)!
        let current = PM01Capture.$current.withValue(trace) { PM01Capture.current?.id }
        precondition(current == trace.id && PM01Capture.current == nil)
        let offer = PM01Capture.StreamEvidence(requestedQuality: "high", declaredTier: "High", bitrate: 320000,
            sampleRateHz: 44100, bitDepth: 16, isHiRes: false, isAtmos: false, isEncrypted: false)
        let row = PM01Capture.Row(0, metadata, reason: "quality", eligible: false,
            identityEligible: true, qualityReason: "hiResDisabled", stream: offer)
        precondition(metadata.metadataConflicts == ["isrc"])
        let event = PM01Capture.Event(build: "test", canonicalID: trace.canonicalID, requestID: trace.id,
            provider: .addon, stage: .search, phase: .parsed, queryIndex: 0, status: .returned,
            elapsedMs: 1, source: nil, rows: [row], totalRows: 1, truncated: true)
        for _ in 0..<8 { store.submit(event) }
        store.flushForTesting()
        let data = try Data(contentsOf: file)
        precondition(data.count <= 4096)
        let output = String(decoding: data, as: UTF8.self)
        precondition(!output.contains("secret") && !output.contains("private-installation") && !output.contains("https:"))
        let lines = output.split(separator: "\n")
        precondition(lines.count == 3)
        let decoded = try JSONDecoder().decode(PM01Capture.Event.self, from: Data(lines[0].utf8))
        precondition(decoded.rows.first?.identityEligible == true && decoded.rows.first?.qualityReason == "hiResDisabled")
        precondition(decoded.rows.first?.metadata.isHiRes == true && decoded.rows.first?.stream?.bitrate == 320000)
        let marker = try JSONSerialization.jsonObject(with: Data(lines[2].utf8)) as? [String: Any]
        precondition(marker?["status"] as? String == "captureLimitReached")
        for line in lines { _ = try JSONSerialization.jsonObject(with: Data(line.utf8)) }
        let restricted = PM01CaptureStore(url: root.appendingPathComponent("unauthorized.jsonl"))
        let other = PM01Capture.Event(build: "test", canonicalID: "deezer:album:42", requestID: "test",
            provider: .addon, stage: .search, phase: .parsed, queryIndex: nil, status: .returned,
            elapsedMs: 0, source: nil, rows: [], totalRows: 0, truncated: false)
        restricted.submit(other)
        restricted.flushForTesting()
        precondition(!FileManager.default.fileExists(atPath: root.appendingPathComponent("unauthorized.jsonl").path))
        let expandedFile = root.appendingPathComponent("expanded.jsonl")
        let expanded = PM01CaptureStore(url: expandedFile)
        let porcelain = PM01Capture.Event(build: "test", canonicalID: "deezer:track:3640140922", requestID: "test",
            provider: .addon, stage: .search, phase: .parsed, queryIndex: nil, status: .returned,
            elapsedMs: 0, source: nil, rows: [row], totalRows: 1, truncated: false)
        expanded.submit(porcelain)
        expanded.flushForTesting()
        precondition(FileManager.default.fileExists(atPath: expandedFile.path))
        print("PM01_CAPTURE_CHECKS_PASS anyCanonicalTrack=true localOnly=true cap=true sanitized=true qualityEvidence=true")
    }
}
