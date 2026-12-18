import Foundation

struct MusicBrainzRecording: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let artistCredit: String
    let lengthMS: Int?
    let isrcs: [String]
    let releaseDate: String?
    let score: Int
    // Preserve the provider's individual artist credits; never split a joined display name.
    var creditedPerformers: [String] = []
    // Keep the atomic MusicBrainz IDs; nil if any credit did not carry a valid ID.
    var creditedArtistIDs: [UUID]? = nil
}

/// Strict raw lookup evidence, separate from legacy title/artist-ranked recordings.
/// The query ISRC is never inserted into the returned code list.
struct MusicBrainzIdentityRecording: Sendable {
    let id: UUID
    let title: String
    let artistIDs: [UUID]
    let isrcs: [String]
    let durationMS: Int?
}

enum MusicBrainzError: Error, Sendable {
    case invalidResponse
    case http(Int)
}

/// Request reuse for complete provider evidence, not verified cross-provider aliases.
enum CatalogEvidenceCapacityError: Error, Sendable { case busy }

actor CatalogEvidenceRequests<Key: Hashable & Sendable, Value: Sendable> {
    private struct Entry {
        let value: Value
        let expiry: ContinuousClock.Instant
    }
    private struct Flight {
        let token: UUID
        let task: Task<Void, Never>
        var waiters: [UUID: CheckedContinuation<Value?, Error>]
    }
    private let capacity: Int
    private let maxInFlight: Int
    private let maxWaiters: Int
    private let ttl: Duration
    private let now: @Sendable () -> ContinuousClock.Instant
    private let retain: @Sendable (Value) -> Bool
    private var entries: [Key: Entry] = [:]
    private var order: [Key] = []
    private var flights: [Key: Flight] = [:]

    init(capacity: Int = 128, maxInFlight: Int = 4, maxWaiters: Int = 16,
         ttl: Duration = .seconds(600),
         now: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock().now },
         retain: @escaping @Sendable (Value) -> Bool = { _ in true }) {
        precondition(capacity > 0 && maxInFlight > 0 && maxWaiters > 0 && ttl > .zero)
        self.capacity = capacity
        self.maxInFlight = maxInFlight
        self.maxWaiters = maxWaiters
        self.ttl = ttl
        self.now = now
        self.retain = retain
    }

    func value(for key: Key, load: @escaping @Sendable () async throws -> Value?) async throws -> Value? {
        try Task.checkCancellation()
        if let entry = entries[key], entry.expiry > now() {
            touch(key)
            return entry.value
        }
        entries.removeValue(forKey: key)
        order.removeAll { $0 == key }

        let waiter = UUID()
        let value: Value? = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard !Task.isCancelled else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                if var flight = flights[key] {
                    // A canceled operation still draining owns the key until it exits.
                    guard !flight.waiters.isEmpty, flight.waiters.count < maxWaiters else {
                        continuation.resume(throwing: CatalogEvidenceCapacityError.busy)
                        return
                    }
                    flight.waiters[waiter] = continuation
                    flights[key] = flight
                    return
                }
                guard flights.count < maxInFlight else {
                    continuation.resume(throwing: CatalogEvidenceCapacityError.busy)
                    return
                }
                let token = UUID()
                let task = Task {
                    do {
                        let result = try await load()
                        try Task.checkCancellation()
                        finish(key, token: token, result: .success(result))
                    } catch {
                        finish(key, token: token, result: .failure(error))
                    }
                }
                flights[key] = Flight(token: token, task: task, waiters: [waiter: continuation])
            }
        } onCancel: {
            Task { await self.cancel(key, waiter: waiter) }
        }
        try Task.checkCancellation()
        return value
    }

    private func touch(_ key: Key) {
        order.removeAll { $0 == key }
        order.append(key)
    }

    private func finish(_ key: Key, token: UUID, result: Result<Value?, Error>) {
        guard let flight = flights[key], flight.token == token else { return }
        flights.removeValue(forKey: key)
        // Partial but usable evidence may be shared in flight without being retained.
        // Nil includes ambiguity and absence; do not cache it or any failure.
        if !flight.waiters.isEmpty, case .success(let value?) = result, retain(value) {
            entries[key] = Entry(value: value, expiry: now().advanced(by: ttl))
            touch(key)
            while order.count > capacity { entries.removeValue(forKey: order.removeFirst()) }
        }
        for continuation in flight.waiters.values { continuation.resume(with: result) }
    }

    private func cancel(_ key: Key, waiter: UUID) {
        guard var flight = flights[key], let continuation = flight.waiters.removeValue(forKey: waiter) else { return }
        if flight.waiters.isEmpty { flight.task.cancel() }
        flights[key] = flight
        continuation.resume(throwing: CancellationError())
    }

    // Internal diagnostics for deterministic concurrency regression tests.
    func pendingWaiters(for key: Key) -> Int { flights[key]?.waiters.count ?? 0 }
    func hasFlight(for key: Key) -> Bool { flights[key] != nil }
}

struct MusicBrainzRecordingEvidenceKey: Hashable, Sendable {
    let canonicalISRC: String
}

typealias MusicBrainzRecordingEvidenceRequests =
    CatalogEvidenceRequests<MusicBrainzRecordingEvidenceKey, MusicBrainzIdentityRecording>

struct MusicBrainzURLRelationKey: Hashable, Sendable {
    enum Target: String, Hashable, Sendable { case artist, release }
    let resource: String
    let target: Target
}

typealias MusicBrainzURLRelationRequests = CatalogEvidenceRequests<MusicBrainzURLRelationKey, Set<UUID>>

actor MusicBrainzTagCache {
    static let shared = MusicBrainzTagCache()
    private struct Entry { let tags: [String]; let at: Date }
    private var entries: [String: Entry] = [:]
    private let ttl: TimeInterval = 24 * 60 * 60

    func tags(for key: String) -> [String]? {
        guard let entry = entries[key], Date().timeIntervalSince(entry.at) < ttl else {
            entries[key] = nil
            return nil
        }
        return entry.tags
    }

    func store(_ tags: [String], for key: String) {
        entries[key] = Entry(tags: tags, at: Date())
    }
}

actor MusicBrainzCache {
    static let shared = MusicBrainzCache()

    private struct Entry {
        let recording: MusicBrainzRecording?
        let at: Date
    }

    private var entries: [String: Entry] = [:]
    private let ttl: TimeInterval = 24 * 60 * 60
    private let maxEntries = 512

    func recording(for key: String) -> MusicBrainzRecording?? {
        guard let entry = entries[key] else { return nil }
        guard Date().timeIntervalSince(entry.at) < ttl else {
            entries[key] = nil
            return nil
        }
        return entry.recording
    }

    func store(_ recording: MusicBrainzRecording?, for key: String) {
        if entries.count >= maxEntries {
            let cutoff = Date().addingTimeInterval(-ttl)
            entries = entries.filter { $0.value.at >= cutoff }
            if entries.count >= maxEntries { entries.removeAll(keepingCapacity: true) }
        }
        entries[key] = Entry(recording: recording, at: Date())
    }
}

/// MusicBrainz allows one request per second; all lookups share one gate.
actor MusicBrainzGate {
    static let shared = MusicBrainzGate()
    private var lastRequest = Date.distantPast
    private var isBusy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    /// Serializes callers with a continuation queue. Sleeping inside the actor
    /// alone is not enough: reentrancy lets concurrent waits wake together.
    func wait() async {
        if isBusy {
            await withCheckedContinuation { continuation in
                waiters.append(continuation)
            }
        } else {
            isBusy = true
        }

        let interval: TimeInterval = 1.1
        let elapsed = Date().timeIntervalSince(lastRequest)
        if elapsed < interval {
            let nanoseconds = UInt64((interval - elapsed) * 1_000_000_000)
            try? await Task.sleep(nanoseconds: nanoseconds)
        }
        lastRequest = Date()

        if waiters.isEmpty {
            isBusy = false
        } else {
            waiters.removeFirst().resume()
        }
    }
}

struct MusicBrainzClient: @unchecked Sendable {
    private let session: URLSession
    private let userAgent = "Apollo/0.14.0 (https://github.com/Mosas123/Apollo)"

    private let recordingEvidenceRequests: MusicBrainzRecordingEvidenceRequests?
    private let urlRelationRequests: MusicBrainzURLRelationRequests?

    // Explicitly scoped injection for the identity laboratory; existing callers unchanged.
    init(session: URLSession = .shared,
         recordingEvidenceRequests: MusicBrainzRecordingEvidenceRequests? = nil,
         urlRelationRequests: MusicBrainzURLRelationRequests? = nil) {
        self.session = session
        self.recordingEvidenceRequests = recordingEvidenceRequests
        self.urlRelationRequests = urlRelationRequests
    }

    func lookup(
        title: String,
        artist: String,
        durationMS: Int?,
        limit: Int = 5
    ) async throws -> MusicBrainzRecording? {
        let normalizedTitle = TextMatch.normalizeTitle(title)
        let normalizedArtist = TextMatch.normalizeArtist(artist)
        guard !normalizedTitle.isEmpty else { return nil }

        let key = "\(normalizedTitle)|\(normalizedArtist)|\(durationMS ?? 0)"
        if let cached = await MusicBrainzCache.shared.recording(for: key) {
            return cached
        }

        var query = "recording:\"\(title)\""
        if !artist.isEmpty { query += " AND artist:\"\(artist)\"" }

        var components = URLComponents(string: "https://musicbrainz.org/ws/2/recording")
        components?.queryItems = [
            URLQueryItem(name: "query", value: query),
            URLQueryItem(name: "fmt", value: "json"),
            URLQueryItem(name: "limit", value: String(max(1, min(limit, 10))))
        ]
        guard let url = components?.url else { throw MusicBrainzError.invalidResponse }

        await MusicBrainzGate.shared.wait()

        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw MusicBrainzError.invalidResponse
        }
        guard (200..<300).contains(http.statusCode) else {
            throw MusicBrainzError.http(http.statusCode)
        }

        let decoded = try JSONDecoder().decode(Response.self, from: data)
        let best = bestMatch(
            title: normalizedTitle,
            artist: normalizedArtist,
            durationMS: durationMS,
            candidates: decoded.recordings
        )
        await MusicBrainzCache.shared.store(best, for: key)
        return best
    }

    private static func exactRecordingKey(isrc: String, title: String, artist: String, durationMS: Int) -> String {
        "isrc|\(isrc.uppercased())|\(TextMatch.normalize(title))|\(TextMatch.normalize(artist))|\(durationMS)"
    }

    /// Cache-only evidence for background playback; does not contact MusicBrainz.
    func cachedExactRecording(isrc: String, title: String, artist: String, durationMS: Int) async -> MusicBrainzRecording? {
        let key = Self.exactRecordingKey(isrc:isrc,title:title,artist:artist,durationMS:durationMS)
        return await MusicBrainzCache.shared.recording(for:key) ?? nil
    }

    /// Exact recording identity for an existing catalogue ISRC. Never pick
    /// a first result when MusicBrainz associates more than one recording.
    func recording(isrc: String, title: String, artist: String, durationMS: Int) async throws -> MusicBrainzRecording? {
        let code = isrc.uppercased()
        guard code.range(of: #"^[A-Z]{2}[A-Z0-9]{3}[0-9]{7}$"#, options:.regularExpression) != nil,
              durationMS > 0, !artist.isEmpty else { return nil }
        let key = Self.exactRecordingKey(isrc:code,title:title,artist:artist,durationMS:durationMS)
        if let cached = await MusicBrainzCache.shared.recording(for:key) { return cached }
        var parts = URLComponents(string:"https://musicbrainz.org/ws/2/isrc/\(code)")
        parts?.queryItems = [.init(name:"inc",value:"artist-credits"),.init(name:"fmt",value:"json")]
        guard let url = parts?.url else { throw MusicBrainzError.invalidResponse }
        await MusicBrainzGate.shared.wait()
        try Task.checkCancellation()
        var request = URLRequest(url:url)
        request.timeoutInterval = 15
        request.setValue("application/json",forHTTPHeaderField:"Accept")
        request.setValue(userAgent,forHTTPHeaderField:"User-Agent")
        let (data,response) = try await session.data(for:request)
        guard let http = response as? HTTPURLResponse else { throw MusicBrainzError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else { throw MusicBrainzError.http(http.statusCode) }
        let decoded = try JSONDecoder().decode(Response.self,from:data)
        let candidates = decoded.recordings.filter { row in
            UUID(uuidString:row.id) != nil &&
            TextMatch.normalize(row.title) == TextMatch.normalize(title) &&
            row.artistCredit.first.map { TextMatch.normalize($0.name) == TextMatch.normalize(artist) } == true &&
            row.length.map { $0 > 0 && abs(Double($0)-Double(durationMS)) <= 3000 } == true
        }
        let result: MusicBrainzRecording?
        if candidates.count == 1, let row = candidates.first {
            result = .init(id:row.id,title:row.title,artistCredit:row.artistCredit.map(\.name).joined(separator:", "),
                           lengthMS:row.length,isrcs:[code],releaseDate:nil,score:row.score ?? 0,
                           creditedPerformers:row.artistCredit.map(\.name),
                           creditedArtistIDs:Self.creditIDs(row.artistCredit))
        } else { result = nil }
        try Task.checkCancellation()
        await MusicBrainzCache.shared.store(result,for:key)
        return result
    }

    /// Tags `artistTags` already fetched for `name` in this app run. Never
    /// asks the network, so it costs nothing to try.
    func cachedArtistTags(name: String) async -> [String]? {
        let key = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !key.isEmpty else { return nil }
        return await MusicBrainzTagCache.shared.tags(for: key)
    }

    /// Artist tags/genres for genre-continuity radio. No API key required.
    func artistTags(name: String, limit: Int = 8) async -> [String] {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let key = trimmed.lowercased()
        if let cached = await MusicBrainzTagCache.shared.tags(for: key) {
            return Array(cached.prefix(limit))
        }

        guard let artistID = await artistID(for: trimmed) else {
            await MusicBrainzTagCache.shared.store([], for: key)
            return []
        }

        await MusicBrainzGate.shared.wait()
        var components = URLComponents(string: "https://musicbrainz.org/ws/2/artist/\(artistID)")
        components?.queryItems = [
            URLQueryItem(name: "inc", value: "tags+genres"),
            URLQueryItem(name: "fmt", value: "json")
        ]
        guard let url = components?.url else { return [] }

        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")

        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              let decoded = try? JSONDecoder().decode(ArtistDetailResponse.self, from: data) else {
            return []
        }

        var candidates = MusicBrainzTagPolicy.candidates(
            genres: (decoded.genres ?? []).map(\.name),
            tags: (decoded.tags ?? []).map { (name: $0.name, count: $0.count) }
        )
        var result = MusicBrainzTagPolicy.select(candidates, limit: 20)
            .filter { $0.lowercased() != trimmed.lowercased() }

        // Many artists have no tags on the artist entity but do have them on
        // their releases. One extra gated request keeps genre stations alive
        // without falling back to Last.fm or a different API key.
        if result.isEmpty {
            candidates = await releaseGroupTagCandidates(artistID: artistID)
            result = MusicBrainzTagPolicy.select(candidates, limit: 20)
                .filter { $0.lowercased() != trimmed.lowercased() }
        }

        await MusicBrainzTagCache.shared.store(result, for: key)
        return Array(result.prefix(limit))
    }

    /// Genres and tags the MusicBrainz community gave this recording: what
    /// the song itself is, not its artist ("salsa" for a salsa song by a
    /// reggaeton artist). Most voted first; cached for the app run. Two
    /// gated requests (search, then the recording).
    func recordingGenres(title: String, artist: String, durationMS: Int?) async -> [String] {
        guard let recording = try? await lookup(title: title, artist: artist, durationMS: durationMS) else {
            return []
        }
        let key = "recording:\(recording.id)"
        if let cached = await MusicBrainzTagCache.shared.tags(for: key) {
            return cached
        }

        await MusicBrainzGate.shared.wait()
        var components = URLComponents(string: "https://musicbrainz.org/ws/2/recording/\(recording.id)")
        components?.queryItems = [
            URLQueryItem(name: "inc", value: "tags+genres"),
            URLQueryItem(name: "fmt", value: "json")
        ]
        guard let url = components?.url else { return [] }

        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")

        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              let decoded = try? JSONDecoder().decode(ArtistDetailResponse.self, from: data) else {
            return []
        }
        let candidates = MusicBrainzTagPolicy.candidates(
            genres: (decoded.genres ?? []).map(\.name),
            tags: (decoded.tags ?? []).map { (name: $0.name, count: $0.count) }
        )
        let result = MusicBrainzTagPolicy.select(candidates, limit: 8)
        await MusicBrainzTagCache.shared.store(result, for: key)
        return result
    }

    private func releaseGroupTagCandidates(artistID: String) async -> [MusicBrainzTagCandidate] {
        await MusicBrainzGate.shared.wait()
        var components = URLComponents(string: "https://musicbrainz.org/ws/2/release-group")
        components?.queryItems = [
            URLQueryItem(name: "artist", value: artistID),
            URLQueryItem(name: "inc", value: "tags+genres"),
            URLQueryItem(name: "fmt", value: "json"),
            URLQueryItem(name: "limit", value: "25")
        ]
        guard let url = components?.url else { return [] }

        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")

        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              let decoded = try? JSONDecoder().decode(ReleaseGroupBrowseResponse.self, from: data) else {
            return []
        }

        var weights: [String: (name: String, weight: Int)] = [:]
        func add(_ name: String, _ weight: Int) {
            let key = name.lowercased()
            if let existing = weights[key] {
                weights[key] = (existing.name, existing.weight + weight)
            } else {
                weights[key] = (name, weight)
            }
        }
        for group in decoded.groups {
            for genre in group.genres ?? [] { add(genre.name, 10) }
            for tag in group.tags ?? [] { add(tag.name, tag.count ?? 0) }
        }
        return weights.values.map { MusicBrainzTagCandidate(name: $0.name, weight: $0.weight) }
    }

    /// MusicBrainz artist id for `name`, cached on disk for 30 days so radio
    /// discovery does not wait on the 1 req/s MusicBrainz gate every time.
    func artistMBID(name: String) async -> String? {
        let trimmed = name.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let key = "mbid.\(trimmed)"
        if let cached = await RadioDiscoveryCache.shared.load(String.self, for: key) {
            return cached
        }
        guard let id = await artistID(for: name) else { return nil }
        await RadioDiscoveryCache.shared.store(id, for: key, ttl: 30 * 24 * 60 * 60)
        return id
    }

    private func artistID(for name: String) async -> String? {
        await MusicBrainzGate.shared.wait()
        var components = URLComponents(string: "https://musicbrainz.org/ws/2/artist")
        components?.queryItems = [
            URLQueryItem(name: "query", value: name),
            URLQueryItem(name: "fmt", value: "json"),
            URLQueryItem(name: "limit", value: "3")
        ]
        guard let url = components?.url else { return nil }

        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")

        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              let decoded = try? JSONDecoder().decode(ArtistSearchResponse.self, from: data),
              !decoded.artists.isEmpty else {
            return nil
        }

        let wanted = TextMatch.normalizeArtist(name)
        if let exact = decoded.artists.first(where: { TextMatch.normalizeArtist($0.name) == wanted }) {
            return exact.id
        }
        return decoded.artists.first(where: { ($0.score ?? 0) >= 90 })?.id
    }

    private func bestMatch(
        title: String,
        artist: String,
        durationMS: Int?,
        candidates: [Response.Recording]
    ) -> MusicBrainzRecording? {
        for candidate in candidates {
            let candidateTitle = TextMatch.normalizeTitle(candidate.title)
            guard candidateTitle == title || candidateTitle.contains(title) || title.contains(candidateTitle) else {
                continue
            }

            let artistCredit = candidate.artistCredit.map(\.name).joined(separator: ", ")
            if !artist.isEmpty, !artistCredit.isEmpty {
                let candidateArtist = TextMatch.normalizeArtist(artistCredit)
                guard candidateArtist.contains(artist) || artist.contains(candidateArtist) else { continue }
            }

            if let durationMS, let length = candidate.length, length > 0 {
                guard abs(length - durationMS) <= 15_000 else { continue }
            }

            return MusicBrainzRecording(
                id: candidate.id,
                title: candidate.title,
                artistCredit: artistCredit,
                lengthMS: candidate.length,
                isrcs: candidate.isrcs ?? [],
                releaseDate: candidate.releases?.first?.date,
                score: candidate.score ?? 0,
                creditedPerformers: candidate.artistCredit.map(\.name),
                creditedArtistIDs: Self.creditIDs(candidate.artistCredit)
            )
        }
        return nil
    }

    private struct ReleaseGroupBrowseResponse: Decodable {
        let groups: [ReleaseGroup]

        enum CodingKeys: String, CodingKey {
            case groups = "release-groups"
        }

        struct ReleaseGroup: Decodable {
            let genres: [ArtistDetailResponse.Genre]?
            let tags: [ArtistDetailResponse.Tag]?
        }
    }

    private struct ArtistSearchResponse: Decodable {
        let artists: [SearchArtist]
        struct SearchArtist: Decodable {
            let id: String
            let name: String
            let score: Int?
        }
    }

    private struct ArtistDetailResponse: Decodable {
        let genres: [Genre]?
        let tags: [Tag]?
        struct Genre: Decodable {
            let name: String
        }
        struct Tag: Decodable {
            let name: String
            let count: Int?
        }
    }

    private static func creditIDs(_ credits: [Response.Recording.ArtistCredit]) -> [UUID]? {
        let ids = credits.compactMap { credit -> UUID? in
            guard let id = credit.artist?.id else { return nil }
            return UUID(uuidString: id)
        }
        return !ids.isEmpty && ids.count == credits.count ? ids : nil
    }

    private struct Response: Decodable {
        let recordings: [Recording]

        struct Recording: Decodable {
            let id: String
            let title: String
            let length: Int?
            let isrcs: [String]?
            let score: Int?
            let artistCredit: [ArtistCredit]
            let releases: [Release]?
            let relations: [PlaybackURLRelation]?

            enum CodingKeys: String, CodingKey {
                case id, title, length, isrcs, score, releases, relations
                case artistCredit = "artist-credit"
            }

            struct ArtistCredit: Decodable {
                let name: String
                let artist: Artist?
                struct Artist: Decodable { let id: String? }
            }

            struct Release: Decodable {
                let date: String?
            }
        }
    }
}

extension MusicBrainzClient {
    private typealias Identity = CatalogArtistIdentityPolicy

    /// Exact reverse URL lookup, then (only if no direct relationship) one
    /// independently linked release and a unique ISRC. No artist name search,
    /// no cache write or fan-out, at most five MusicBrainz requests.
    /// Failure is surfaced to the caller rather than cached as absence.
    func artistIdentity(deezerArtistID: Int64,
                        nativeRecording: CatalogArtistIdentityPolicy.NativeRecording? = nil) async throws
        -> CatalogArtistIdentityPolicy.Decision {
        try await artistAssessment(deezerArtistID: deezerArtistID, nativeRecording: nativeRecording).decision
    }

    func artistAssessment(deezerArtistID: Int64,
                          nativeRecording: CatalogArtistIdentityPolicy.NativeRecording? = nil) async throws
        -> CatalogArtistIdentityPolicy.Assessment {
        try Task.checkCancellation()
        guard deezerArtistID > 0 else { return .init(.unknown) }
        let artistURL = URL(string: "https://www.deezer.com/artist/\(deezerArtistID)")!
        let artistLinks = try await identityURL(artistURL, target: "artist")
        #if METADATA_IDENTITY_LIVE_PACING
        print("M1_PACE_ARTIST_LINKS native=\(deezerArtistID) count=\(artistLinks.count)")
        #endif
        if !artistLinks.isEmpty {
            let relations = artistLinks.map { Identity.ArtistRelation(musicBrainzID: $0, deezerURL: artistURL) }
            return .init(Identity.identify(deezerArtistID: deezerArtistID,
                relations: relations, recordings: [], complete: true), relations: relations)
        }

        guard let native = nativeRecording, native.artistID == deezerArtistID,
              native.albumID > 0, native.durationMS > 0, !native.title.isEmpty else { return .init(.unknown) }
        let code = native.isrc.uppercased()
        guard code.range(of: #"^[A-Z]{2}[A-Z0-9]{3}[0-9]{7}$"#, options: .regularExpression) != nil
        else { return .init(.unknown) }
        let albumURL = URL(string: "https://www.deezer.com/album/\(native.albumID)")!
        let releaseLinks = try await identityURL(albumURL, target: "release")
        #if METADATA_IDENTITY_LIVE_PACING
        print("M1_PACE_RELEASE_LINKS native=\(native.albumID) count=\(releaseLinks.count) ids=\(releaseLinks.map { $0.uuidString }.sorted())")
        #endif
        // One Deezer URL may link two MusicBrainz release entries. Neither is
        // selected as the canonical edition. For artist identity, require every
        // linked release to independently support the same exact recording witness.
        guard (1...2).contains(releaseLinks.count) else { return .init(.unknown) }
        // Reuse the same exact, unfiltered singleton transport as M3.
        let row: MusicBrainzIdentityRecording?
        if recordingEvidenceRequests != nil {
            row = try await exactIdentityRecording(isrc: code)
        } else if let raw = try await identityRecordingRow(code: code),
                  let id = UUID(uuidString: raw.id), let credits = Self.creditIDs(raw.artistCredit),
                  let codes = raw.isrcs, let duration = raw.length {
            // Preserve the legacy non-scoped M1 interpretation; only the scoped
            // owner uses the stricter shared M3 raw recording evidence.
            row = .init(id: id, title: raw.title, artistIDs: credits, isrcs: codes, durationMS: duration)
        } else { row = nil }
        guard let row, row.artistIDs.count == 1,
              let duration = row.durationMS, duration > 0,
              row.isrcs.contains(where: { $0.uppercased() == code })
        else { return .init(.unknown) }
        let recordingID = row.id, recordingArtists = row.artistIDs, isrcs = row.isrcs
        var witnesses: [Identity.RecordingWitness] = []

        // Stable order makes requests and regression traces deterministic.
        for releaseID in releaseLinks.sorted(by: { $0.uuidString < $1.uuidString }) {
            guard let rawRelease = try await identityRequest("release/\(releaseID.uuidString.lowercased())",
                    items: [.init(name: "inc", value: "recordings+artist-credits")]) else { return .init(.unknown) }
            let release = try JSONDecoder().decode(IdentityRelease.self, from: rawRelease)
            guard release.id == releaseID,
                  let releaseArtists = Self.creditIDs(release.artistCredit) else { throw MusicBrainzError.invalidResponse }
            let witness = Identity.RecordingWitness(
                deezerAlbumID: native.albumID, deezerArtistIDs: [native.artistID],
                deezerISRC: code, deezerTitle: native.title, deezerDurationMS: native.durationMS,
                musicBrainzReleaseDeezerURL: albumURL, musicBrainzReleaseArtistIDs: releaseArtists,
                musicBrainzReleaseRecordingIDs: release.media.flatMap { $0.tracks.map(\.recording.id) },
                musicBrainzRecordingArtistIDs: recordingArtists, musicBrainzRecordingID: recordingID,
                musicBrainzISRCs: isrcs, musicBrainzRecordingTitle: row.title,
                musicBrainzDurationMS: duration, uniqueRecording: true)
            guard Identity.identify(deezerArtistID: deezerArtistID, relations: [],
                                    recordings: [witness], complete: true) == .verified(recordingArtists[0])
            else { return .init(.unknown) }
            witnesses.append(witness)
        }
        try Task.checkCancellation()
        return .init(.verified(recordingArtists[0]), native: native, recordings: witnesses,
                     releaseIDs: releaseLinks.sorted { $0.uuidString < $1.uuidString })
    }

    /// No filtering into a singleton; this lookup returns a list, not a ranked search.
    private func identityRecordingRow(code: String) async throws -> Response.Recording? {
        guard let data = try await identityRequest("isrc/\(code)",
            items: [.init(name: "inc", value: "artist-credits+isrcs")]) else { return nil }
        let payload = try JSONDecoder().decode(IdentityRecordingResponse.self, from: data)
        #if METADATA_IDENTITY_LIVE_PACING
        print("M1_PACE_ISRC_ROWS code=\(code) count=\(payload.recordings.count)")
        #endif
        guard payload.offset.map({ $0 == 0 }) ?? true,
              payload.count.map({ $0 == payload.recordings.count }) ?? true,
              payload.recordingCount.map({ $0 == payload.recordings.count }) ?? true,
              payload.recordings.count == 1 else { return nil }
        return payload.recordings.first
    }

    /// Scoped evidence for metadata identity only. No title search, retry,
    /// legacy cache read/write, or inferred ISRC/credit. One network request.
    func exactIdentityRecording(isrc: String) async throws -> MusicBrainzIdentityRecording? {
        try Task.checkCancellation()
        guard let code = TextMatch.cataloguePlaybackISRC(isrc) else { return nil }
        if let requests = recordingEvidenceRequests {
            return try await requests.value(for: .init(canonicalISRC: code)) {
                try await self.loadExactIdentityRecording(code: code)
            }
        }
        return try await loadExactIdentityRecording(code: code)
    }

    private func loadExactIdentityRecording(code: String) async throws -> MusicBrainzIdentityRecording? {
        guard let row = try await identityRecordingRow(code: code),
              let id = UUID(uuidString: row.id),
              !TextMatch.normalize(row.title).isEmpty,
              let ids = Self.creditIDs(row.artistCredit), Set(ids).count == ids.count,
              let codes = row.isrcs,
              codes.contains(where: { TextMatch.cataloguePlaybackISRC($0) == code }),
              let duration = row.length, duration > 0 else { return nil }
        return .init(id: id, title: row.title, artistIDs: ids, isrcs: codes, durationMS: duration)
    }

    private struct PlaybackURLRelation: Decodable {
        let type: String
        let targetType: String
        let ended: Bool?
        let url: Resource?
        struct Resource: Decodable { let resource: String }
        enum CodingKeys: String, CodingKey {
            case type, ended, url
            case targetType = "target-type"
        }
    }

    /// One rate-gated exact-ISRC request, not a title search. Raw aliases and
    /// links must come from the same unique recording row.
    func playbackWitness(trackID: String, title: String, artists: [String], duration: Int,
                         isrc: String) async throws -> CatalogueRecordingWitness? {
        guard let code = TextMatch.cataloguePlaybackISRC(isrc),
              trackID.range(of:#"^[1-9][0-9]{0,18}$"#,options:.regularExpression) != nil,
              (1...86400).contains(duration), (1...16).contains(artists.count) else { return nil }
        guard let data = try await identityRequest("isrc/\(code)", items:[
            .init(name:"inc",value:"artist-credits+isrcs+url-rels")
        ]) else { return nil }
        try Task.checkCancellation()
        return try Self.decodePlaybackWitness(data,trackID:trackID,title:title,artists:artists,duration:duration,code:code)
    }

    static func decodePlaybackWitness(_ data: Data, trackID: String, title: String, artists: [String],
                                      duration: Int, code: String) throws -> CatalogueRecordingWitness? {
        let payload = try JSONDecoder().decode(IdentityRecordingResponse.self,from:data)
        guard payload.offset.map({ $0 == 0 }) ?? true,
              payload.count.map({ $0 == 1 }) ?? true,
              payload.recordingCount.map({ $0 == 1 }) ?? true,
              payload.recordings.count == 1, let row = payload.recordings.first,
              let recordingID = UUID(uuidString:row.id),
              let artistIDs = Self.creditIDs(row.artistCredit), Set(artistIDs).count == artistIDs.count,
              let rawCodes = row.isrcs, let length = row.length else { return nil }
        var youtube = Set<String>()
        var deezer = false
        for relation in row.relations ?? [] where relation.targetType == "url" &&
                relation.ended != true && ["free streaming","streaming"].contains(relation.type) {
            guard let raw = relation.url?.resource else { continue }
            if let id = CatalogueRecordingWitness.youtubeMusicID(raw) { youtube.insert(id) }
            if let parts = URLComponents(string:raw), parts.scheme == "https",
               ["deezer.com","www.deezer.com"].contains(parts.host?.lowercased() ?? ""),
               parts.user == nil, parts.password == nil, parts.port == nil,
               parts.query == nil, parts.path == "/track/" + trackID { deezer = true }
        }
        return CatalogueRecordingWitness(recordingID:recordingID,selectedTitle:title,selectedArtists:artists,
            selectedDuration:duration,selectedISRC:code,recordingTitle:row.title,
            recordingArtists:row.artistCredit.map(\.name),recordingDurationMS:length,
            rawISRCs:rawCodes,youtubeIDs:youtube,exactDeezerRelation:deezer)
    }

    private struct IdentityRecordingResponse: Decodable {
        let recordings: [Response.Recording]
        let count: Int?
        let offset: Int?
        let recordingCount: Int?
        enum CodingKeys: String, CodingKey {
            case recordings, count, offset
            case recordingCount = "recording-count"
        }
    }

    func identityURL(_ resource: URL, target: String) async throws -> Set<UUID> {
        try Task.checkCancellation()
        if let requests = urlRelationRequests, let type = MusicBrainzURLRelationKey.Target(rawValue: target) {
            return try await requests.value(for: .init(resource: resource.absoluteString, target: type)) {
                let ids = try await self.loadIdentityURL(resource, target: target)
                // Empty includes 404 and no qualifying relations; never retain it.
                return ids.isEmpty ? nil : ids
            } ?? []
        }
        return try await loadIdentityURL(resource, target: target)
    }

    private func loadIdentityURL(_ resource: URL, target: String) async throws -> Set<UUID> {
        guard let data = try await identityRequest("url", items: [
            .init(name: "resource", value: resource.absoluteString),
            .init(name: "inc", value: target + "-rels")
        ]) else { return [] }
        let response = try JSONDecoder().decode(IdentityURLResponse.self, from: data)
        guard response.resource == resource.absoluteString else { throw MusicBrainzError.invalidResponse }
        var ids = Set<UUID>()
        for row in response.relations where row.targetType == target && row.ended != true {
            guard ["free streaming", "streaming"].contains(row.type) else { continue }
            guard let id = target == "artist" ? row.artist?.id : row.release?.id else {
                throw MusicBrainzError.invalidResponse
            }
            ids.insert(id)
        }
        return ids
    }

    func identityRequest(_ path: String, items: [URLQueryItem]) async throws -> Data? {
        try Task.checkCancellation()
        var parts = URLComponents(string: "https://musicbrainz.org/ws/2/" + path)
        parts?.queryItems = items + [.init(name: "fmt", value: "json")]
        guard let url = parts?.url else { throw MusicBrainzError.invalidResponse }
        await MusicBrainzGate.shared.wait()
        try Task.checkCancellation()
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        #if METADATA_IDENTITY_LIVE_PACING
        let sentAt = Date()
        let sentClock = ContinuousClock.now
        print("M1_PACE_SEND unix=\(sentAt.timeIntervalSince1970) path=\(path)")
        #endif
        let (data, response) = try await session.data(for: request)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw MusicBrainzError.invalidResponse }
        #if METADATA_IDENTITY_LIVE_PACING
        let receivedAt = Date()
        let elapsed = sentClock.duration(to: ContinuousClock.now)
        let retryAfter = http.value(forHTTPHeaderField: "Retry-After") ?? "none"
        print("M1_PACE_RECEIVE unix=\(receivedAt.timeIntervalSince1970) path=\(path) HTTP=\(http.statusCode) elapsed=\(elapsed) Retry-After=\(retryAfter)")
        // Isolated live diagnostic only. Wait after receiving the whole response,
        // in addition to the unchanged shared gate. Never retry any refusal.
        if http.statusCode == 404 || (200..<300).contains(http.statusCode) {
            let pauseClock = ContinuousClock.now
            try await Task.sleep(for: .seconds(2))
            print("M1_PACE_WAIT elapsed=\(pauseClock.duration(to: ContinuousClock.now)) path=\(path)")
        }
        #endif
        if http.statusCode == 404 { return nil }
        // Partial/no-content success is not a complete identity response.
        guard http.statusCode == 200 else { throw MusicBrainzError.http(http.statusCode) }
        return data
    }

    private struct IdentityURLResponse: Decodable {
        let resource: String
        let relations: [Relation]
        struct Relation: Decodable {
            let type: String
            let targetType: String
            let ended: Bool?
            let artist: Entity?
            let release: Entity?
            enum CodingKeys: String, CodingKey {
                case type, ended, artist, release
                case targetType = "target-type"
            }
        }
        struct Entity: Decodable { let id: UUID }
    }

    private struct IdentityRelease: Decodable {
        let id: UUID
        let artistCredit: [Response.Recording.ArtistCredit]
        let media: [Medium]
        enum CodingKeys: String, CodingKey {
            case id, media
            case artistCredit = "artist-credit"
        }
        struct Medium: Decodable {
            let tracks: [Track]
            struct Track: Decodable {
                let recording: Recording
                struct Recording: Decodable { let id: UUID }
            }
        }
    }
}
