import Foundation

enum DeezerHTTPError: Error, Equatable {
    case invalidQuery
    case invalidLimit
    case invalidResponse
    case http(Int)
    case unexpectedContentType
    case oversized
}

struct DeezerHTTPPayload: Sendable {
    let status: Int
    let mimeType: String?
    let body: Data
}

enum DeezerHTTPPolicy {
    static let maxBytes = 2_000_000

    static func searchRequest(query: String, limit: Int) throws -> URLRequest {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= 512 else {
            throw DeezerHTTPError.invalidQuery
        }
        guard (1...50).contains(limit) else { throw DeezerHTTPError.invalidLimit }
        var parts = URLComponents()
        parts.scheme = "https"
        parts.host = "api.deezer.com"
        parts.path = "/search/track"
        parts.queryItems = [
            URLQueryItem(name: "q", value: trimmed),
            URLQueryItem(name: "limit", value: String(limit))
        ]
        // Encode literal plus to avoid form-decoding ambiguity.
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = parts.url else { throw DeezerHTTPError.invalidQuery }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpShouldHandleCookies = false
        return request
    }

    static func validate(status: Int, mimeType: String?) throws {
        guard status == 200 else { throw DeezerHTTPError.http(status) }
        guard let mime = mimeType?.lowercased(), mime == "application/json" || mime.hasSuffix("+json") else {
            throw DeezerHTTPError.unexpectedContentType
        }
    }
}

// No redirect following, token, cookies, private endpoint, retry or proxy.
final class DeezerNoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct DeezerNativeTransport: Sendable {
    func execute(_ request: URLRequest) async throws -> DeezerHTTPPayload {
        try Task.checkCancellation()
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 12
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        let session = URLSession(configuration: config, delegate: DeezerNoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw DeezerHTTPError.invalidResponse }
        try DeezerHTTPPolicy.validate(status: http.statusCode, mimeType: http.mimeType)
        guard response.expectedContentLength <= Int64(DeezerHTTPPolicy.maxBytes) else {
            throw DeezerHTTPError.oversized
        }
        var body = Data()
        for try await byte in bytes {
            try Task.checkCancellation()
            guard body.count < DeezerHTTPPolicy.maxBytes else { throw DeezerHTTPError.oversized }
            body.append(byte)
        }
        return DeezerHTTPPayload(status: http.statusCode, mimeType: http.mimeType, body: body)
    }
}

struct DeezerTrackHTTPClient: Sendable {
    typealias Exchange = @Sendable (URLRequest) async throws -> DeezerHTTPPayload
    private let exchange: Exchange

    init(exchange: @escaping Exchange = { try await DeezerNativeTransport().execute($0) }) {
        self.exchange = exchange
    }

    func search(query: String, limit: Int = 20) async throws -> DeezerTrackPage {
        try Task.checkCancellation()
        let request = try DeezerHTTPPolicy.searchRequest(query: query, limit: limit)
        let payload = try await exchange(request)
        try Task.checkCancellation()
        try DeezerHTTPPolicy.validate(status: payload.status, mimeType: payload.mimeType)
        guard payload.body.count <= DeezerHTTPPolicy.maxBytes else { throw DeezerHTTPError.oversized }
        return try DeezerTrackParser.parse(payload.body)
    }
}
