import Foundation

@main
struct QueuePositionChecks {
    typealias Identity = QueuePositionPolicy.Identity

    static func main() {
        let a = Identity(videoID: "a", catalogID: nil)
        let b = Identity(videoID: "b", catalogID: nil)
        let spotify = Identity(videoID: "spotify", catalogID: nil)
        let carrier = Identity(videoID: "youtube", catalogID: "spotify")
        let original = [a, b, a, spotify]
        let permutations = permutationsOf(Array(original.indices))
        var checks = 0
        for order in permutations {
            var current = order.map { original[$0] }
            precondition(QueuePositionPolicy.validates(positions: order, current: current, original: original))
            checks += 1
            current[order.firstIndex(of: 3)!] = carrier
            precondition(QueuePositionPolicy.validates(positions: order, current: current, original: original))
            checks += 1
            for next in permutations {
                let expected = next.map { order[$0] }
                precondition(QueuePositionPolicy.remap(positions: order, order: next) == expected)
                precondition(QueuePositionPolicy.validates(positions: expected, current: next.map { current[$0] }, original: original))
                checks += 2
            }
        }
        for invalid in [[0, 0, 2, 3], [0, 1, 2, 4], [-1, 1, 2, 3], [0, 1, 2], [0, 1, 2, 3, 4]] {
            precondition(!QueuePositionPolicy.validates(positions: invalid, current: original, original: original))
            precondition(QueuePositionPolicy.remap(positions: [0, 1, 2, 3], order: invalid) == nil)
            checks += 2
        }
        precondition(!QueuePositionPolicy.validates(positions: [0, 1, 2, 3], current: [b, a, a, spotify], original: original))
        precondition(!QueuePositionPolicy.validates(positions: [0, 1, 2, 3], current: [a, b, a], original: original))
        checks += 2
        print("QUEUE_POSITION_PASS checks=\(checks)")
    }

    static func permutationsOf(_ values: [Int]) -> [[Int]] {
        if values.isEmpty { return [[]] }
        return values.indices.flatMap { index -> [[Int]] in
            var rest = values
            let first = rest.remove(at: index)
            return permutationsOf(rest).map { [first] + $0 }
        }
    }
}
