import Foundation

/// Keeps the radio's long-term memory in Application Support (never in the
/// cache folder, which iOS may purge). Local only: nothing leaves the device.
actor RadioMemoryStore {
    static let shared = RadioMemoryStore()

    private var snapshot: RadioMemorySnapshot?
    private let fileURL: URL
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let directory = base.appendingPathComponent("Radio", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        fileURL = directory.appendingPathComponent("memory.json")
    }

    func load() -> RadioMemorySnapshot {
        if let snapshot { return snapshot }
        let data = try? Data(contentsOf: fileURL)
        let stored = data.flatMap { try? decoder.decode(RadioMemorySnapshot.self, from: $0) }
        let pruned = RadioMemoryPolicy.pruned(stored ?? RadioMemorySnapshot(), now: Date())
        snapshot = pruned
        return pruned
    }

    func record(artist: String, delta: Double) {
        guard !artist.isEmpty else { return }
        var current = load()
        current.artists[artist] = RadioMemoryPolicy.recording(delta, into: current.artists[artist], now: Date())
        save(current)
    }

    func recordPlay(key: String) {
        guard !key.isEmpty else { return }
        var current = load()
        current.plays[key, default: []].append(Date())
        save(current)
    }

    /// The songs a radio from `seed` opened with, so the next one rotates.
    func recordOpening(_ keys: [String], seed: String) {
        save(RadioMemoryPolicy.recordingOpening(keys, seed: seed, into: load(), now: Date()))
    }

    /// Forgets everything (Settings → Player → Radio).
    func reset() {
        snapshot = RadioMemorySnapshot()
        try? FileManager.default.removeItem(at: fileURL)
    }

    private func save(_ next: RadioMemorySnapshot) {
        snapshot = next
        guard let data = try? encoder.encode(next) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}
