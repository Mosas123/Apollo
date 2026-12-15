import Foundation

/// D5.2A: conservative metadata transport for the existing public route
/// contracts. Public read-only requests use the existing exact route policy.
/// Actual access is controlled by the provider. Never work around a refusal
/// or use browser tokens.
enum DeezerNativeTransportError: Error, Equatable {
    case invalidRequest, unexpectedResponse
}

/// Exact route families, separate from feature-level capability evidence.
enum DeezerNativeEndpoint: String, CaseIterable, Hashable, Sendable {
    case searchTracks = #"^/search/track$"#
    case searchAlbums = #"^/search/album$"#
    case searchArtists = #"^/search/artist$"#
    case searchPlaylists = #"^/search/playlist$"#
    case trackDetail = #"^/track/[1-9][0-9]*$"#
    case albumDetail = #"^/album/[1-9][0-9]*$"#
    case artistDetail = #"^/artist/[1-9][0-9]*$"#
    case playlistDetail = #"^/playlist/[1-9][0-9]*$"#
    case genreDetail = #"^/genre/[1-9][0-9]*$"#
    case stationDetail = #"^/radio/[1-9][0-9]*$"#
    case podcastDetail = #"^/podcast/[1-9][0-9]*$"#
    case episodeDetail = #"^/episode/[1-9][0-9]*$"#
    case isrcLookup = #"^/track/isrc:[A-Z]{2}[A-Z0-9]{3}[0-9]{7}$"#
    case upcLookup = #"^/album/upc:[0-9]{13}$"#
    case chartTracks = #"^/chart/(0|[1-9][0-9]*)/tracks$"#
    case chartAlbums = #"^/chart/(0|[1-9][0-9]*)/albums$"#
    case chartArtists = #"^/chart/(0|[1-9][0-9]*)/artists$"#
    case chartPlaylists = #"^/chart/(0|[1-9][0-9]*)/playlists$"#
    case chartPodcasts = #"^/chart/(0|[1-9][0-9]*)/podcasts$"#
    case genres = #"^/genre$"#
    case editorials = #"^/editorial$"#
    case genreArtists = #"^/genre/[1-9][0-9]*/artists$"#
    case genreRadios = #"^/genre/[1-9][0-9]*/radios$"#
    case editorialSelection = #"^/editorial/(0|[1-9][0-9]*)/selection$"#
    case editorialReleases = #"^/editorial/(0|[1-9][0-9]*)/releases$"#
    case editorialCharts = #"^/editorial/(0|[1-9][0-9]*)/charts$"#
    case artistTop = #"^/artist/[1-9][0-9]*/top$"#
    case artistAlbums = #"^/artist/[1-9][0-9]*/albums$"#
    case artistRelated = #"^/artist/[1-9][0-9]*/related$"#
    case artistPlaylists = #"^/artist/[1-9][0-9]*/playlists$"#
    case artistRadio = #"^/artist/[1-9][0-9]*/radio$"#
    case albumTracks = #"^/album/[1-9][0-9]*/tracks$"#
    case playlistTracks = #"^/playlist/[1-9][0-9]*/tracks$"#
    case stationTracks = #"^/radio/[1-9][0-9]*/tracks$"#
    case podcastEpisodes = #"^/podcast/[1-9][0-9]*/episodes$"#

    static func classify(_ path: String) -> Self? {
        allCases.first { path.range(of:$0.rawValue,options:.regularExpression) != nil }
    }
}

enum DeezerNativeTransportPolicy {
    // Public catalogue requests need no extra app-specific route setup.
    // Optional build restrictions may narrow the existing fixed read-only
    // set. A malformed restriction must not broaden it.
    static let approvedEndpoints = effectiveEndpoints(
        Bundle.main.object(forInfoDictionaryKey:"ApolloApprovedDeezerMetadataRoutes"))

    static func effectiveEndpoints(_ restriction: Any?) -> Set<DeezerNativeEndpoint> {
        guard let restriction else { return publicDevelopmentEndpoints }
        guard let names = restriction as? [String] else { return [] }
        return configuredEndpoints(names)
    }

    static func configuredEndpoints(_ names: [String]?) -> Set<DeezerNativeEndpoint> {
        guard let names, !names.isEmpty, names.count <= publicDevelopmentEndpoints.count,
              Set(names).count == names.count else { return [] }
        let routes = names.compactMap { name in
            publicDevelopmentEndpoints.first { String(describing:$0) == name }
        }
        guard routes.count == names.count else { return [] }
        return Set(routes)
    }

    // The existing fixed public read-only music routes, previously exercised
    // in the development build. This list itself is not a grant of access.
    static let publicDevelopmentEndpoints: Set<DeezerNativeEndpoint> = [
        .searchTracks, .searchAlbums, .searchArtists, .searchPlaylists,
        .trackDetail, .albumDetail, .artistDetail, .playlistDetail,
        .isrcLookup, .upcLookup,
        .chartTracks, .chartAlbums, .chartArtists, .chartPlaylists,
        .genres, .genreDetail, .genreArtists,
        .editorials, .editorialSelection, .editorialReleases, .editorialCharts,
        .artistTop, .artistAlbums, .artistRelated, .artistPlaylists,
        .albumTracks, .playlistTracks
    ]

    /// Search-only scope can display catalogue rows but cannot obtain the
    /// exact recording evidence required before selecting an audio source.
    static func permitsRecordingEvidence(_ allowed: Set<DeezerNativeEndpoint>) -> Bool {
        allowed.contains(.trackDetail)
    }

    static func validateScope(_ request: URLRequest, allowed: Set<DeezerNativeEndpoint>) throws {
        try validate(request)
        guard let path = request.url?.path, let endpoint = DeezerNativeEndpoint.classify(path),
              allowed.contains(endpoint) else { throw CatalogError.unsupported }
    }

    static func validate(_ request: URLRequest) throws {
        guard let url = request.url,
              let parts = URLComponents(url:url,resolvingAgainstBaseURL:false),
              parts.scheme == "https", parts.host == "api.deezer.com",
              parts.port == nil, parts.user == nil, parts.password == nil,
              parts.fragment == nil, parts.percentEncodedPath == parts.path,
              parts.path.utf8.count <= 128,
              DeezerNativeEndpoint.classify(parts.path) != nil,
              request.httpMethod == "GET", request.httpBody == nil, request.httpBodyStream == nil,
              !request.httpShouldHandleCookies, request.timeoutInterval == 8,
              request.value(forHTTPHeaderField:"Accept") == "application/json",
              (request.allHTTPHeaderFields ?? [:]).keys.allSatisfy({ $0.lowercased() == "accept" })
        else { throw DeezerNativeTransportError.invalidRequest }
        for component in parts.path.split(separator:"/") where component.utf8.allSatisfy({ (48...57).contains($0) }) {
            guard Int64(component) != nil else { throw DeezerNativeTransportError.invalidRequest }
        }
        let query = parts.queryItems ?? []
        var seen = Set<String>()
        for item in query {
            guard seen.insert(item.name).inserted, let value = item.value else {
                throw DeezerNativeTransportError.invalidRequest
            }
            switch item.name {
            case "q":
                guard parts.path.hasPrefix("/search/"), !value.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
                      value.utf8.count <= 512,
                      !value.unicodeScalars.contains(where:{ CharacterSet.controlCharacters.contains($0) })
                else { throw DeezerNativeTransportError.invalidRequest }
            case "limit":
                guard let n = Int(value), (1...50).contains(n), String(n) == value else {
                    throw DeezerNativeTransportError.invalidRequest
                }
            case "index":
                guard let n = Int(value), (1...DeezerPageWindow.maxOffset).contains(n), String(n) == value else {
                    throw DeezerNativeTransportError.invalidRequest
                }
            default: throw DeezerNativeTransportError.invalidRequest
            }
        }
        if parts.path.hasPrefix("/search/") {
            guard seen.contains("q"), seen.contains("limit") else { throw DeezerNativeTransportError.invalidRequest }
        }
        if seen.contains("index"), !seen.contains("limit") { throw DeezerNativeTransportError.invalidRequest }
    }

    static func validateResponse(_ response: URLResponse, requestedURL: URL) throws -> HTTPURLResponse {
        guard let http = response as? HTTPURLResponse, http.url == requestedURL else {
            throw DeezerNativeTransportError.unexpectedResponse
        }
        try DeezerHTTPPolicy.validate(status:http.statusCode,mimeType:http.mimeType)
        guard http.expectedContentLength <= Int64(DeezerHTTPPolicy.maxBytes) else {
            throw DeezerHTTPError.oversized
        }
        return http
    }

    static func checkAppend(currentCount: Int) throws {
        guard currentCount >= 0, currentCount < DeezerHTTPPolicy.maxBytes else { throw DeezerHTTPError.oversized }
    }
}

private final class DeezerNoRedirectDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

enum DeezerNativeTransport {
    /// One admission/cache/refusal owner for ordinary catalogue and radio.
    static let sharedCatalogue: DeezerUnifiedCatalogue? = {
        guard let exchange = try? liveExchange() else { return nil }
        return DeezerUnifiedCatalogue(exchange:exchange)
    }()

    /// The same fixed public catalogue contract is used by normal and
    /// development builds. Neither changes the independent audio gates.
    static var activeEndpoints: Set<DeezerNativeEndpoint> {
        DeezerNativeTransportPolicy.approvedEndpoints
    }

    static func liveExchange() throws -> DeezerTrackHTTPClient.Exchange {
        let allowed = activeEndpoints
        guard !allowed.isEmpty else { throw CatalogError.unsupported }
        let scope = ScopedExchange(allowed:allowed)
        return { request in
            try await scope.send(request)
        }
    }

    /// Retain a session-wide refusal. A denial is not an invitation to retry
    /// through another identity, URL, provider, or transport.
    private actor ScopedExchange {
        let allowed: Set<DeezerNativeEndpoint>
        private var stopped = false

        init(allowed: Set<DeezerNativeEndpoint>) { self.allowed = allowed }

        func send(_ request: URLRequest) async throws -> DeezerHTTPPayload {
            guard !stopped else { throw CatalogError.unsupported }
            try DeezerNativeTransportPolicy.validateScope(request,allowed:allowed)
            try Task.checkCancellation()
            do {
                let payload = try await DeezerNativeTransport.perform(request)
                if let json = try? JSONSerialization.jsonObject(with:payload.body) as? [String:Any],
                   let error = json["error"] as? [String:Any],
                   let code = error["code"] as? Int,
                   [4, 200, 300].contains(code) {
                    stopped = true
                    throw CatalogError.unsupported
                }
                guard !stopped else { throw CatalogError.unsupported }
                return payload
            } catch DeezerHTTPError.http(let status) where [401,403,429].contains(status) {
                stopped = true
                throw DeezerHTTPError.http(status)
            }
        }
    }

    private static func perform(_ request: URLRequest) async throws -> DeezerHTTPPayload {
        try Task.checkCancellation()
        try DeezerNativeTransportPolicy.validate(request)
        guard let url = request.url else { throw DeezerNativeTransportError.invalidRequest }
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 12
        let session = URLSession(configuration:config,delegate:DeezerNoRedirectDelegate(),delegateQueue:nil)
        defer { session.invalidateAndCancel() }
        let (bytes,response) = try await session.bytes(for:request)
        let http = try DeezerNativeTransportPolicy.validateResponse(response,requestedURL:url)
        var body = Data()
        for try await byte in bytes {
            try DeezerNativeTransportPolicy.checkAppend(currentCount:body.count)
            body.append(byte)
        }
        try Task.checkCancellation()
        return .init(status:http.statusCode,mimeType:http.mimeType,body:body)
    }
}
