import Foundation

/// Internal candidate role used by the 12-track arc. It is not a user-facing
/// category and there is no random flavour mixer anymore.
enum StationIntent: String, Sendable, CaseIterable {
    case familiar
    case popular
    case discover
    case deepCuts
    case genre
    case romance
    case party
}
