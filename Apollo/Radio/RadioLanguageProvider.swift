import Foundation
import NaturalLanguage

/// A song's sung language: its lyrics from LRCLIB (the provider the lyrics
/// screen already uses), recognised on the device with NaturalLanguage. Titles
/// are a weak fallback, only trusted when long and clear. Cached 90 days.
actor RadioLanguageProvider {
    static let shared = RadioLanguageProvider()

    private static let ttl: TimeInterval = 90 * 24 * 60 * 60
    private var memory: [String: String] = [:]

    /// `allowNetwork` false only reads what is already known.
    func language(for song: SongItem, allowNetwork: Bool) async -> String? {
        let songKey = RadioKeys.key(song)
        guard !songKey.isEmpty else { return nil }
        if let known = memory[songKey] { return RadioLanguagePolicy.normalize(known) }
        let cacheKey = "language.\(songKey)"
        if let cached = await RadioDiscoveryCache.shared.load(String.self, for: cacheKey) {
            memory[songKey] = cached
            return RadioLanguagePolicy.normalize(cached)
        }
        guard allowNetwork else { return nil }

        let query = LyricsQuery(
            title: song.title,
            artist: song.artists.first?.name ?? "",
            album: song.album,
            duration: TimeInterval(song.duration)
        )
        let lines = (try? await LRCLIBProvider().fetch(query: query)) ?? []
        let lyrics = String(lines.map(\.text).joined(separator: " ").prefix(1500))
        let detected = Self.detect(lyrics, minimumLength: 40, minimumConfidence: 0.6)
            ?? Self.detect(song.title, minimumLength: 14, minimumConfidence: 0.85)
        let stored = detected ?? RadioLanguagePolicy.unknown
        memory[songKey] = stored
        await RadioDiscoveryCache.shared.store(stored, for: cacheKey, ttl: Self.ttl)
        return detected
    }

    private static func detect(_ text: String, minimumLength: Int, minimumConfidence: Double) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= minimumLength else { return nil }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(trimmed)
        guard let language = recognizer.dominantLanguage,
              let confidence = recognizer.languageHypotheses(withMaximum: 1)[language],
              confidence >= minimumConfidence else { return nil }
        return RadioLanguagePolicy.normalize(language.rawValue)
    }
}
