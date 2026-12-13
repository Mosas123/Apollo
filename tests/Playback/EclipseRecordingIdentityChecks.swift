import Foundation

@main
struct EclipseRecordingIdentityChecks {
    static func main() {
        let rows: [(String?, String?)] = [
            ("USRC11903813", "USRC11903813"),
            ("usrc11903813", "USRC11903813"),
            ("US-RC1-19-03813", "USRC11903813"),
            (" us-rc1-19-03813\n", "USRC11903813"),
            ("GB-A1B-24-00001", "GBA1B2400001"),
            (nil, nil), ("", nil), (" ", nil),
            ("1SRC11903813", nil),
            ("USRCX190381X", nil),
            ("USRC1190381", nil),
            ("USRC119038130", nil),
            ("US-RC119-03813", nil),
            ("US RC11903813", nil),
            ("USRC1190381５", nil),
            ("UßRC11903813", nil),
            ("USRC11903813?", nil)
        ]
        for (input, expected) in rows {
            precondition(EclipseRecordingIdentity.normalizedISRC(input) == expected)
        }
        print("ECLIPSE_ISRC_NORMALIZATION_PASS cases=\(rows.count)")
        let pairs: [(String?, String?, Bool)] = [
            ("USRC11903813", "USRC11903813", true),
            ("us-rc1-19-03813", "USRC11903813", true),
            ("USRC11903813", "USRC11903814", false),
            ("USRC11903813", nil, true),
            (nil, "USRC11903813", true),
            (nil, nil, true),
            ("invalid", "USRC11903813", true),
            ("USRC11903813", "invalid", true)
        ]
        for (wanted, candidate, expected) in pairs {
            precondition(EclipseRecordingIdentity.allowsCandidate(wanted: wanted, candidate: candidate) == expected)
        }
        let key = EclipseRecordingIdentity.cacheComponent("USRC11903813")
        precondition(key == EclipseRecordingIdentity.cacheComponent("us-rc1-19-03813"))
        precondition(key != EclipseRecordingIdentity.cacheComponent("USRC11903814"))
        precondition(key != EclipseRecordingIdentity.cacheComponent(nil))
        precondition(EclipseRecordingIdentity.cacheComponent(nil) == EclipseRecordingIdentity.cacheComponent("invalid"))
        print("ECLIPSE_ISRC_MATCH_CACHE_PASS cases=\(pairs.count + 4)")
    }
}
