import Foundation

/// Coarse mood inferred from artist tags. It prevents the first tracks of a
/// station from jumping from a ballad to a party track (or the reverse).
enum RadioMood: String, Sendable {
    case calm
    case energetic
    case neutral

    static func from(tags: [String]) -> RadioMood {
        let words = tags.map { $0.lowercased() }
        let energetic = ["party", "dance", "club", "edm", "upbeat", "energetic", "reggaeton", "trap", "house", "techno"]
        let calm = ["ballad", "romantic", "romance", "chill", "acoustic", "sad", "ambient", "slow", "soft"]
        let energeticHits = words.filter { word in energetic.contains { word.contains($0) } }.count
        let calmHits = words.filter { word in calm.contains { word.contains($0) } }.count
        if energeticHits > calmHits { return .energetic }
        if calmHits > energeticHits { return .calm }
        return .neutral
    }
}
