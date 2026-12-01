import AVFoundation
import Foundation
#if canImport(MusicUnderstanding)
import MusicUnderstanding
#endif

/// Energy of a song from a chain of sources that do not depend on the
/// playback engine:
///
/// 1. Disk cache (30 days).
/// 2. Downloaded file + Music Understanding (iOS 27+, on device, no data).
/// 3. Deezer tempo and gain, by ISRC or exact title + artist (small JSON).
/// 4. MusicBrainz tags of the artist, only for the seed (rough guess).
///
/// New sources (user add-ons with audio features, the playback engine once
/// it can share its audio) plug into `reading(for:)` without touching the
/// radio.
actor RadioEnergyProvider {
    static let shared = RadioEnergyProvider()

    private static let ttl: TimeInterval = 30 * 24 * 60 * 60
    private var memory: [String: RadioEnergyReading] = [:]
    /// Songs no source could measure in this app run; not retried.
    private var misses = Set<String>()
    private let musicBrainz = MusicBrainzClient()

    /// The measured energy of `song`, or nil when no source knows it.
    func reading(for song: SongItem) async -> RadioEnergyReading? {
        let songKey = RadioKeys.key(song)
        guard !songKey.isEmpty, !misses.contains(songKey) else { return nil }
        if let known = memory[songKey] { return known }
        let cacheKey = "energy.\(songKey)"
        if let cached = await RadioDiscoveryCache.shared.load(RadioEnergyReading.self, for: cacheKey) {
            memory[songKey] = cached
            return cached
        }

        var reading = await analyzeDownload(of: song)
        if reading == nil {
            reading = await deezerReading(for: song)
        }
        guard let reading else {
            misses.insert(songKey)
            return nil
        }
        memory[songKey] = reading
        await RadioDiscoveryCache.shared.store(reading, for: cacheKey, ttl: Self.ttl)
        return reading
    }

    /// Songs whose sound couldn't be heard in this app run; not retried.
    private var soundMisses = Set<String>()

    /// Energy from the song's sound: its 30 s Deezer preview through the
    /// audio model (moods) and the sound measures. Only when the user turned
    /// the model on; replaces a tempo reading in the cache.
    func soundReading(for song: SongItem) async -> RadioEnergyReading? {
        let songKey = RadioKeys.key(song)
        guard !songKey.isEmpty, !soundMisses.contains(songKey) else { return nil }
        if let known = memory[songKey], known.source.isSound { return known }
        let cacheKey = "energy.\(songKey)"
        if let cached = await RadioDiscoveryCache.shared.load(RadioEnergyReading.self, for: cacheKey),
           cached.source.isSound {
            memory[songKey] = cached
            return cached
        }
        guard case let .heard(hearing) = await RadioAudioStyle.shared.listen(to: song),
              let energy = RadioStylePolicy.songEnergy(of: hearing, family: nil) else {
            soundMisses.insert(songKey)
            return nil
        }
        var parts: [String] = []
        let moods = RadioStylePolicy.energyMoods(of: hearing, family: nil)
            .flatMap { RadioStylePolicy.energy(fromMoods: $0.moods) }
        if let moods { parts.append(String(format: "moods %.2f", moods)) }
        if let sound = hearing.sound { parts.append("sound " + RadioSoundPolicy.describe(sound)) }
        let reading = RadioEnergyReading(
            value: energy.value,
            bpm: hearing.sound?.bpm,
            source: .preview,
            detail: parts.isEmpty ? nil : parts.joined(separator: " · ")
        )
        memory[songKey] = reading
        misses.remove(songKey)
        await RadioDiscoveryCache.shared.store(reading, for: cacheKey, ttl: Self.ttl)
        return reading
    }

    /// The seed always gets an answer when possible: its own measurement,
    /// or its artist's genre tags as a last resort.
    func seedReading(for song: SongItem) async -> RadioEnergyReading? {
        if let measured = await reading(for: song) { return measured }
        let artist = song.artists.first?.name ?? ""
        guard !artist.isEmpty else { return nil }
        let tags = await musicBrainz.artistTags(name: artist, limit: 8)
        guard let value = RadioEnergyPolicy.fromTags(tags) else { return nil }
        return RadioEnergyReading(value: value, bpm: nil, source: .tags)
    }

    // MARK: - Sources

    private func deezerReading(for song: SongItem) async -> RadioEnergyReading? {
        guard let features = await DeezerRadioClient.shared.trackFeatures(
            isrc: song.isrc,
            title: song.title,
            artists: song.artists.map(\.name)
        ), let bpm = features.bpm, bpm > 0,
              let value = RadioEnergyPolicy.fromTempo(bpm: bpm, gain: features.gain) else { return nil }
        return RadioEnergyReading(value: value, bpm: RadioEnergyPolicy.foldedBPM(bpm), source: .deezer)
    }

    /// On-device analysis of a song that is already downloaded: exact, private
    /// and without any network use.
    private func analyzeDownload(of song: SongItem) async -> RadioEnergyReading? {
        #if canImport(MusicUnderstanding)
        if #available(iOS 27.0, *) {
            guard let fileURL = await downloadedFile(for: song) else { return nil }
            return await MusicUnderstandingEnergy.reading(fileURL: fileURL)
        }
        #endif
        return nil
    }

    private func downloadedFile(for song: SongItem) async -> URL? {
        if let url = await DownloadManager.shared.localURL(for: song.videoId) {
            return url
        }
        if let catalogID = song.catalogID, catalogID != song.videoId {
            return await DownloadManager.shared.localURL(for: catalogID)
        }
        return nil
    }
}

#if canImport(MusicUnderstanding)
@available(iOS 27.0, *)
enum MusicUnderstandingEnergy {
    static func reading(fileURL: URL) async -> RadioEnergyReading? {
        let asset = AVURLAsset(url: fileURL)
        guard let session = try? await MusicUnderstandingSession(asset: asset),
              let result = try? await session.analyze(for: [.rhythm]),
              let bpm = result.rhythm?.beatsPerMinute,
              let value = RadioEnergyPolicy.fromTempo(bpm: Double(bpm), gain: nil) else { return nil }
        return RadioEnergyReading(
            value: value,
            bpm: RadioEnergyPolicy.foldedBPM(Double(bpm)),
            source: .analysis
        )
    }
}
#endif
