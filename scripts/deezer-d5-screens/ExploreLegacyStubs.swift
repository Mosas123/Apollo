import Foundation

// The actual observable ExploreViewModel is compiled with a logging stub.
enum Log {
    struct Logger: Sendable { func error(_ message: String) {} }
    static let explore = Logger()
}
