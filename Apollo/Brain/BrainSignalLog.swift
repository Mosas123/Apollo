import Foundation

/// The brain's on-device record of what the listener did: one JSON line per
/// signal in Application Support (never the cache folder, which iOS may
/// purge). Kept for 90 days, at most 20 000 signals. Nothing leaves the device.
actor BrainSignalLog {
    static let shared = BrainSignalLog()

    private var pending: [BrainSignal] = []
    private var flushTask: Task<Void, Never>?
    private let fileURL: URL
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let directory = base.appendingPathComponent("Brain", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        fileURL = directory.appendingPathComponent("signals.jsonl")
    }

    func append(_ signal: BrainSignal) {
        pending.append(signal)
        if pending.count >= 20 {
            flush()
            return
        }
        guard flushTask == nil else { return }
        flushTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            await self?.flushScheduled()
        }
    }

    /// Every signal kept, oldest first, after pruning old ones.
    func all(now: Date = Date()) -> [BrainSignal] {
        flush()
        guard let data = try? Data(contentsOf: fileURL), !data.isEmpty else { return [] }
        let lines = data.split(separator: UInt8(ascii: "\n"))
        let signals = lines.compactMap { try? decoder.decode(BrainSignal.self, from: Data($0)) }
        let kept = BrainSignalPolicy.pruned(signals, now: now)
        if kept.count != signals.count {
            rewrite(kept)
        }
        return kept
    }

    /// Forgets everything (the memory reset in Settings).
    func reset() {
        pending.removeAll()
        flushTask?.cancel()
        flushTask = nil
        try? FileManager.default.removeItem(at: fileURL)
    }

    private func flushScheduled() {
        flushTask = nil
        flush()
    }

    private func flush() {
        guard !pending.isEmpty else { return }
        let batch = pending
        pending.removeAll()
        var data = Data()
        for signal in batch {
            guard let line = try? encoder.encode(signal) else { continue }
            data.append(line)
            data.append(UInt8(ascii: "\n"))
        }
        if let handle = try? FileHandle(forWritingTo: fileURL) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            try? data.write(to: fileURL, options: .atomic)
        }
    }

    private func rewrite(_ signals: [BrainSignal]) {
        var data = Data()
        for signal in signals {
            guard let line = try? encoder.encode(signal) else { continue }
            data.append(line)
            data.append(UInt8(ascii: "\n"))
        }
        try? data.write(to: fileURL, options: .atomic)
    }
}
