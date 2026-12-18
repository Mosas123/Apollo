import Foundation

struct AddonPlaybackRef: Codable, Sendable, Equatable {
    let k: String
    let t: String
    let i: String
}

enum AddonPlaybackID {
    static let prefix = "addon:"

    static func encode(key: String, type: String, id: String) -> String {
        let ref = AddonPlaybackRef(k: key, t: type, i: id)
        let data = (try? JSONEncoder().encode(ref)) ?? Data()
        return prefix + data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func decode(_ raw: String) -> AddonPlaybackRef? {
        guard raw.hasPrefix(prefix) else { return nil }
        var base = String(raw.dropFirst(prefix.count))
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        while base.count % 4 != 0 { base += "=" }
        guard let data = Data(base64Encoded: base) else { return nil }
        return try? JSONDecoder().decode(AddonPlaybackRef.self, from: data)
    }
}

enum MusicAddonClientError: Error, Equatable {
    case unsupportedProtocol
    case invalidURL
    case noResults
    case noStream
    case expiredStream
    case invalidExpiry
}

enum EclipseRecordingIdentity {
    static func isDifferentStreamIdentity(candidateID: String, candidateType: String,
                                          attemptedID: String, attemptedType: String) -> Bool {
        candidateID != attemptedID || candidateType != attemptedType
    }

    /// Missing or malformed codes are not proof of a mismatch.
    /// A matching code never bypasses the independent metadata checks.
    static func allowsCandidate(wanted: String?, candidate: String?) -> Bool {
        guard let wanted = normalizedISRC(wanted),
              let candidate = normalizedISRC(candidate) else { return true }
        return wanted == candidate
    }

    static func resolveQuery(title: String, artist: String, durationSeconds: Int?, isrc: String?) -> [URLQueryItem] {
        var query = [
            URLQueryItem(name: "title", value: title),
            URLQueryItem(name: "artist", value: artist)
        ]
        if let durationSeconds, durationSeconds > 0,
           durationSeconds <= Int.max / 1_000 {
            query.append(URLQueryItem(name: "durationMs", value: String(durationSeconds * 1_000)))
        }
        if let code = normalizedISRC(isrc) {
            query.append(URLQueryItem(name: "isrc", value: code))
        }
        return query
    }

    /// A legacy resolver may reject an unfamiliar query parameter.
    /// Retry once without ISRC only for a possible parameter rejection,
    /// never for authentication, rate limits, server or transport failures.
    static func allowsLegacyResolveRetry(isrc: String?, status: Int, cancelled: Bool) -> Bool {
        !cancelled && normalizedISRC(isrc) != nil && (status == 400 || status == 422)
    }

    /// Use an optional lookup only to break an ambiguity among already
    /// verified candidates that lack a positive ISRC match.
    static func shouldLookupRecordingID(wanted: String?, candidateCodes: [String?]) -> Bool {
        guard let wanted = normalizedISRC(wanted), candidateCodes.count > 1 else { return false }
        return !candidateCodes.contains { normalizedISRC($0) == wanted }
    }

    static func corroboratesLookupID(_ lookupID: String?, candidateID: String, verified: Bool) -> Bool {
        verified && lookupID != nil && lookupID == candidateID
    }

    /// The lookup response is only an opaque ID, never a verified track.
    static func lookupTrackID(data: Data) -> String? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        // Explicit null means a miss. Reject contradictory aliases.
        if root["trackId"] is NSNull || root["id"] is NSNull { return nil }
        if root["trackId"] != nil && !(root["trackId"] is String) { return nil }
        if root["id"] != nil && !(root["id"] is String) { return nil }
        let primary = root["trackId"] as? String
        let alias = root["id"] as? String
        if let primary, let alias, primary != alias { return nil }
        guard let id = primary ?? alias, !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return id
    }

    static func cacheComponent(_ raw: String?) -> String {
        normalizedISRC(raw) ?? ""
    }

    /// Accept canonical ASCII ISRCs and their hyphenated display form.
    /// Never infer an identifier from a title or a provider track ID.
    static func normalizedISRC(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.utf8.allSatisfy({ $0 < 128 }) else { return nil }
        let upper = trimmed.uppercased()
        let bytes = Array(upper.utf8)
        let canonical: String
        if bytes.count == 15, bytes[2] == 45, bytes[6] == 45, bytes[9] == 45 {
            canonical = upper.replacingOccurrences(of: "-", with: "")
        } else {
            canonical = upper
        }
        let code = Array(canonical.utf8)
        guard code.count == 12 else { return nil }
        func letter(_ x: UInt8) -> Bool { (65...90).contains(x) }
        func digit(_ x: UInt8) -> Bool { (48...57).contains(x) }
        guard code.prefix(2).allSatisfy(letter),
              code[2..<5].allSatisfy({ letter($0) || digit($0) }),
              code[5...].allSatisfy(digit) else { return nil }
        return canonical
    }
}

struct AddonTrack: Sendable, Equatable {
    let installationKey: String
    let type: String
    let id: String
    let title: String
    let poster: URL?
    let detail: String?
    var artist: String? = nil
    var album: String? = nil
    var durationSeconds: Int? = nil
    var isAtmos: Bool = false
    var isHiRes: Bool = false
    var isAtmosOnly: Bool = false
    var isrc: String? = nil
}

struct AddonAlbum: Sendable, Equatable {
    let installationKey: String
    let id: String
    let title: String
    let artist: String?
    let trackCount: Int?
    let year: Int?
}

enum AddonStreamQuality: String, Sendable {
    case max
    case hires
    case lossless
    case high
}

/// Search-tier hint for Eclipse addons. Without it NullBeat serves its MAX
/// (hi-res) master in Auto, bypassing the independent Hi-Res opt-in.
private enum AddonSearchQualityHint {
    static func item(requestedQuality: AddonStreamQuality? = nil) -> URLQueryItem? {
        // Automatic canonical playback supplies the actual attempt tier.
        // Ordinary addon browsing retains its existing settings-driven hint.
        if let requestedQuality {
            return URLQueryItem(name: "quality", value: requestedQuality.rawValue)
        }
        let settings = SettingsStore.shared
        let value: String?
        switch settings.activeStreamingMode {
        case .off:
            value = nil
        case .high:
            value = "high"
        case .cd:
            value = "lossless"
        case .auto where !settings.activeStreamingAllowsLossless:
            value = "high"
        case .auto, .lossless:
            if settings.preferAtmos && settings.activeStreamingPreferHiRes {
                // "max" only with both opt-ins: alone it may return hi-res
                // even when Hi-Res is off. Atmos alone uses the resolve flag.
                value = "max"
            } else if settings.activeStreamingPreferHiRes {
                value = "hires"
            } else {
                value = "lossless"
            }
        }
        guard let value else { return nil }
        return URLQueryItem(name: "quality", value: value)
    }
}

struct AddonStream: Sendable {
    enum Kind: Sendable {
        case url(URL)
        case youtube(String)
    }
    let kind: Kind
    let mimeType: String
    let bitrate: Int
    /// "Lossless" / "High" / "Standard" derived from the stream metadata.
    let qualityTier: String
    /// The addon warns the file needs its own decryption; refuse it.
    var isEncrypted: Bool = false
    var sampleRateHz: Int? = nil
    var bitDepth: Int? = nil
    /// 24-bit / >48 kHz copy (the addon reports "hires"), as opposed to CD.
    var isHiRes: Bool = false
    /// Declared file size, when the addon reports it.
    var sizeBytes: Int? = nil
    // Absolute expiry supplied by Eclipse, never inferred from a URL.
    var expiresAt: Date? = nil

    func isFresh(at now: Date = Date()) -> Bool {
        expiresAt.map { $0 > now } ?? true
    }
}

/// Short-lived cache for addon search/album responses. Stream URLs are never
/// cached: they are short-lived and must be minted per playback/download.
actor AddonResponseCache {
    static let shared = AddonResponseCache()

    private struct Entry {
        let data: Data
        let at: Date
    }

    private var entries: [String: Entry] = [:]
    private var totalBytes = 0
    private let ttl: TimeInterval = 300
    private let maxEntries = 64
    private let maxBytes = 16 * 1024 * 1024

    private func remove(_ key: String) {
        if let old = entries.removeValue(forKey: key) {
            totalBytes -= old.data.count
        }
    }

    func data(for key: String) -> Data? {
        guard let entry = entries[key] else { return nil }
        guard Date().timeIntervalSince(entry.at) < ttl else {
            remove(key)
            return nil
        }
        return entry.data
    }

    func store(_ data: Data, for key: String) {
        guard data.count <= maxBytes else { return }
        let now = Date()
        let expired = entries.filter { now.timeIntervalSince($0.value.at) >= ttl }.map { $0.key }
        for expiredKey in expired { remove(expiredKey) }
        remove(key)
        // Evict oldest entries rather than clearing unrelated cached albums.
        while entries.count >= maxEntries || totalBytes > maxBytes - data.count {
            guard let oldest = entries.min(by: { $0.value.at < $1.value.at })?.key else { break }
            remove(oldest)
        }
        entries[key] = Entry(data: data, at: now)
        totalBytes += data.count
    }

}

/// Read-only client for Stremio music addons. It only calls `catalog/.../search`
/// and `stream/...` and never executes provider code.
actor MusicAddonClient {
    let installation: MusicAddonInstallation
    private let baseURL: URL
    private let catalogTypes: [String]
    private let searchCatalogs: [StremioDescriptor.Catalog]
    /// Eclipse-style addons expose a `search` resource and `/search?q=` +
    /// `/stream/<id>` (Nebula, NullBeat) instead of Stremio catalogs.
    private let eclipseMode: Bool

    init(installation: MusicAddonInstallation) throws {
        guard installation.manifest.protocolKind == .stremio,
              let descriptor = installation.manifest.stremio else {
            throw MusicAddonClientError.unsupportedProtocol
        }
        self.installation = installation
        self.baseURL = installation.manifestURL.deletingLastPathComponent()
        let preferred = ["track", "song", "music", "audio"]
        let available = Set(descriptor.types.map { $0.lowercased() })
        let types = preferred.filter { available.contains($0) }
        let finalTypes = types.isEmpty ? descriptor.types.map { $0.lowercased() } : types
        self.catalogTypes = finalTypes
        let searchable = descriptor.catalogs.filter { catalog in
            catalog.extra?.contains { $0.name.lowercased() == "search" } == true
        }
        let preferredCatalogs = searchable.filter { finalTypes.contains($0.type.lowercased()) }
        self.searchCatalogs = preferredCatalogs.isEmpty ? searchable : preferredCatalogs
        // NullBeat (and other Eclipse addons) also publish browse catalogs with
        // no search extra; the `search` resource is what tells them apart from
        // Stremio addons, which always search through a catalog.
        self.eclipseMode = descriptor.usesEclipseRouting
    }

    var installationKey: String { installation.key }
    var name: String { installation.manifest.name }

    /// Some addons advertise `contentType: music` but their search catalog is
    /// a movie/series index (PencariMovie does exactly that). Only music items
    /// are safe to show, play or download.
    static let musicTypes: Set<String> = ["track", "music", "audio", "song"]

    /// Music addons that wrap tracks as `movie`/`series` items (the Stremio
    /// convention PencariMusic uses). Only trust that when the manifest says
    /// its content type is music, so film addons stay out.
    private var allowsWrappedTrackTypes: Bool {
        (installation.manifest.stremio?.contentType ?? "").lowercased() == "music"
    }

    private func isMusicItemType(_ type: String) -> Bool {
        let lower = type.lowercased()
        if Self.musicTypes.contains(lower) { return true }
        return allowsWrappedTrackTypes && (lower == "movie" || lower == "series")
    }

#if PM01_CAPTURE
    private func captureRawAddon(_ items: [[String: Any]], wrapper: Bool = false) {
        guard let trace = PM01Capture.current else { return }
        let rows = items.prefix(24).enumerated().map { index, item in
            let raw = PM01Capture.Metadata(
                id: (item["id"] as? String).flatMap { PM01Capture.addonID(installation: installation.key, id: $0) },
                title: item[wrapper ? "name" : "title"] as? String,
                artists: (item["artist"] as? String).map { [$0] } ?? [],
                creditForm: wrapper ? "rawWrapper" : "rawFlattened",
                album: item["album"] as? String,
                duration: PM01Capture.duration(item["duration"]) ?? PM01Capture.duration((item["durationMs"] as? Int).map { $0 / 1000 }),
                isrc: item["isrc"] as? String, media: item["type"] as? String,
                isHiRes: item["isHiRes"] as? Bool, isAtmos: item["isAtmos"] as? Bool,
                isAtmosOnly: item["isAtmosOnly"] as? Bool)
            return PM01Capture.Row(index, raw)
        }
        PM01Capture.emit(trace, .raw, .returned, rows: rows, totalRows: items.count)
    }
#endif

    func search(_ query: String, limit: Int = 20, requestedQuality: AddonStreamQuality? = nil) async throws -> [AddonTrack] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return [] }
        if eclipseMode {
            // A resolver-only Eclipse addon may have no /search route.
            guard installation.manifest.stremio?.offers("search") == true else {
                return []
            }
            return try await eclipseSearch(term, limit: limit, requestedQuality: requestedQuality)
        }
        guard !searchCatalogs.isEmpty else { return [] }
        var tracks: [AddonTrack] = []
        var seen = Set<String>()

        for catalog in searchCatalogs.prefix(3) {
            guard let encoded = term.addingPercentEncoding(
                withAllowedCharacters: CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))
            ) else { continue }
            let url = baseURL
                .appendingPathComponent("catalog")
                .appendingPathComponent(catalog.type)
                .appendingPathComponent(catalog.id)
                .appendingPathComponent("search=\(encoded).json")
            guard let data = await cachedFetch(url, key: "catalog|\(url.absoluteString)"),
                  let object = try? JSONSerialization.jsonObject(with: data),
                  let root = object as? [String: Any],
                  let metas = root["metas"] as? [[String: Any]] else { continue }
#if PM01_CAPTURE
            captureRawAddon(metas, wrapper: true)
#endif
            for meta in metas {
                guard let id = meta["id"] as? String,
                      let name = meta["name"] as? String,
                      !name.isEmpty else { continue }
                let type = ((meta["type"] as? String) ?? catalog.type).lowercased()
                guard isMusicItemType(type) else { continue }
                let key = "\(type)|\(id)"
                guard seen.insert(key).inserted else { continue }
                let posterString = (meta["poster"] as? String) ?? (meta["logo"] as? String)
                let detail = (meta["description"] as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                // Wrapper addons title tracks as "Artist - Title" and put the
                // duration in the description ("FLAC · LOSSLESS · 25 MB · 4:04").
                var title = name
                var artist: String? = nil
                if allowsWrappedTrackTypes, let split = Self.splitArtistTitle(name) {
                    artist = split.artist
                    title = split.title
                }
                let duration = Self.parseDurationSeconds(meta["duration"])
                    ?? (allowsWrappedTrackTypes ? Self.durationFromDescription(detail) : nil)
                tracks.append(AddonTrack(
                    installationKey: installation.key,
                    type: type,
                    id: id,
                    title: title,
                    poster: posterString.flatMap(URL.init(string:)),
                    detail: (detail?.isEmpty == false) ? detail : nil,
                    artist: artist,
                    durationSeconds: duration
                ))
                if tracks.count >= limit { return tracks }
            }
        }
        return tracks
    }

    private func eclipseSearch(_ term: String, limit: Int, requestedQuality: AddonStreamQuality?) async throws -> [AddonTrack] {
        var components = URLComponents(
            url: baseURL.appendingPathComponent("search"),
            resolvingAgainstBaseURL: false
        )
        var items = [URLQueryItem(name: "q", value: term)]
        // Ask for the CD/lossless tier instead of letting NullBeat default to
        // its MAX/hi-res master; Atmos and High are explicit opt-ins.
        if let hint = AddonSearchQualityHint.item(requestedQuality: requestedQuality) { items.append(hint) }
        components?.queryItems = items
        guard let url = components?.url,
              let data = await cachedFetch(url, key: "search|\(url.absoluteString)"),
              let object = try? JSONSerialization.jsonObject(with: data),
              let root = object as? [String: Any],
              let tracks = root["tracks"] as? [[String: Any]] else { return [] }
#if PM01_CAPTURE
        captureRawAddon(Array(tracks.prefix(limit)))
#endif
        return tracks.prefix(limit).compactMap { track in
            guard let id = track["id"] as? String,
                  let title = track["title"] as? String else { return nil }
            let artist = track["artist"] as? String
            let album = track["album"] as? String
            let duration = Self.parseDurationSeconds(track["duration"])
            let artwork = (track["artworkURL"] as? String) ?? (track["coverURL"] as? String)
            return AddonTrack(
                installationKey: installation.key,
                type: "track",
                id: id,
                title: title,
                poster: artwork.flatMap(URL.init(string:)),
                detail: album,
                artist: artist,
                album: album,
                durationSeconds: duration,
                isAtmos: (track["isAtmos"] as? Bool) ?? false,
                isHiRes: (track["isHiRes"] as? Bool) ?? false,
                isAtmosOnly: (track["isAtmosOnly"] as? Bool) ?? false,
                isrc: EclipseRecordingIdentity.normalizedISRC(track["isrc"] as? String)
            )
        }
    }

    /// Addons disagree on durations: numbers, "370", "6:10" or "1:02:03".
    private static func parseDurationSeconds(_ value: Any?) -> Int? {
        switch value {
        case let seconds as Int: return seconds
        case let seconds as Double: return Int(seconds)
        case let text as String:
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if let seconds = Int(trimmed) { return seconds }
            let parts = trimmed.split(separator: ":").compactMap { Int($0) }
            guard (1...3).contains(parts.count) else { return nil }
            return parts.reduce(0) { $0 * 60 + $1 }
        default: return nil
        }
    }

    /// Resolve a recording through the explicit Eclipse identity API before
    /// launching multiple fuzzy text searches. An addon that declares only
    /// "resolve" can still provide audio to Apollo's normal playback queue.
    /// Caller must independently verify title, artist and duration before
    /// trusting the returned track ID; no URL is stored or executed here.
    func resolveIdentity(
        title: String,
        artist: String,
        durationSeconds: Int?,
        isrc: String? = nil
    ) async -> AddonTrack? {
        guard eclipseMode,
              installation.manifest.stremio?.offers("resolve") == true,
              !title.isEmpty, !artist.isEmpty else { return nil }
        var components = URLComponents(
            url: baseURL.appendingPathComponent("resolve"),
            resolvingAgainstBaseURL: false
        )
        components?.queryItems = EclipseRecordingIdentity.resolveQuery(
            title: title, artist: artist, durationSeconds: durationSeconds, isrc: isrc
        )
        guard let url = components?.url, !Task.isCancelled,
              let first = await fetchResolveReply(url), !Task.isCancelled else { return nil }
        let data: Data
        if EclipseRecordingIdentity.allowsLegacyResolveRetry(
            isrc: isrc, status: first.status, cancelled: Task.isCancelled
        ) {
            components?.queryItems = EclipseRecordingIdentity.resolveQuery(
                title: title, artist: artist, durationSeconds: durationSeconds, isrc: nil
            )
            guard let legacyURL = components?.url, !Task.isCancelled,
                  let legacy = await fetchResolveReply(legacyURL), !Task.isCancelled,
                  (200..<300).contains(legacy.status) else { return nil }
            data = legacy.data
        } else {
            guard (200..<300).contains(first.status) else { return nil }
            data = first.data
        }
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let root = object as? [String: Any],
              let item = root["item"] as? [String: Any],
              let id = item["id"] as? String, !id.isEmpty,
              let resolvedTitle = item["title"] as? String,
              let resolvedArtist = item["artist"] as? String,
              !resolvedTitle.isEmpty, !resolvedArtist.isEmpty else {
            return nil
        }
#if PM01_CAPTURE
        captureRawAddon([item])
#endif
        let type = ((item["type"] as? String) ?? "track").lowercased()
        guard isMusicItemType(type) else { return nil }
        let duration: Int? = Self.parseDurationSeconds(item["duration"])
            ?? (item["durationMs"] as? Int).map { $0 / 1_000 }
        let poster = item["artworkURL"] as? String
        return AddonTrack(
            installationKey: installation.key,
            type: type,
            id: id,
            title: resolvedTitle,
            poster: poster.flatMap(URL.init(string:)),
            detail: item["album"] as? String,
            artist: resolvedArtist,
            album: item["album"] as? String,
            durationSeconds: duration,
            isrc: EclipseRecordingIdentity.normalizedISRC(item["isrc"] as? String)
        )
    }

    /// Optional lookup for callers that already have independently verified
    /// candidates. Never construct an AddonTrack from an ID-only response.
    func lookupRecordingID(isrc: String?) async -> String? {
        guard eclipseMode, installation.manifest.stremio?.offers("isrc") == true,
              let code = EclipseRecordingIdentity.normalizedISRC(isrc),
              !Task.isCancelled else { return nil }
        var components = URLComponents(url: baseURL.appendingPathComponent("resolve-isrc"),
                                       resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "isrc", value: code)]
        guard let url = components?.url else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 3
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (data, http) = try? await Self.boundedJSON(request),
              !Task.isCancelled, (200..<300).contains(http.statusCode) else { return nil }
        return EclipseRecordingIdentity.lookupTrackID(data: data)
    }

    /// Albums returned by the same search call (Eclipse addons only).
    func searchAlbums(_ query: String, limit: Int = 8) async -> [AddonAlbum] {
        guard eclipseMode,
              installation.manifest.stremio?.offers("search") == true else { return [] }
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return [] }
        var components = URLComponents(
            url: baseURL.appendingPathComponent("search"),
            resolvingAgainstBaseURL: false
        )
        components?.queryItems = [URLQueryItem(name: "q", value: term)]
        guard let url = components?.url,
              let data = await cachedFetch(url, key: "search|\(url.absoluteString)"),
              let object = try? JSONSerialization.jsonObject(with: data),
              let root = object as? [String: Any],
              let raw = root["albums"] as? [[String: Any]] else { return [] }
        var albums: [AddonAlbum] = []
        for album in raw.prefix(limit) {
            guard let id = album["id"] as? String,
                  let title = album["title"] as? String,
                  !title.isEmpty else { continue }
            albums.append(AddonAlbum(
                installationKey: installation.key,
                id: id,
                title: title,
                artist: album["artist"] as? String,
                trackCount: album["trackCount"] as? Int,
                year: album["year"] as? Int
            ))
        }
        return albums
    }

    /// Full track list for an album (Eclipse addons cap it at 20 tracks).
    func albumTracks(id: String) async throws -> [AddonTrack] {
        guard eclipseMode,
              let url = EclipseAddonURL.resource(
                baseURL: baseURL, resource: "album", id: id
              ) else {
            return []
        }
        guard let data = await cachedFetch(url, key: "album|\(url.absoluteString)"),
              let object = try? JSONSerialization.jsonObject(with: data),
              let root = object as? [String: Any],
              let raw = root["tracks"] as? [[String: Any]] else {
            throw MusicAddonClientError.noResults
        }
#if PM01_CAPTURE
        captureRawAddon(raw)
#endif
        return raw.compactMap { track in
            guard let trackId = track["id"] as? String,
                  let title = track["title"] as? String,
                  !title.isEmpty else { return nil }
            return AddonTrack(
                installationKey: installation.key,
                type: "track",
                id: trackId,
                title: title,
                poster: (track["artworkURL"] as? String).flatMap(URL.init(string:)),
                detail: track["album"] as? String,
                artist: track["artist"] as? String,
                album: track["album"] as? String,
                durationSeconds: Self.parseDurationSeconds(track["duration"]),
                isAtmos: (track["isAtmos"] as? Bool) ?? false,
                isHiRes: (track["isHiRes"] as? Bool) ?? false,
                isAtmosOnly: (track["isAtmosOnly"] as? Bool) ?? false,
                isrc: EclipseRecordingIdentity.normalizedISRC(track["isrc"] as? String)
            )
        }
    }

    func resolveStream(
        type: String,
        id: String,
        preferAtmos: Bool = false,
        quality: AddonStreamQuality = .max,
        allowHiRes: Bool = false,
        requireLossless: Bool = false,
        priority: EclipseStreamGate.Priority = .normal
    ) async throws -> AddonStream {
        if eclipseMode {
            // Shared across client instances, including preload and recovery.
            // Do not occupy a slot for catalogue calls or media byte ranges.
            do {
                let stream = try await eclipseStream(id: id, preferAtmos: preferAtmos, quality: quality, priority: priority)
                Log.player.info("ECLIPSE_RESOLVE outcome=success")
                return stream
            } catch {
                let diagnostic = EclipseResolutionDiagnostic.classify(error)
                Log.player.info(diagnostic.message)
                throw error
            }
        }
        return try await stremioStream(
            type: type, id: id, preferAtmos: preferAtmos,
            quality: quality, allowHiRes: allowHiRes,
            requireLossless: requireLossless
        )
    }

    private func eclipseStream(
        id: String,
        preferAtmos: Bool,
        quality: AddonStreamQuality,
        priority: EclipseStreamGate.Priority
    ) async throws -> AddonStream {
        // Addons that carry Dolby Atmos copies (NullBeat) switch between the
        // Atmos and the plain FLAC master with this flag.
        // Encode the track ID exactly once; using an already percent-escaped
        // ID with URL.appendingPathComponent double-encodes ':' into '%253A'.
        guard let url = EclipseAddonURL.resource(
            baseURL: baseURL,
            resource: "stream",
            id: id,
            queryItems: [
                URLQueryItem(name: "atmos", value: preferAtmos ? "true" : "false"),
                URLQueryItem(name: "quality", value: quality.rawValue)
            ]
        ) else {
            throw MusicAddonClientError.invalidURL
        }
        let data = try await fetchEclipseStream(url, priority: priority)
        guard
              let object = try? JSONSerialization.jsonObject(with: data),
              let root = object as? [String: Any],
              let raw = root["url"] as? String,
              let streamURL = URL(string: raw),
              let scheme = streamURL.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              streamURL.user == nil, streamURL.password == nil else {
            throw MusicAddonClientError.noStream
        }
        let expiresAt: Date?
        if let rawExpiry = root["expiresAt"], !(rawExpiry is NSNull) {
            guard let seconds = rawExpiry as? Double, seconds.isFinite else {
                throw MusicAddonClientError.invalidExpiry
            }
            guard seconds > Date().timeIntervalSince1970 else {
                throw MusicAddonClientError.expiredStream
            }
            expiresAt = Date(timeIntervalSince1970: seconds)
        } else {
            expiresAt = nil
        }
        let format = ((root["format"] as? String) ?? (root["codec"] as? String) ?? "")
            .lowercased()
        let quality = ((root["quality"] as? String) ?? "").lowercased()
        let encrypted = (root["encrypted"] as? Bool) ?? false
        let bitDepth = root["bitDepth"] as? Int
        let sampleRate = root["sampleRate"] as? Int
        let rawBitrate = (root["bitrate"] as? Int) ?? (root["kbps"] as? Int)
        let hiRes = quality.contains("hires") || quality.contains("hi-res")
            || (bitDepth ?? 0) >= 24 || (sampleRate ?? 0) > 48_000
        let size = root["size"] as? Int
        let haystack = format + " " + quality
        if haystack.contains("atmos") || haystack.contains("eac3")
            || haystack.contains("e-ac-3") || haystack.contains("ec-3")
            || haystack.contains("dolby") {
            return AddonStream(
                kind: .url(streamURL),
                mimeType: "audio/mp4",
                bitrate: 768_000,
                qualityTier: "Atmos",
                isEncrypted: encrypted,
                sampleRateHz: sampleRate,
                bitDepth: bitDepth,
                sizeBytes: size,
                expiresAt: expiresAt
            )
        }
        // A CD/HiFi label is a provisional lossless offer, not proof of FLAC.
        // Do not reinterpret explicitly lossy codec/container hints as FLAC.
        let extensionHint = streamURL.pathExtension.lowercased()
        let lossyHint = ["aac","mp3","opus","ogg","m4a","mp4","mpeg"].contains(extensionHint)
            || ["aac","mp3","opus","vorbis","mpeg"].contains(where:{ format.contains($0) })
        let cdHiFi = AddonStreamQualityPolicy.hasCDHiFiHint(quality) && !lossyHint
        if haystack.contains("flac") || haystack.contains("lossless") || haystack.contains("hires") || haystack.contains("hi-res") || cdHiFi {
            return AddonStream(
                kind: .url(streamURL),
                mimeType: "audio/flac",
                bitrate: 0,
                qualityTier: "Lossless",
                isEncrypted: encrypted,
                sampleRateHz: sampleRate,
                bitDepth: bitDepth,
                isHiRes: hiRes,
                sizeBytes: size,
                expiresAt: expiresAt
            )
        }
        let ext = streamURL.pathExtension.lowercased()
        let parsedBitrate = Self.parsedBitrate(
            from: haystack,
            urlText: streamURL.absoluteString.lowercased(),
            explicit: rawBitrate
        )
        let isLow = haystack.contains("low") || (parsedBitrate > 0 && parsedBitrate < 160_000)
        if !isLow && (
            parsedBitrate >= 160_000
                || haystack.contains("high")
                || haystack.contains("aac")
                || ext == "m4a"
                || ext == "aac"
        ) {
            let resolvedBitrate = parsedBitrate > 0 ? parsedBitrate : 256_000
            let mime = ext == "mp3" ? "audio/mpeg" : (ext == "aac" ? "audio/aac" : "audio/mp4")
            return AddonStream(
                kind: .url(streamURL),
                mimeType: mime,
                bitrate: resolvedBitrate,
                qualityTier: "High",
                isEncrypted: encrypted,
                sampleRateHz: sampleRate,
                bitDepth: bitDepth,
                sizeBytes: size,
                expiresAt: expiresAt
            )
        }
        return AddonStream(
            kind: .url(streamURL),
            mimeType: ext == "m4a" ? "audio/mp4" : "audio/mpeg",
            bitrate: parsedBitrate,
            qualityTier: "Standard",
            isEncrypted: encrypted,
            sampleRateHz: sampleRate,
            bitDepth: bitDepth,
            sizeBytes: size,
            expiresAt: expiresAt
        )
    }

    private func stremioStream(
        type: String,
        id: String,
        preferAtmos: Bool,
        quality: AddonStreamQuality,
        allowHiRes: Bool,
        requireLossless: Bool
    ) async throws -> AddonStream {
        guard isMusicItemType(type) else {
            throw MusicAddonClientError.noStream
        }
        let url = baseURL
            .appendingPathComponent("stream")
            .appendingPathComponent(type)
            .appendingPathComponent("\(id).json")
        guard let data = await fetch(url),
              let object = try? JSONSerialization.jsonObject(with: data),
              let root = object as? [String: Any],
              let streams = root["streams"] as? [[String: Any]] else {
            throw MusicAddonClientError.noStream
        }
        let policy = AddonStreamQualityPolicy.stremio(
            requested: quality, preferAtmos: preferAtmos,
            allowHiRes: allowHiRes, requireLossless: requireLossless
        )
        var best: (AddonStream, Int)?
#if PM01_CAPTURE
        let trace = PM01Capture.current
        var offers: [PM01Capture.Row] = []
        var ordinal = 0
        defer {
            if let trace {
                PM01Capture.emit(trace, .parsed, .returned, rows: offers, totalRows: streams.count)
            }
        }
        func captureOffer(_ candidate: AddonStream, accepted: Bool) {
            guard trace != nil, ordinal < 24 else { return }
            let row = PM01Capture.Metadata(
                id: PM01Capture.addonID(installation: installation.key, id: id), media: type)
            offers.append(.init(ordinal, row,
                reason: accepted ? nil : (candidate.isEncrypted ? "encrypted" : "streamQualityRejected"),
                eligible: accepted, stream: PM01Capture.offer(candidate, requested: quality)))
        }
#endif
        for stream in streams {
#if PM01_CAPTURE
            defer { ordinal += 1 }
#endif
            if let ytId = stream["ytId"] as? String, !ytId.isEmpty {
                let candidate = AddonStream(
                    kind: .youtube(ytId), mimeType: "audio/mp4",
                    bitrate: 0, qualityTier: "Standard",
                    isEncrypted: (stream["encrypted"] as? Bool) ?? false
                )
#if PM01_CAPTURE
                captureOffer(candidate, accepted: policy.accepts(candidate))
#endif
                if policy.accepts(candidate), best == nil { best = (candidate, 0) }
                continue
            }
            let raw = (stream["url"] as? String) ?? (stream["externalUrl"] as? String)
            guard let raw, let streamURL = URL(string: raw),
                  let scheme = streamURL.scheme?.lowercased(),
                  scheme == "http" || scheme == "https" else { continue }
            let hints = Self.describe(stream)
            let quality = Self.quality(from: hints, url: streamURL)
            let hintsObject = stream["behaviorHints"] as? [String: Any]
            let bitDepth = (stream["bitDepth"] as? Int) ?? (hintsObject?["bitDepth"] as? Int)
            let sampleRate = (stream["sampleRate"] as? Int)
                ?? (hintsObject?["sampleRate"] as? Int)
            let hiRes = hints.contains("hi-res") || hints.contains("hires")
                || hints.contains("24bit") || hints.contains("24-bit")
                || (bitDepth ?? 0) >= 24 || (sampleRate ?? 0) > 48_000
            let candidate = AddonStream(
                kind: .url(streamURL),
                mimeType: quality.mime,
                bitrate: quality.bitrate,
                qualityTier: quality.tier,
                isEncrypted: (stream["encrypted"] as? Bool) ?? false,
                sampleRateHz: sampleRate,
                bitDepth: bitDepth,
                isHiRes: hiRes,
                sizeBytes: hintsObject?["videoSize"] as? Int
            )
            let rank = policy.rank(candidate)
#if PM01_CAPTURE
            captureOffer(candidate, accepted: rank >= 0 && !candidate.isEncrypted)
#endif
            guard rank >= 0, !candidate.isEncrypted else { continue }
            if best == nil || rank > best!.1 { best = (candidate, rank) }
        }
        guard let best else { throw MusicAddonClientError.noStream }
        return best.0
    }

    // MARK: - Helpers

    /// "Artist - Title" → (artist, title). Wrapper addons use this format.
    private static func splitArtistTitle(_ name: String) -> (artist: String, title: String)? {
        guard let separator = name.range(of: " - ") else { return nil }
        let artist = name[..<separator.lowerBound].trimmingCharacters(in: .whitespaces)
        let title = name[separator.upperBound...].trimmingCharacters(in: .whitespaces)
        guard !artist.isEmpty, !title.isEmpty else { return nil }
        return (artist, title)
    }

    /// Last mm:ss / h:mm:ss in a description, e.g. "FLAC · LOSSLESS · 25 MB · 4:04".
    private static func durationFromDescription(_ text: String?) -> Int? {
        guard let text, !text.isEmpty,
              let regex = try? NSRegularExpression(pattern: #"\b(\d{1,2}):(\d{2})\b"#) else {
            return nil
        }
        let string = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: string.length))
        guard let last = matches.last, last.numberOfRanges == 3 else { return nil }
        let minutes = Int(string.substring(with: last.range(at: 1))) ?? 0
        let seconds = Int(string.substring(with: last.range(at: 2))) ?? 0
        return minutes * 60 + seconds
    }

    private func cachedFetch(_ url: URL, key rawKey: String) async -> Data? {
        let key = "\(installation.cacheNamespace)|\(rawKey)"
        guard !Task.isCancelled else { return nil }
        if let cached = await AddonResponseCache.shared.data(for: key) { return cached }
        guard let data = await fetch(url), !Task.isCancelled else { return nil }
        await AddonResponseCache.shared.store(data, for: key)
        return data
    }

    // Retry only the Eclipse JSON resolution endpoint, never media ranges.
    private func fetchEclipseStream(_ url: URL, priority: EclipseStreamGate.Priority) async throws -> Data {
        try await EclipsePreparationPolicy.resolve { 
            // Each attempt owns its gate slot only while the HTTP request runs.
            try await EclipseStreamGate.shared.run(priority: priority) {
                let key = self.installation.key
                guard !(await AddonHealth.shared.isRateLimited(key)) else {
                    throw EclipseStreamGate.AdmissionError.rateLimited
                }
                var request = URLRequest(url: url)
                request.timeoutInterval = 15
                request.setValue("application/json", forHTTPHeaderField: "Accept")
                let (data, http) = try await Self.boundedJSON(request)
                if http.statusCode == 429 {
                    await AddonHealth.shared.recordRateLimit(key, retryAfter: http.value(forHTTPHeaderField: "Retry-After"))
                }
                return EclipsePreparationPolicy.Reply(
                    status: http.statusCode,
                    retryAfter: http.value(forHTTPHeaderField: "Retry-After"),
                    data: data
                )
            }
        }
    }

    private func fetchResolveReply(_ url: URL) async -> (data: Data, status: Int)? {
        guard !Task.isCancelled else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (data, http) = try? await Self.boundedJSON(request),
              !Task.isCancelled else { return nil }
        return (data, http.statusCode)
    }

    private func fetch(_ url: URL) async -> Data? {
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (data, http) = try? await Self.boundedJSON(request),
              (200..<300).contains(http.statusCode) else { return nil }
        return data
    }

    // Bound the accumulated JSON even for chunked or compressed responses.
    // Non-success bodies are unnecessary; retain only status and headers.
    private static func boundedJSON(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let limit = 8 * 1024 * 1024
        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        // Stop the underlying task on early return, oversize, error or cancellation.
        defer { bytes.task.cancel() }
        guard let http = response as? HTTPURLResponse else {
            throw MusicAddonClientError.noStream
        }
        guard (200..<300).contains(http.statusCode) else { return (Data(), http) }
        guard http.expectedContentLength <= Int64(limit) else {
            throw MusicAddonClientError.noStream
        }
        var data = Data()
        for try await byte in bytes {
            guard data.count < limit else { throw MusicAddonClientError.noStream }
            data.append(byte)
            if data.count & 4095 == 0 { try Task.checkCancellation() }
        }
        try Task.checkCancellation()
        return (data, http)
    }

    private static func describe(_ stream: [String: Any]) -> String {
        let parts = [
            stream["name"] as? String,
            stream["description"] as? String,
            stream["title"] as? String
        ].compactMap { $0 }
        return parts.joined(separator: " ").lowercased()
    }

    private static func parsedBitrate(from text: String, urlText: String, explicit: Int?) -> Int {
        if let explicit, explicit > 0 {
            return explicit < 2_000 ? explicit * 1_000 : explicit
        }
        if let match = text.range(of: #"\b(320|256|192|160|128|96)\b"#, options: .regularExpression),
           let kbps = Int(text[match]), kbps > 0 {
            return kbps * 1_000
        }
        if let match = urlText.range(of: #"(320|256|192|160|128|96)\s*kbps"#, options: .regularExpression) {
            let digits = urlText[match].prefix { $0.isNumber }
            if let kbps = Int(digits), kbps > 0 { return kbps * 1_000 }
        }
        return 0
    }

    private static func quality(from text: String, url: URL) -> (tier: String, mime: String, bitrate: Int) {
        let ext = url.pathExtension.lowercased()
        let haystack = (text + " " + url.absoluteString.lowercased())
        if haystack.contains("atmos") || haystack.contains("eac3")
            || haystack.contains("e-ac-3") || haystack.contains("ec-3")
            || haystack.contains("dolby") {
            return ("Atmos", "audio/mp4", 768_000)
        }
        let lossyHint = ["aac","mp3","opus","ogg","m4a","mp4","mpeg"].contains(ext)
            || text.range(of:#"(?i)\b(?:aac|mp3|opus|vorbis|mpeg)\b"#,options:.regularExpression) != nil
        let cdHiFi = AddonStreamQualityPolicy.hasCDHiFiHint(text) && !lossyHint
        if ext == "flac" || haystack.contains("flac") || haystack.contains("lossless") || cdHiFi {
            return ("Lossless", "audio/flac", 0)
        }
        if haystack.contains("hi-res") || haystack.contains("hires") || haystack.contains("24bit") || haystack.contains("24-bit") {
            return ("Lossless", ext == "flac" ? "audio/flac" : "audio/mp4", 0)
        }
        let bitrate: Int
        if let match = haystack.range(of: #"(320|256|192)\s*kbps"#, options: .regularExpression) {
            let digits = haystack[match].prefix { $0.isNumber }
            bitrate = (Int(digits) ?? 0) * 1000
        } else {
            bitrate = haystack.contains("high") ? 256_000 : 0
        }
        let tier = (bitrate >= 160_000 || haystack.contains("high")) ? "High" : "Standard"
        switch ext {
        case "mp3": return (tier, "audio/mpeg", bitrate)
        case "aac": return (tier, "audio/aac", bitrate)
        case "m4a", "mp4": return (tier, "audio/mp4", bitrate)
        case "ogg", "opus": return (tier, "audio/ogg", bitrate)
        default: return (tier, "audio/mpeg", bitrate)
        }
    }
}


// A conservative process-wide ceiling for Eclipse stream resolution.
// Cancellation never releases an active slot before its operation returns.
actor EclipseStreamGate {
    enum Priority: Int, Sendable { case background, normal, urgent }
    // Shared reference: promotion is synchronous and lasts only as long as
    // the lookup and its queued waiters. No global registry or cleanup race.
    final class LookupPriority: @unchecked Sendable {
        private let lock = NSLock()
        private var urgent = false
        func promote() { lock.withLock { urgent = true } }
        func effective(_ base: Priority) -> Priority {
            lock.withLock { urgent ? .urgent : base }
        }
    }
    @TaskLocal static var lookupPriority: LookupPriority?

    private func effectivePriority(_ priority: Priority, context: LookupPriority?) -> Priority {
        context?.effective(priority) ?? priority
    }
    enum AdmissionError: Error { case queueFull, rateLimited }
    static let shared = EclipseStreamGate()
    private let limit: Int
    private let maxQueued: Int
    private let urgentReserve: Int
    private var active = 0
    private struct Waiter {
        let id: UUID
        let priority: Priority
        let context: LookupPriority?
        let continuation: CheckedContinuation<Void, Error>
    }
    private var waiters: [Waiter] = []
    private var priorityStreak = 0

    init(limit: Int = 3, maxQueued: Int = 128, urgentReserve: Int = 8) {
        self.limit = max(1, limit)
        self.maxQueued = max(1, maxQueued)
        self.urgentReserve = min(max(0, urgentReserve), max(1, maxQueued) - 1)
    }

    func run<T: Sendable>(priority: Priority = .normal,
                          _ operation: @Sendable () async throws -> T) async throws -> T {
        try await acquire(priority: priority)
        defer { release() }
        try Task.checkCancellation()
        let result = try await operation()
        try Task.checkCancellation()
        return result
    }

    func snapshot() -> (active: Int, queued: Int, limit: Int) {
        (active, waiters.count, limit)
    }

    private func acquire(priority: Priority) async throws {
        try Task.checkCancellation()
        if active < limit && waiters.isEmpty {
            active += 1
            return
        }
        let id = UUID()
        let context = Self.lookupPriority
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else if waiters.count >= (effectivePriority(priority, context: context) == .urgent ? maxQueued : maxQueued - urgentReserve) {
                    continuation.resume(throwing: AdmissionError.queueFull)
                } else {
                    waiters.append(Waiter(id: id, priority: priority, context: context, continuation: continuation))
                }
            }
        } onCancel: {
            Task { await self.cancel(id) }
        }
    }

    private func cancel(_ id: UUID) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        waiters.remove(at: index).continuation.resume(throwing: CancellationError())
    }

    private func release() {
        guard !waiters.isEmpty else {
            active -= 1
            priorityStreak = 0
            return
        }
        // After four priority overtakes, serve the oldest waiter.
        // FIFO within a priority; never preempt an active operation.
        var index = 0
        if priorityStreak < 4 {
            for i in waiters.indices {
                let candidate = effectivePriority(waiters[i].priority, context: waiters[i].context)
                let current = effectivePriority(waiters[index].priority, context: waiters[index].context)
                if candidate.rawValue > current.rawValue { index = i }
            }
        }
        priorityStreak = index == 0 ? 0 : priorityStreak + 1
        waiters.remove(at: index).continuation.resume()
    }
}

enum EclipsePreparationPolicy {
    struct Reply: Sendable {
        let status: Int
        let retryAfter: String?
        let data: Data
    }
    enum Failure: Error, Equatable {
        case http(Int)
        case preparationExhausted
    }

    // Conservative client limits: at most 2 retries, 30 seconds total
    // scheduled waiting. Missing or malformed headers do not trigger retry.
    static func delay(status: Int, header: String?, remaining: Int) -> Int? {
        guard status == 503, remaining > 0,
              let header, let seconds = Int(header.trimmingCharacters(in: .whitespaces)),
              seconds >= 0 else { return nil }
        let delay = max(1, min(30, seconds))
        return delay <= remaining ? delay : nil
    }

    static func resolve(
        request: @Sendable () async throws -> Reply,
        sleep: @Sendable (Int) async throws -> Void = { seconds in
            try await Task.sleep(for: .seconds(seconds))
        }
    ) async throws -> Data {
        var remaining = 30
        for attempt in 0...2 {
            try Task.checkCancellation()
            let reply = try await request()
            try Task.checkCancellation()
            if (200..<300).contains(reply.status) { return reply.data }
            guard reply.status == 503 else { throw Failure.http(reply.status) }
            guard attempt < 2,
                  let seconds = delay(status: reply.status, header: reply.retryAfter, remaining: remaining) else {
                throw Failure.preparationExhausted
            }
            remaining -= seconds
            try await sleep(seconds)
        }
        throw Failure.preparationExhausted
    }
}


// Only fixed labels and bounded numeric HTTP status are emitted.
// Never stringify arbitrary errors or include provider data.
enum EclipseResolutionDiagnostic: Sendable, Equatable {
    case cancelled, queueFull, rateLimited, preparationExhausted, expired, invalidExpiry
    case invalidResponse, invalidURL, transport, other
    case http(Int)

    static func classify(_ error: Error) -> Self {
        if error is CancellationError { return .cancelled }
        if let error = error as? URLError {
            return error.code == .cancelled ? .cancelled : .transport
        }
        if let admission = error as? EclipseStreamGate.AdmissionError {
            switch admission {
            case .queueFull: return .queueFull
            case .rateLimited: return .rateLimited
            }
        }
        if let error = error as? EclipsePreparationPolicy.Failure {
            switch error {
            case .http(let status): return .http(status)
            case .preparationExhausted: return .preparationExhausted
            }
        }
        if let error = error as? MusicAddonClientError {
            switch error {
            case .expiredStream: return .expired
            case .invalidExpiry: return .invalidExpiry
            case .invalidURL: return .invalidURL
            case .noStream, .noResults, .unsupportedProtocol: return .invalidResponse
            }
        }
        return .other
    }

    var message: String {
        let outcome: String
        switch self {
        case .cancelled: outcome = "cancelled"
        case .queueFull: outcome = "queue_full"
        case .rateLimited: outcome = "rate_limit_deferred"
        case .preparationExhausted: outcome = "preparation_exhausted"
        case .expired: outcome = "expired"
        case .invalidExpiry: outcome = "invalid_expiry"
        case .invalidResponse: outcome = "invalid_response"
        case .invalidURL: outcome = "invalid_url"
        case .transport: outcome = "transport"
        case .other: outcome = "other"
        case .http(let status):
            outcome = (100...599).contains(status) ? "http status=\(status)" : "http status=unknown"
        }
        return "ECLIPSE_RESOLVE outcome=" + outcome
    }
}
