import Foundation

enum LabFailure: Error { case assertion(String), unexpectedExchange }
func check(_ condition: Bool, _ message: String) throws {
    guard condition else { throw LabFailure.assertion(message) }
}
@MainActor
func run(_ name: String, _ body: @MainActor () async throws -> Void) async throws {
    try await body()
    print("PASS \(name)")
}
func mock(status: Int = 200, mime: String? = "application/json", body: String = #"{"data":[]}"#) -> DeezerTrackHTTPClient {
    DeezerTrackHTTPClient { _ in
        DeezerHTTPPayload(status: status, mimeType: mime, body: Data(body.utf8))
    }
}
@MainActor
func expectHTTP(_ expected: DeezerHTTPError, _ body: @MainActor () async throws -> Void) async throws {
    do {
        try await body()
        throw LabFailure.assertion("expected \(expected)")
    } catch let error as DeezerHTTPError {
        try check(error == expected, "expected \(expected), got \(error)")
    }
}

@main struct TransportLab {
    static func main() async {
        do {
            try await run("exact public route and encoded query") {
                let query = "Beyoncé + A&B #1"
                let request = try DeezerHTTPPolicy.searchRequest(query: query, limit: 5)
                guard let url = request.url, let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
                    throw LabFailure.assertion("URL")
                }
                try check(parts.scheme == "https" && parts.host == "api.deezer.com" && parts.path == "/search/track", "route")
                try check(parts.queryItems == [URLQueryItem(name: "q", value: query), URLQueryItem(name: "limit", value: "5")], "query round trip")
                try check(parts.percentEncodedQuery?.contains("%2B") == true, "plus escaped")
                try check(request.httpMethod == "GET" && request.value(forHTTPHeaderField: "Accept") == "application/json", "method")
                try check(request.value(forHTTPHeaderField: "Authorization") == nil && !request.httpShouldHandleCookies, "no auth")
            }
            try await run("blank query rejected without exchange") {
                let client = DeezerTrackHTTPClient { _ in throw LabFailure.unexpectedExchange }
                try await expectHTTP(.invalidQuery) { _ = try await client.search(query: " \n ") }
            }
            try await run("oversized query rejected") {
                try await expectHTTP(.invalidQuery) { _ = try await mock().search(query: String(repeating: "x", count: 513)) }
            }
            try await run("invalid limit rejected") {
                try await expectHTTP(.invalidLimit) { _ = try await mock().search(query: "test", limit: 51) }
                try await expectHTTP(.invalidLimit) { _ = try await mock().search(query: "test", limit: 0) }
            }
            try await run("valid empty page") {
                let page = try await mock().search(query: "test")
                try check(page.tracks.isEmpty, "empty")
            }
            try await run("valid track passes through parser") {
                let page = try await mock(body: #"{"data":[{"id":3457399831,"title":"DUMBO","isrc":"USSM12503074","duration":238,"artist":{"id":4495513,"name":"Travis Scott"}}]}"#).search(query: "test")
                try check(page.tracks.first?.durationMS == 238000 && page.tracks.first?.isrc == "USSM12503074", "metadata")
            }
            try await run("403 denied (no retry in client)") {
                let client = DeezerTrackHTTPClient { _ in
                    DeezerHTTPPayload(status: 403, mimeType: "text/html", body: Data())
                }
                try await expectHTTP(.http(403)) { _ = try await client.search(query: "test") }
            }
            try await run("redirect and rate limit are errors") {
                for status in [302, 401, 429, 503] {
                    try await expectHTTP(.http(status)) { _ = try await mock(status: status).search(query: "test") }
                }
            }
            try await run("non JSON rejected") {
                try await expectHTTP(.unexpectedContentType) { _ = try await mock(mime: "text/html").search(query: "test") }
                try await expectHTTP(.unexpectedContentType) { _ = try await mock(mime: nil).search(query: "test") }
            }
            try await run("API error HTTP 200 preserved") {
                do {
                    _ = try await mock(body: #"{"error":{"code":50}}"#).search(query: "test")
                    throw LabFailure.assertion("expected API error")
                } catch let e as DeezerSearchParseError {
                    try check(e == .api(code: 50), "API error")
                }
            }
            try await run("body size cap") {
                let client = DeezerTrackHTTPClient { _ in
                    DeezerHTTPPayload(status: 200, mimeType: "application/json", body: Data(repeating: 32, count: 2_000_001))
                }
                try await expectHTTP(.oversized) { _ = try await client.search(query: "test") }
            }
            try await run("network failure propagates") {
                let client = DeezerTrackHTTPClient { _ in throw URLError(.timedOut) }
                do {
                    _ = try await client.search(query: "test")
                    throw LabFailure.assertion("expected timeout")
                } catch let error as URLError {
                    try check(error.code == .timedOut, "timeout")
                }
            }
            try await run("pre-cancelled task never exchanges") {
                let client = DeezerTrackHTTPClient { _ in throw LabFailure.unexpectedExchange }
                let task = Task {
                    withUnsafeCurrentTask { $0?.cancel() }
                    return try await client.search(query: "test")
                }
                do {
                    _ = try await task.value
                    throw LabFailure.assertion("expected cancellation")
                } catch is CancellationError {}
            }
            print("D1.2 PASS: 13/13 cases")
        } catch {
            print("D1.2 FAIL: \(error)")
            exit(1)
        }
    }
}
