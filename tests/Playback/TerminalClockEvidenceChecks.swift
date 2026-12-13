import Foundation

@main
struct TerminalClockEvidenceChecks {
    static func main() {
        let rows: [(Double, Double, Double, Double, Bool)] = [
            (162.786, 183.685, 183.685, 183.685, true),
            (182.5, 183.685, 210, 183.685, false),
            (162.786, 183.685, 162.786, 183.685, true),
            (162.786, 0, 183.685, 183.685, true),
            (162.786, .nan, 183.685, 183.685, true),
            (162.786, .infinity, 183.685, 183.685, true),
            (162.786, -1, 183.685, 183.685, true),
            (162.786, 0, 0, 0, false),
            (.nan, 183.685, 183.685, 183.685, false),
            (-1, 183.685, 183.685, 183.685, false),
            (162.786, 162.786, 183.685, 162.786, false),
            (25, 25, 180, 25, false)
        ]
        for (position, media, published, expectedDuration, early) in rows {
            let sample = PlaybackEndEvidence.Sample(position: position,
                mediaDuration: media, publishedDuration: published)
            precondition(sample.expectedDuration == expectedDuration)
            precondition(sample.isMateriallyEarly == early)
        }
        print("EOF_TERMINAL_CLOCK_PASS cases=\(rows.count)")
        for (position, media, published, _, early) in rows {
            let sample = PlaybackEndEvidence.Sample(position: position,
                mediaDuration: media, publishedDuration: published)
            precondition(PlaybackEndEvidence.shouldRecordCompletion(sample: sample) == !early)
        }
        precondition(PlaybackEndEvidence.shouldRecordCompletion(sample: nil))
        print("EOF_COMPLETION_POLICY_PASS cases=\(rows.count + 1)")
    }
}
