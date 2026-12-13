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
        let queries: [(Int?, String?, String?, String?)] = [
            (180, "us-rc1-19-03813", "180000", "USRC11903813"),
            (nil, nil, nil, nil),
            (0, "invalid", nil, nil),
            (-1, "USRC11903813", nil, "USRC11903813"),
            (Int.max, nil, nil, nil),
            (1, "GB-A1B-24-00001", "1000", "GBA1B2400001")
        ]
        for (duration, code, expectedDuration, expectedCode) in queries {
            let items = EclipseRecordingIdentity.resolveQuery(
                title: "A & B", artist: "C + D", durationSeconds: duration, isrc: code
            )
            precondition(items.count == 2 + (expectedDuration == nil ? 0 : 1) + (expectedCode == nil ? 0 : 1))
            var components = URLComponents(string: "https://example.invalid/private/resolve")!
            components.queryItems = items
            let decoded = URLComponents(url: components.url!, resolvingAgainstBaseURL: false)!.queryItems!
            let values = Dictionary(uniqueKeysWithValues: decoded.map { ($0.name, $0.value ?? "") })
            precondition(values["title"] == "A & B" && values["artist"] == "C + D")
            precondition(values["durationMs"] == expectedDuration && values["isrc"] == expectedCode)
        }
        print("ECLIPSE_ISRC_RESOLVE_QUERY_PASS cases=\(queries.count)")
        let statuses = [200, 204, 400, 401, 403, 404, 408, 422, 429, 500, 503]
        var retryChecks = 0
        for status in statuses {
            for code in [Optional("USRC11903813"), nil, Optional("invalid")] {
                for cancelled in [false, true] {
                    let expected = !cancelled && code == "USRC11903813" && (status == 400 || status == 422)
                    precondition(EclipseRecordingIdentity.allowsLegacyResolveRetry(
                        isrc: code, status: status, cancelled: cancelled
                    ) == expected)
                    retryChecks += 1
                }
            }
        }
        print("ECLIPSE_LEGACY_RESOLVE_RETRY_PASS cases=\(retryChecks)")
        let identities: [(String, String, String, String, Bool)] = [
            ("track:1", "track", "track:1", "track", false),
            ("track:2", "track", "track:1", "track", true),
            ("track:1", "music", "track:1", "track", true),
            ("TRACK:1", "track", "track:1", "track", true),
            ("a%3Ab", "track", "a:b", "track", true),
            ("a/b", "track", "a%2Fb", "track", true)
        ]
        for (id, type, previousID, previousType, expected) in identities {
            precondition(EclipseRecordingIdentity.isDifferentStreamIdentity(
                candidateID: id, candidateType: type, attemptedID: previousID, attemptedType: previousType
            ) == expected)
        }
        print("ECLIPSE_AAC_FALLBACK_IDENTITY_PASS cases=\(identities.count)")
        let lookupReplies: [(String, String?)] = [
            (#"{"trackId":"track:123"}"#, "track:123"),
            (#"{"id":"track:123"}"#, "track:123"),
            (#"{"trackId":"track:123","id":"track:123"}"#, "track:123"),
            (#"{"trackId":"a","id":"b"}"#, nil),
            (#"{"trackId":null}"#, nil),
            (#"{"trackId":null,"id":"a"}"#, nil),
            (#"{"trackId":123}"#, nil),
            (#"{"id":true}"#, nil),
            (#"{"trackId":""}"#, nil),
            (#"{"trackId":"  "}"#, nil),
            (#"{"trackId":"a%3Ab/c?#"}"#, "a%3Ab/c?#"),
            (#"{"item":{"id":"a"}}"#, nil),
            (#"[]"#, nil),
            (#"{"id":"a","trackId":false}"#, nil),
            ("not JSON", nil)
        ]
        for (json, expected) in lookupReplies {
            precondition(EclipseRecordingIdentity.lookupTrackID(data: Data(json.utf8)) == expected)
        }
        print("ECLIPSE_ISRC_LOOKUP_REPLY_PASS cases=\(lookupReplies.count)")
        let lookupCases: [(String?, [String?], Bool)] = [
            (nil, [nil, nil], false),
            ("invalid", [nil, nil], false),
            ("USABC2400001", [], false),
            ("USABC2400001", [nil], false),
            ("USABC2400001", [nil, nil], true),
            ("USABC2400001", ["invalid", nil], true),
            ("USABC2400001", ["us-abc-24-00001", nil], false),
            ("USABC2400001", [nil, "USABC2400001", nil], false)
        ]
        for (wanted, codes, expected) in lookupCases {
            precondition(EclipseRecordingIdentity.shouldLookupRecordingID(wanted: wanted, candidateCodes: codes) == expected)
        }
        let corroboration: [(String?, String, Bool, Bool)] = [
            ("a", "a", true, true),
            ("a", "a", false, false),
            ("a", "b", true, false),
            (nil, "a", true, false),
            ("a%3Ab", "a:b", true, false),
            ("A", "a", true, false)
        ]
        for (lookup, candidate, verified, expected) in corroboration {
            precondition(EclipseRecordingIdentity.corroboratesLookupID(lookup, candidateID: candidate, verified: verified) == expected)
        }
        print("ECLIPSE_ISRC_CORROBORATION_PASS cases=\(lookupCases.count + corroboration.count)")
    }
}
