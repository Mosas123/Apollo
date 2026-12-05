import Foundation
@main struct ProbeChecks {
    static func main() {
        var n = 0
        let entry = ConfirmedSourceHistory.Entry(identity: "track", provider: "qobuz", quality: .cd)
        var owner = SourceCandidateOwner()
        let url = "https://example.com/audio"
        let a = owner.issue(entry: entry, url: url)!
        let b = owner.issue(entry: entry, url: url)!
        precondition(a != b); n += 1
        precondition(owner.receipt(for: a, intent: 1, currentIntent: 1, checkedAt: 1, reachable: true, cancelled: false) == nil); n += 1
        for intent in [1,2] {
            for reachable in [false,true] {
                for cancelled in [false,true] {
                    for time in [-1.0,0,1,Double.nan,Double.infinity] {
                        let receipt = owner.receipt(for: b, intent: intent, currentIntent: 1, checkedAt: time, reachable: reachable, cancelled: cancelled)
                        precondition((receipt != nil) == (intent == 1 && reachable && !cancelled && time.isFinite && time >= 0)); n += 1
                    }
                }
            }
        }
        owner.invalidate()
        precondition(owner.receipt(for: b, intent: 1, currentIntent: 1, checkedAt: 1, reachable: true, cancelled: false) == nil); n += 1
        for raw in ["http://example.com", "file:///tmp/audio", "https://user:pass@example.com", "https://example.com:8080", "", "https://example.com"] {
            precondition((StrictSourceProbe.validURL(raw) != nil) == (raw == "https://example.com")); n += 1
        }
        for status in [200,206,302,400] {
            for type in [nil,"audio/flac","text/html","application/json","application/octet-stream","video/mp4"] as [String?] {
                for range in [nil,"bytes 0-1/2","bytes 0-1/12345","bytes 0-1/*","bytes 1-2/5","bytes 0-1/1","bytes 0-1/+2"] as [String?] {
                    for encoding in [nil,"identity","gzip"] as [String?] {
                        for count in [0,1,2,3] {
                            let expected = status == 206 && ["audio/flac","application/octet-stream","video/mp4"].contains(type ?? "") && ["bytes 0-1/2","bytes 0-1/12345"].contains(range ?? "") && (encoding == nil || encoding == "identity") && count == 2
                            precondition(StrictSourceProbe.accepts(status: status, type: type, range: range, encoding: encoding, count: count) == expected); n += 1
                        }
                    }
                }
            }
        }
        print("STRICT_SOURCE_PROBE_PASS cases=\(n)")
    }
}
