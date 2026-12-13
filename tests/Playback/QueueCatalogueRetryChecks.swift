import Foundation

enum SpotifyCatalogID {
    static func isSpotify(_ id: String) -> Bool { id.hasPrefix("spotify:") }
}
struct QueueRow { let videoId: String }

@main
struct QueueCatalogueRetryChecks {
    static func main() {
        let rows: [(String, Int?, String, Int, String?, Bool, Bool)] = [
            ("owned failure", 10, "spotify:A", 10, "spotify:A", false, true),
            ("no failure", nil, "spotify:A", 10, "spotify:A", false, false),
            ("stale generation", 9, "spotify:A", 10, "spotify:A", false, false),
            ("changed row", 10, "spotify:A", 10, "spotify:B", false, false),
            ("empty queue", 10, "spotify:A", 10, nil, false, false),
            ("still resolving", 10, "spotify:A", 10, "spotify:A", true, false),
            ("carrier not catalogue", 10, "carrier", 10, "carrier", false, false),
            ("ABA", 10, "spotify:A", 12, "spotify:A", false, false)
        ]
        for (name, failureGen, failureID, gen, row, resolving, expected) in rows {
            let sut = QueueRetryExtract()
            sut.failedCatalogueSelection = failureGen.map { ($0, failureID) }
            sut.playbackGeneration = gen
            sut.queueSongs = row.map { [QueueRow(videoId: $0)] } ?? []
            sut.isResolvingNext = resolving
            let owns = failureGen == gen && row == failureID
            precondition(sut.hasFailedCatalogueSelection == owns, "terminal ownership: \(name)")
            precondition(sut.retryUnresolvedCatalogueSelection() == expected, name)
            precondition(sut.retries == (expected ? 1 : 0), name)
            precondition(!sut.retryUnresolvedCatalogueSelection(), "duplicate retry: \(name)")
        }
        print("QUEUE_CATALOGUE_RETRY_PASS cases=\(rows.count)")
        print("QUEUE_CATALOGUE_ALIGNMENT_PASS cases=\(rows.count)")
    }
}
