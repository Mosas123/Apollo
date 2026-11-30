import Foundation

/// The on-device memory against repetition (`BrainFatigueMemory`), kept in
/// Application Support/Brain for two days. Nothing leaves the device.
actor BrainFatigueStore {
    static let shared = BrainFatigueStore()

    private var memory: BrainFatigueMemory?
    private var saveTask: Task<Void, Never>?
    private let fileURL: URL
    private let calendar = Calendar.current

    init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let directory = base.appendingPathComponent("Brain", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        fileURL = directory.appendingPathComponent("fatigue.json")
    }

    /// The keys a song is known by (id, and title + first artist).
    nonisolated static func keys(for song: SongItem) -> [String] {
        BrainFatigueMemory.keys(
            id: RadioKeys.key(song),
            title: song.title,
            artist: song.artists.first?.name ?? ""
        )
    }

    /// The songs `shelf` should offer now: never a blocked one, fresh ones
    /// first, tired ones only to reach `minimum`. What it returns is recorded
    /// as offered by `shelf`.
    func fresh(_ songs: [SongItem], shelf: BrainShelf, minimum: Int, now: Date = Date()) async -> [SongItem] {
        guard !songs.isEmpty else { return songs }
        let blocks = await MainActor.run { BrainBlockStore.shared.blocks }
        let allowed = blocks.isEmpty ? songs : songs.filter { song in
            !blocks.blocks(artistKeys: RadioKeys.artistKeys(song), songKeys: Self.keys(for: song))
        }
        let tired = loaded().tiredKeys(for: shelf, now: now, calendar: calendar)
        let kept = BrainFatigueMemory.arrange(allowed, keys: Self.keys(for:), tired: tired, minimum: minimum)
        record(kept, shelf: shelf, now: now)
        return kept
    }

    /// Keys the radio should play later rather than sooner.
    func tiredKeys(for shelf: BrainShelf, now: Date = Date()) -> Set<String> {
        loaded().tiredKeys(for: shelf, now: now, calendar: calendar)
    }

    func record(_ songs: [SongItem], shelf: BrainShelf, now: Date = Date()) {
        guard !songs.isEmpty else { return }
        var updated = loaded()
        updated.record(songs.flatMap(Self.keys(for:)), shelf: shelf, at: now, calendar: calendar)
        memory = updated
        scheduleSave()
    }

    /// Forgets everything (the memory reset in Settings).
    func reset() {
        memory = BrainFatigueMemory()
        saveTask?.cancel()
        saveTask = nil
        try? FileManager.default.removeItem(at: fileURL)
    }

    // MARK: - Disk

    private func loaded() -> BrainFatigueMemory {
        if let memory { return memory }
        var stored = BrainFatigueMemory()
        if let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode(BrainFatigueMemory.self, from: data) {
            stored = decoded.pruned(now: Date())
        }
        memory = stored
        return stored
    }

    /// Writes at most once every few seconds: radio refills record often.
    private func scheduleSave() {
        guard saveTask == nil else { return }
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            await self?.save()
        }
    }

    private func save() {
        saveTask = nil
        guard let memory, let data = try? JSONEncoder().encode(memory) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}
