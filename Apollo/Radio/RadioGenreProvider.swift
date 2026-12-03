import Foundation

/// What the genre chain knows about one song.
struct RadioGenreAnswer: Sendable {
    /// A `RadioGenreFamilies` id ("reggae", "latin-urban"…).
    let family: String
    /// The sources that voted, e.g. ["deezer", "apple"].
    let sources: [String]
    /// The song doesn't sound like its artist (a salsa song by a reggaeton
    /// artist), so its artist's neighbours are the wrong company.
    var outlier = false
    /// MusicBrainz knew the artist's genres, so `outlier` could be judged.
    var artistKnown = false
    /// What the audio model heard agrees with `family`.
    var hearingAgrees = false
    /// The finer name inside `family` ("bachata"), when a source knows it.
    var subgenre: String?
    /// Every source asked, with its answer (diagnostics).
    var summary = ""
    /// What the audio model heard ("Salsa 0.62 · Son 0.18"), or why it
    /// didn't listen ("off", "model not downloaded"). Nil when not asked.
    var audio: String?
    /// Top 5 styles, the strongest per third and which preview (report).
    var audioDetails: String?
}

/// One source's answer: its votes, or why it has none.
private struct RadioGenreSourceAnswer: Sendable {
    var votes: [RadioGenreVote] = []
    var note: String?
    /// A passing failure (a download that broke): ask again next time
    /// instead of remembering "no answer".
    var retry = false
    /// The audio model's full hearing, for the report.
    var details: String?
}

/// A song's genre from a chain of sources, like the energy chain:
///
/// 1. Disk cache: every source's earlier answer for the song (30 days).
/// 2. Deezer: the genres of the song's album. No key, and the track match is
///    shared with the energy lookup.
/// 3. Apple: the per-track genre. Precise but rate limited, so it is asked
///    only when Deezer is missing or vague (or for seeds).
/// 4. MusicBrainz: the artist's genres and tags, one request per second, so
///    only for seeds that are still unknown; tags already fetched in this
///    run are free for any song of that artist.
///
/// 5. Seeds only: MusicBrainz genres of the recording itself, and (opt-in)
///    the styles an on-device model hears in a 30 s preview.
///
/// Each source's names become a family of one shared vocabulary and vote
/// (`RadioGenreFamilies.resolve`). New sources (user add-ons, the audio the
/// playback engine already plays) only add votes here.
actor RadioGenreProvider {
    static let shared = RadioGenreProvider()

    private static let ttl: TimeInterval = 30 * 24 * 60 * 60
    private static let memoryLimit = 2000
    private let apple = AppleCatalogClient()
    private let musicBrainz = MusicBrainzClient()
    private var memory: [String: RadioGenreReading] = [:]

    func genre(for song: SongItem, lookup: RadioGenreLookup) async -> RadioGenreAnswer? {
        let songKey = RadioKeys.key(song)
        guard !songKey.isEmpty else { return nil }
        let initial = await storedReading(for: songKey)
        var reading = initial

        // Artist tags fetched earlier in this run cost nothing.
        if reading.needsMore, !reading.hasTried(.musicbrainz),
           let artist = song.artists.first?.name,
           let tags = await musicBrainz.cachedArtistTags(name: artist), !tags.isEmpty {
            reading.add(RadioGenreFamilies.votes(from: tags, source: .musicbrainz), from: .musicbrainz)
        }

        var audio: String?
        var audioDetails: String?
        for round in lookup.rounds(for: reading) {
            // A thorough lookup asks every round, to compare song and artist.
            guard lookup.thorough || reading.needsMore else { break }
            var sources = round
            // The audio model only counts as asked once it can listen, so a
            // seed is heard as soon as the user turns it on.
            if sources.contains(.audio), let reason = await RadioAudioStyle.shared.unavailableReason() {
                sources.removeAll { $0 == .audio }
                audio = reason
            }
            for (source, answer) in await ask(sources, about: song, thorough: lookup.thorough) {
                if source == .audio {
                    audio = answer.note
                    audioDetails = answer.details
                }
                guard !answer.retry else {
                    reading.noteFailure(answer.note, for: source)
                    continue
                }
                reading.add(answer.votes, from: source, note: answer.note)
            }
        }
        if lookup.audio, audio == nil, reading.hasTried(.audio),
           let hearing = await RadioAudioStyle.shared.cached(song) {
            audio = RadioStylePolicy.describe(hearing.styles)
            audioDetails = RadioStylePolicy.details(hearing)
        }

        if reading != initial {
            if memory.count >= Self.memoryLimit {
                memory.removeAll(keepingCapacity: true)
            }
            memory[songKey] = reading
            // Only answers go to disk: a source that failed (offline, rate
            // limited) is asked again in the next app run.
            if !reading.votes.isEmpty {
                await RadioDiscoveryCache.shared.store(reading, for: Self.cacheKey(songKey), ttl: Self.ttl)
            }
        }
        guard let family = reading.verdict else { return nil }
        return RadioGenreAnswer(
            family: family.id,
            sources: reading.sources,
            outlier: reading.isOutlierForArtist,
            artistKnown: reading.artistFamily != nil,
            hearingAgrees: reading.hearingAgrees,
            subgenre: reading.subgenre,
            summary: reading.summary,
            audio: audio,
            audioDetails: audioDetails
        )
    }

    /// The same from tags MusicBrainz already gave (memory or disk), no
    /// network; nil when the artist was never looked up.
    func cachedArtistSubgenres(named artist: String) async -> [String]? {
        guard let tags = await musicBrainz.cachedArtistTags(name: artist) else { return nil }
        return RadioSubgenres.subgenres(in: tags)
    }

    /// The subgenres an artist's MusicBrainz tags name, first mention first
    /// (Prince Royce: ["bachata"]). Nil when MusicBrainz couldn't be
    /// reached; the client caches answers for a day.
    func artistSubgenres(named artist: String) async -> [String]? {
        guard let tags = await musicBrainz.artistTagsLookup(name: artist, limit: 8) else { return nil }
        return RadioSubgenres.subgenres(in: tags)
    }

    /// The seed as it really played (ApoloEngine's audio): its hearing
    /// replaces the preview's audio votes, and the verdict is worked out
    /// again. `remember: false` only asks what the verdict would be (a
    /// partial hearing of an intro) and keeps the stored reading as it is.
    func hear(_ song: SongItem, hearing: RadioStyleHearing, remember: Bool = true) async -> RadioGenreAnswer? {
        let songKey = RadioKeys.key(song)
        guard !songKey.isEmpty else { return nil }
        var reading = await storedReading(for: songKey)
        reading.add(
            RadioStylePolicy.votes(hearing.styles),
            from: .audio,
            note: RadioStylePolicy.note(hearing.styles)
        )
        if remember {
            memory[songKey] = reading
            if !reading.votes.isEmpty {
                await RadioDiscoveryCache.shared.store(reading, for: Self.cacheKey(songKey), ttl: Self.ttl)
            }
        }
        guard let family = reading.verdict else { return nil }
        return RadioGenreAnswer(
            family: family.id,
            sources: reading.sources,
            outlier: reading.isOutlierForArtist,
            artistKnown: reading.artistFamily != nil,
            hearingAgrees: reading.hearingAgrees,
            subgenre: reading.subgenre,
            summary: reading.summary,
            audio: RadioStylePolicy.describe(hearing.styles),
            audioDetails: RadioStylePolicy.details(hearing)
        )
    }

    // MARK: - Cache

    /// v3: the audio source and the notes; v4: notes that show which check
    /// refused Apple's results (Nov 30, 2026). Older readings are asked again.
    private static func cacheKey(_ songKey: String) -> String { "genre.v4.\(songKey)" }

    private func storedReading(for songKey: String) async -> RadioGenreReading {
        if let known = memory[songKey] { return known }
        var reading = await RadioDiscoveryCache.shared.load(RadioGenreReading.self, for: Self.cacheKey(songKey))
            ?? RadioGenreReading()
        // Apple genres cached before the chain existed still count.
        if !reading.hasTried(.apple),
           let legacy = await RadioDiscoveryCache.shared.load(String.self, for: "genre.\(songKey)") {
            reading.add(RadioGenreFamilies.votes(from: [legacy], source: .apple), from: .apple)
        }
        return reading
    }

    // MARK: - Sources

    /// One round: its sources in parallel, answers in source order so ties
    /// always break the same way.
    private func ask(
        _ sources: [RadioGenreSource],
        about song: SongItem,
        thorough: Bool
    ) async -> [(RadioGenreSource, RadioGenreSourceAnswer)] {
        let answers = await withTaskGroup(of: (RadioGenreSource, RadioGenreSourceAnswer).self) { group in
            for source in sources {
                group.addTask { (source, await self.answer(from: source, for: song, thorough: thorough)) }
            }
            var collected: [(RadioGenreSource, RadioGenreSourceAnswer)] = []
            for await answer in group {
                collected.append(answer)
            }
            return collected
        }
        let order = RadioGenreSource.allCases
        return answers.sorted { lhs, rhs in
            (order.firstIndex(of: lhs.0) ?? 0) < (order.firstIndex(of: rhs.0) ?? 0)
        }
    }

    private func answer(
        from source: RadioGenreSource,
        for song: SongItem,
        thorough: Bool
    ) async -> RadioGenreSourceAnswer {
        let artists = song.artists.map(\.name)
        switch source {
        case .apple:
            return await appleAnswer(for: song, thorough: thorough)
        case .deezer:
            guard let names = await DeezerRadioClient.shared.albumGenres(
                isrc: song.isrc,
                title: song.title,
                artists: artists
            ) else { return RadioGenreSourceAnswer(note: "no match") }
            return Self.sourceAnswer(RadioGenreFamilies.votes(from: names, source: .deezer), names: names)
        case .recording:
            let durationMS = song.duration > 0 ? song.duration * 1000 : nil
            guard let genres = await musicBrainz.recordingGenres(
                title: song.title,
                artist: artists.first ?? "",
                durationMS: durationMS
            ) else { return RadioGenreSourceAnswer(note: "not found (ours \(song.duration) s)") }
            return Self.sourceAnswer(RadioGenreFamilies.votes(from: genres, source: .recording), names: genres)
        case .audio:
            switch await RadioAudioStyle.shared.listen(to: song) {
            case let .heard(hearing):
                return RadioGenreSourceAnswer(
                    votes: RadioStylePolicy.votes(hearing.styles),
                    note: RadioStylePolicy.note(hearing.styles),
                    details: RadioStylePolicy.details(hearing)
                )
            case let .unavailable(reason):
                return RadioGenreSourceAnswer(note: reason)
            case let .failed(reason):
                return RadioGenreSourceAnswer(note: reason, retry: true)
            }
        case .musicbrainz:
            guard let artist = artists.first, !artist.isEmpty else { return RadioGenreSourceAnswer(note: "no artist") }
            // A failed lookup (rate limit, offline) is asked again next time,
            // not remembered as "no genres".
            guard let tags = await musicBrainz.artistTagsLookup(name: artist, limit: 8) else {
                return RadioGenreSourceAnswer(note: "unreachable", retry: true)
            }
            return Self.sourceAnswer(RadioGenreFamilies.votes(from: tags, source: .musicbrainz), names: tags)
        }
    }

    /// Votes, or why there are none: no names at all, or only names that say
    /// nothing about the music ("Music", "Holiday").
    private static func sourceAnswer(_ votes: [RadioGenreVote], names: [String]) -> RadioGenreSourceAnswer {
        guard votes.isEmpty else { return RadioGenreSourceAnswer(votes: votes) }
        let note = names.isEmpty ? "no genres" : "only \(names.prefix(2).joined(separator: ", "))"
        return RadioGenreSourceAnswer(note: note)
    }

    /// Apple's per-track genre, through the same iTunes search the catalogue
    /// enrichment uses. The note says why there is none, so a seed Apple
    /// can't match shows the reason in the radio report. A thorough lookup
    /// (seeds) that finds nothing by the artist tries once more with the
    /// title alone and more results: iTunes ranks covers first at times.
    private func appleAnswer(for song: SongItem, thorough: Bool) async -> RadioGenreSourceAnswer {
        let artist = song.artists.first?.name ?? ""
        let term = [song.title, artist].filter { !$0.isEmpty }.joined(separator: " ")
        var items: [AppleCatalogItem]
        do {
            items = try await apple.search(term: term, entity: .song, limit: 10)
            if thorough, Self.bestMatch(for: song, artist: artist, in: items) == nil {
                items += try await apple.search(term: song.title, entity: .song, limit: 25)
            }
        } catch AppleCatalogError.http(let code) {
            return RadioGenreSourceAnswer(note: "HTTP \(code)")
        } catch {
            return RadioGenreSourceAnswer(note: "unreachable")
        }
        guard !items.isEmpty else { return RadioGenreSourceAnswer(note: "no results") }
        guard let match = Self.bestMatch(for: song, artist: artist, in: items) else {
            return RadioGenreSourceAnswer(note: Self.missNote(for: song, artist: artist, in: items))
        }
        guard let genre = match.genre, !genre.isEmpty else { return RadioGenreSourceAnswer(note: "no genre") }
        return Self.sourceAnswer(RadioGenreFamilies.votes(from: [genre], source: .apple), names: [genre])
    }

    /// "35 results (0 by Bad Bunny), none matched; closest "BAILE
    /// INoLVIDABLE" — Bad Bunny, 367 s; ours 367 s": enough to see which
    /// check refused it.
    private static func missNote(for song: SongItem, artist: String, in items: [AppleCatalogItem]) -> String {
        let wantedTitle = TextMatch.normalizeTitle(song.title)
        let wantedArtist = TextMatch.normalizeArtist(artist)
        let byArtist = items.filter { item in
            TextMatch.normalizeArtist(item.artistName ?? "").contains(wantedArtist)
        }
        let closest = byArtist.first { TextMatch.normalizeTitle($0.title) == wantedTitle }
            ?? byArtist.first
            ?? items.first { TextMatch.normalizeTitle($0.title) == wantedTitle }
            ?? items.first
        var note = "\(items.count) results (\(byArtist.count) by \(artist)), none matched"
        if let closest {
            let seconds = closest.durationMS.map { "\($0 / 1000) s" } ?? "? s"
            let name = closest.artistName ?? "?"
            note += "; closest \"\(closest.title)\" — \(name), \(seconds); ours \(song.duration) s"
        }
        return note
    }

    private static func bestMatch(
        for song: SongItem,
        artist: String,
        in items: [AppleCatalogItem]
    ) -> AppleCatalogItem? {
        let wantedTitle = TextMatch.normalizeTitle(song.title)
        let wantedArtist = TextMatch.normalizeArtist(artist)
        guard !wantedTitle.isEmpty else { return nil }
        return items.first { item in
            let title = TextMatch.normalizeTitle(item.title)
            guard title == wantedTitle || title.contains(wantedTitle) else { return false }
            if !wantedArtist.isEmpty, let name = item.artistName {
                let normalized = TextMatch.normalizeArtist(name)
                guard normalized == wantedArtist || normalized.contains(wantedArtist) else { return false }
            }
            if song.duration > 0, let duration = item.durationMS, duration > 0 {
                guard abs(duration - song.duration * 1000) <= 20_000 else { return false }
            }
            return true
        }
    }
}
