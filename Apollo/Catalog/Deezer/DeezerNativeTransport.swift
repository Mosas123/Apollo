import Foundation

/// D5.2A: conservative metadata transport for the existing public route
/// contracts. Authentication is not specified or implemented here.
/// The live factory is disabled until the provider's approved access and
/// scope are documented. Never work around a refusal or use browser tokens.
enum DeezerNativeTransportError: Error, Equatable {
    case invalidRequest, unexpectedResponse
}

enum DeezerNativeTransportPolicy {
    private static let paths = [
        #"^/search/(track|album|artist|playlist)$"#,
        #"^/(track|album|artist|playlist|genre|radio|podcast|episode)/[1-9][0-9]*$"#,
        #"^/track/isrc:[A-Z]{2}[A-Z0-9]{3}[0-9]{7}$"#,
        #"^/album/upc:[0-9]{13}$"#,
        #"^/chart/(0|[1-9][0-9]*)/(tracks|albums|artists|playlists|podcasts)$"#,
        #"^/(genre|editorial)$"#,
        #"^/genre/[1-9][0-9]*/(artists|radios)$"#,
        #"^/editorial/(0|[1-9][0-9]*)/(selection|releases|charts)$"#,
        #"^/artist/[1-9][0-9]*/(top|albums|related|playlists|radio)$"#,
        #"^/(album|playlist|radio)/[1-9][0-9]*/tracks$"#,
        #"^/podcast/[1-9][0-9]*/episodes$"#
    ]

    static func validate(_ request: URLRequest) throws {
        guard let url = request.url,
              let parts = URLComponents(url:url,resolvingAgainstBaseURL:false),
              parts.scheme == "https", parts.host == "api.deezer.com",
              parts.port == nil, parts.user == nil, parts.password == nil,
              parts.fragment == nil, parts.percentEncodedPath == parts.path,
              parts.path.utf8.count <= 128,
              paths.contains(where: { parts.path.range(of:$0,options:.regularExpression) != nil }),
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
    /// No configurable bypass. This full-catalogue factory is deliberately
    /// unavailable for every current build. A future provider-approved
    /// contract must also narrow admission to its actual permitted scope.
    static func liveExchange() throws -> DeezerTrackHTTPClient.Exchange {
        guard DeezerCatalogueCapability.allCases.allSatisfy({
            DeezerCataloguePolicy.allowsLiveAccess(to:$0)
        }) else { throw CatalogError.unsupported }
        return { request in try await perform(request) }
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
