import Foundation

/// Pure checks of Apollo Brain policies. Run by scripts/test-brain.sh.
@main
struct BrainChecks {
    static func main() {
        secretTapsFlipDeveloperMode()
        print("Brain checks passed")
    }

    static func secretTapsFlipDeveloperMode() {
        let start = Date(timeIntervalSince1970: 0)
        var counter = SecretTapCounter()
        for index in 0..<6 {
            precondition(!counter.tap(at: start.addingTimeInterval(Double(index))), "six taps are not enough")
        }
        precondition(counter.tap(at: start.addingTimeInterval(6)), "the seventh quick tap flips it")
        precondition(counter.taps == 0, "the count restarts")

        // A long pause starts over.
        var slow = SecretTapCounter()
        for index in 0..<6 {
            _ = slow.tap(at: start.addingTimeInterval(Double(index)))
        }
        precondition(!slow.tap(at: start.addingTimeInterval(20)), "a pause resets the sequence")
        precondition(slow.taps == 1)
    }
}
