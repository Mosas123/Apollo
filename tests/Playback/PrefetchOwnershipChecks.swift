import Foundation

@main
struct PrefetchOwnershipChecks {
    static func main() {
        var checks = 0
        for id: String? in [nil, "selected", "other"] {
            for generation in [9, 10, 11] {
                for cancelled in [false, true] {
                    let actual = PlaybackPrefetchPolicy.ownsSelection(
                        expectedID: "selected", expectedGeneration: 10,
                        currentID: id, currentGeneration: generation,
                        cancelled: cancelled)
                    precondition(actual == (id == "selected" && generation == 10 && !cancelled))
                    checks += 1
                }
            }
        }
        let cases: [([String], Bool)] = [
            ([], false), (["other"], false),
            (["catalog"], true), (["source"], true),
            (["other", "catalog"], true), (["source", "other"], true),
            (["catalog", "source"], true), (["other", "another"], false)
        ]
        for (ids, expected) in cases {
            precondition(PlaybackPrefetchPolicy.containsTarget(
                upcomingIDs: ids, catalogID: "catalog", sourceID: "source") == expected)
            checks += 1
        }
        print("PREFETCH_OWNERSHIP_PASS checks=\(checks)")
    }
}
