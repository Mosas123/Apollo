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
    }
}
