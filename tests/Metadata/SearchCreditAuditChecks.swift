import Foundation

@main
struct SearchCreditAuditChecks {
    static func main() {
        func plain(_ text: String) -> [String: Any] { ["text": text] }
        func linked(_ text: String, _ id: String) -> [String: Any] {
            ["text": text, "navigationEndpoint": ["browseEndpoint": ["browseId": id]]]
        }
        func row(_ runs: [[String: Any]]) -> [String: Any] {
            let column: [String: Any] = ["musicResponsiveListItemFlexColumnRenderer": ["text": ["runs": runs]]]
            return ["musicResponsiveListItemRenderer": ["flexColumns": [column, column]]]
        }
        func section(_ items: [[String: Any]], key: String = "musicShelfRenderer") -> [String: Any] {
            [key: ["contents": items]]
        }
        func payload(_ sections: [[String: Any]], tabbed: Bool = false) -> [String: Any] {
            let list: [String: Any] = ["sectionListRenderer": ["contents": sections]]
            if tabbed {
                return ["contents": ["tabbedSearchResultsRenderer": ["tabs": [["tabRenderer": ["content": list]]]]]]
            }
            return ["contents": list]
        }
        let good = row([linked("Artist", "UCartist")])
        let unknown = row([plain("Private artist")])
        let conflict = row([linked("Artist", "UCone"), linked("Artist", "UCtwo")])
        let oversized = row(Array(repeating: plain("Artist"), count: 65))
        let cases: [(String, [String: Any], String)] = [
            ("missing contents", [:], "rows:0"),
            ("empty sections", payload([]), "rows:0"),
            ("clean linked", payload([section([good])]), "rows:1"),
            ("unverified", payload([section([unknown])]), "rows:1,unverifiedLink:1"),
            ("conflict", payload([section([conflict])]), "rows:1,conflictingIDs:1"),
            ("empty runs", payload([section([row([])])]), "rows:1,noCredits:1"),
            ("oversized", payload([section([oversized])]), "rows:1,oversizedByline:1"),
            ("64 runs", payload([section([row(Array(repeating: plain("Artist"), count: 64))])]), "rows:1,unverifiedLink:1"),
            ("tabbed", payload([section([unknown])], tabbed: true), "rows:1,unverifiedLink:1"),
            ("card shelf", payload([section([good], key: "musicCardShelfRenderer")]), "rows:1"),
            ("fallback shelf", payload([section([good], key: "itemSectionRenderer")]), "rows:1"),
            ("malformed row", payload([section([["other": true]])]), "rows:0"),
            ("row cap", payload([section(Array(repeating: unknown, count: 129))]), "rows:128,unverifiedLink:128"),
            ("global row cap", payload([section(Array(repeating: good, count: 128)), section([unknown])]), "rows:128"),
            ("section cap", payload(Array(repeating: section([good]), count: 32) + [section([unknown])]), "rows:32"),
            ("aggregated sorted flags", payload([section([unknown, conflict, unknown])]), "rows:3,conflictingIDs:1,unverifiedLink:2")
        ]
        for (name, json, expected) in cases {
            let actual = SearchParser.creditAuditSummary(from: json)
            precondition(actual == expected, "Search audit mismatch: \(name): \(actual)")
            precondition(!actual.contains("Private artist") && !actual.contains("UCartist"), "Raw credit leaked")
        }
        print("SEARCH_CREDIT_AUDIT_PASS cases=\(cases.count)")
    }
}
