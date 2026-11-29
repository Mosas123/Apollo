import Foundation

/// Shape of the first 12 tracks. After that the mixer takes over.
struct RadioArcSlot: Equatable, Sendable {
    let intents: [StationIntent]
}

enum RadioArcPolicy {
    static func slots(offset: Int, limit: Int, tuning: RadioTuning) -> [RadioArcSlot?] {
        (0..<limit).map { index in
            let position = offset + index
            switch position {
            case 0...1:
                return RadioArcSlot(intents: [.familiar, .deepCuts, .genre])
            case 2...5:
                var intents: [StationIntent] = [.popular, .genre, .familiar, .deepCuts]
                if tuning.discovery > 0.7 { intents.append(.discover) }
                return RadioArcSlot(intents: intents)
            case 6...8:
                return RadioArcSlot(intents: [.discover, .genre, .familiar])
            case 9...11:
                return RadioArcSlot(intents: [.discover, .popular, .deepCuts, .genre])
            default:
                return nil
            }
        }
    }
}
