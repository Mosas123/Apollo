import Foundation

// Offline experiment; injectable metadata transport. No audio or production caller.
private struct PMSearchPage: Decodable {
    let count, offset: Int
    let recordings: [Hit]
    struct Hit: Decodable {
        let id: String
        let releases: [Release]?
        struct Release: Decodable { let id, title: String; let status: String? }
    }
}

actor PMEvidenceDiscovery {
    typealias Fetch = @Sendable (URL) async throws -> Data
    private let fetch: Fetch
    private let limit = 8
    private let maxReleasesPerSide = 2
    private let maxRequests = 6
    private var cache: [URL:Data] = [:]
    private var started = false
    private var requests = 0
    private let clock = ContinuousClock()
    private var deadline: ContinuousClock.Instant?
    enum Failure: Error { case limit, malformed, expired, notFound }
    init(fetch: @escaping Fetch) { self.fetch = fetch }
    var requestCount: Int { requests }

    private func key(_ value:String) -> String {
        PMContextualPrototype.decode(value)
            .replacingOccurrences(of:"’",with:"'")
            .folding(options:[.caseInsensitive,.diacriticInsensitive],locale:Locale(identifier:"en_US_POSIX"))
            .replacingOccurrences(of:#"\s+"#,with:" ",options:.regularExpression)
            .trimmingCharacters(in:.whitespacesAndNewlines)
    }
    private func phrase(_ value:String) -> String {
        // Quoted Lucene phrase: escape backslash and quote; URLComponents
        // handles network encoding separately. No provider raw query input.
        "\"" + value.replacingOccurrences(of:"\\",with:"\\\\")
            .replacingOccurrences(of:"\"",with:"\\\"") + "\""
    }
    private func url(_ path:String,_ items:[URLQueryItem]) throws -> URL {
        var c = URLComponents()
        c.scheme = "https"; c.host = "musicbrainz.org"; c.path = "/ws/2/" + path
        c.queryItems = items
        guard let result = c.url else { throw Failure.malformed }
        return result
    }
    private func checkDeadline() throws {
        try Task.checkCancellation()
        guard let deadline, clock.now < deadline else { throw Failure.expired }
    }
    private func get(_ u:URL) async throws -> Data {
        try checkDeadline()
        if let existing = cache[u] { return existing }
        guard requests < maxRequests else { throw Failure.limit }
        requests += 1
        let bytes = try await fetch(u)
        try checkDeadline()
        guard !bytes.isEmpty, bytes.count <= 2_000_000 else { throw Failure.malformed }
        cache[u] = bytes
        return bytes
    }
    private func find(_ t:PMTrack) async throws -> Set<String> {
        guard t.kind != "video", let album = t.album,
              !key(album).isEmpty, album.count <= 300,
              !key(t.title).isEmpty, t.title.count <= 300,
              let first = t.artists.first, !key(first).isEmpty, first.count <= 200,
              t.artists.count <= 16,
              let duration = t.duration, duration > 0, duration <= 86_400 else { throw Failure.notFound }
        // Recording search covers both recording and associated track names.
        // Search is only candidate generation; verify each release independently.
        let query = "recording:" + phrase(t.title) + " AND release:" + phrase(album)
            + " AND artistname:" + phrase(first)
        let u = try url("recording",[.init(name:"query",value:query),.init(name:"fmt",value:"json"),
                                     .init(name:"limit",value:String(limit)),.init(name:"offset",value:"0")])
        let page = try JSONDecoder().decode(PMSearchPage.self,from:await get(u))
        // No first-result shortcut or partial search page.
        guard page.offset == 0, page.count == page.recordings.count, page.count <= limit else { throw Failure.limit }
        var expected = Set<String>()
        var releaseIDs = Set<String>()
        for hit in page.recordings {
            guard UUID(uuidString:hit.id) != nil, let releases = hit.releases,
                  releases.count < 25 else { throw Failure.malformed }
            for r in releases where key(r.title) == key(album) {
                guard UUID(uuidString:r.id) != nil, let status = r.status else { throw Failure.malformed }
                if status.lowercased() != "official" { continue }
                expected.insert(hit.id.lowercased())
                releaseIDs.insert(r.id.lowercased())
            }
        }
        guard !releaseIDs.isEmpty else { throw Failure.notFound }
        guard releaseIDs.count <= maxReleasesPerSide else { throw Failure.limit }
        var payloads = [(String,Data)]()
        for id in releaseIDs.sorted() {
            let u = try url("release/"+id,[.init(name:"inc",value:"recordings+artist-credits+isrcs"),
                                          .init(name:"fmt",value:"json")])
            let data = try await get(u)
            payloads.append((id,data))
        }
        let graph = try ReleaseGraph(payloads)
        let bound = graph.boundIDs(t)
        // Unexpected release binding is not silently intersected away.
        guard bound.isSubset(of:expected) else { throw Failure.malformed }
        return bound
    }
    // Single attempt, shared cache and numerical budget. Transport must also
    // enforce its own hard timeout/rate gate in any future live implementation.
    func compare(_ a:PMTrack,_ b:PMTrack) async -> String {
        guard !started else { return "attempt_already_used" }
        started = true
        deadline = clock.now.advanced(by:.seconds(8))
        if a.kind == "video" || b.kind == "video" { return "type_conflict" }
        if let x = a.explicit, let y = b.explicit, x != y { return "explicit_conflict" }
        if let x = a.isrc, let y = b.isrc, x.uppercased() != y.uppercased() { return "code_conflict" }
        do {
            let left = try await find(a)
            guard left.count == 1 else { return "unbound_or_ambiguous" }
            let right = try await find(b)
            guard right.count == 1 else { return "unbound_or_ambiguous" }
            try checkDeadline()
            return left == right ? "shared_recording_in_discovered_graph" : "different_recordings_in_discovered_graph"
        } catch is CancellationError { return "cancelled" }
        catch Failure.limit { return "budget_or_partial_results" }
        catch Failure.notFound { return "not_found" }
        catch Failure.expired { return "deadline" }
        catch { return "unavailable_or_invalid" }
    }
}
