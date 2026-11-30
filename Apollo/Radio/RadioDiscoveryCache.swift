import Foundation

/// Small JSON disk cache for discovery sources. Keeps radio start-up from
/// depending on MusicBrainz/Deezer/ListenBrainz being fast every time.
actor RadioDiscoveryCache {
    static let shared = RadioDiscoveryCache()

    private struct Envelope<T: Codable>: Codable {
        let expiresAt: Date
        let value: T
    }

    private let directory: URL
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    init() {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        directory = base.appendingPathComponent("RadioDiscovery", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    func load<T: Codable>(_ type: T.Type, for key: String) -> T? {
        let url = fileURL(for: key)
        guard let data = try? Data(contentsOf: url),
              let envelope = try? decoder.decode(Envelope<T>.self, from: data) else {
            return nil
        }
        guard envelope.expiresAt > Date() else {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        return envelope.value
    }

    func store<T: Codable>(_ value: T, for key: String, ttl: TimeInterval) {
        let envelope = Envelope(expiresAt: Date().addingTimeInterval(ttl), value: value)
        guard let data = try? encoder.encode(envelope) else { return }
        try? data.write(to: fileURL(for: key), options: .atomic)
    }

    private func fileURL(for key: String) -> URL {
        let raw = Data(key.utf8).base64EncodedString()
        let safe = raw
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "=", with: "")
        return directory.appendingPathComponent("\(safe).json")
    }
}
