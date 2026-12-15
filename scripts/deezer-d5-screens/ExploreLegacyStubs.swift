import Foundation

// Only the unrelated legacy dependencies are replaced. The tested observable
// ExploreViewModel is copied verbatim except its unused ApolloTube import.
@MainActor enum ExploreLegacyProbe {
    static var calls = 0
}
enum Log {
    struct Logger: Sendable { func error(_ message: String) {} }
    static let explore = Logger()
}
