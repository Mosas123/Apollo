//
//  InnerTubeClient.swift
//  ApolloTube
//
//  Created by 686udjie on 03/10/2026.
//

// Minimal transport actor. Returns raw JSON - apps parse
// music vs. video schemas themselves.

import Foundation

/// Shared InnerTube transport.
public actor InnerTubeClient {
    public private(set) var config: ApolloTubeConfig
    let session: URLSession
    private let decoder: JSONDecoder

    var auth: AuthState

    // Only identical player POSTs on this transport may share network work.
    private var playerRequests: [PlayerRequestKey: Task<Data, Error>] = [:]
    private(set) var requestScope = UUID()

    public init(config: ApolloTubeConfig, auth: AuthState = .guest) {
        self.config = config
        self.auth = auth

        let sessionConfig = URLSessionConfiguration.default
        sessionConfig.timeoutIntervalForRequest = config.timeoutSeconds
        self.session = URLSession(configuration: sessionConfig)

        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        self.decoder = decoder
    }

    // MARK: - Auth

    public func updateAuth(_ auth: AuthState) {
        self.auth = auth
        requestScope = UUID()
    }

    public func currentAuth() -> AuthState {
        auth
    }

    /// New default locale (and Accept-Language) for future requests.
    public func updateLocale(_ locale: YouTubeLocale) {
        config.defaultLocale = locale
        config.acceptLanguage = "en-\(locale.gl),en;q=0.9"
        requestScope = UUID()
    }

    // MARK: - Endpoints (raw JSON, app parses)

    public func browse(
        browseId: String? = nil,
        params: String? = nil,
        continuation: String? = nil,
        formData: [String: Any]? = nil,
        client: YouTubeClient? = nil,
        locale: YouTubeLocale? = nil,
        poToken: String? = nil
    ) async throws -> TubeJSON {
        var body: [String: Any] = ["context": contextDict(client: client, locale: locale)]
        if let browseId { body["browseId"] = browseId }
        if let params { body["params"] = params }
        if let continuation { body["continuation"] = continuation }
        if let formData { body["formData"] = formData }
        if let poToken { body["serviceIntegrityDimensions"] = ["poToken": poToken] }
        return try await post(endpoint: "browse", body: body, client: client)
    }

    public func search(
        query: String,
        params: String? = nil,
        continuation: String? = nil,
        client: YouTubeClient? = nil,
        locale: YouTubeLocale? = nil
    ) async throws -> TubeJSON {
        var body: [String: Any] = [
            "context": contextDict(client: client, locale: locale),
            "query": query
        ]
        if let params { body["params"] = params }
        if let continuation { body["continuation"] = continuation }
        return try await post(endpoint: "search", body: body, client: client)
    }

    public func next(
        videoId: String? = nil,
        playlistId: String? = nil,
        index: Int? = nil,
        continuation: String? = nil,
        client: YouTubeClient? = nil,
        locale: YouTubeLocale? = nil
    ) async throws -> TubeJSON {
        var body: [String: Any] = ["context": contextDict(client: client, locale: locale)]
        if let videoId { body["videoId"] = videoId }
        if let playlistId { body["playlistId"] = playlistId }
        if let index { body["index"] = index }
        // Comments, related rows and transcripts paginate through `next`.
        if let continuation { body["continuation"] = continuation }
        return try await post(endpoint: "next", body: body, client: client)
    }

    public func player(
        videoId: String,
        playlistId: String? = nil,
        client: YouTubeClient? = nil,
        locale: YouTubeLocale? = nil,
        options: PlayerRequestOptions = .default
    ) async throws -> TubeJSON {
        let client = client ?? config.defaultClient
        let body = makePlayerBody(
            videoId: videoId,
            playlistId: playlistId,
            client: client,
            locale: locale ?? config.defaultLocale,
            options: options
        )
        return try await post(endpoint: "player", body: body, client: client)
    }

    /// Typed `/player` decode.
    public func playerResponse<T: Decodable>(
        videoId: String,
        playlistId: String? = nil,
        client: YouTubeClient? = nil,
        locale: YouTubeLocale? = nil,
        options: PlayerRequestOptions = .default,
        as type: T.Type = T.self
    ) async throws -> T {
        let client = client ?? config.defaultClient
        let body = makePlayerBody(
            videoId: videoId,
            playlistId: playlistId,
            client: client,
            locale: locale ?? config.defaultLocale,
            options: options
        )
        let data = try await postData(endpoint: "player", body: body, client: client)
        do {
            return try decoder.decode(T.self, from: data)
        } catch {
            throw InnerTubeError.decodingFailed
        }
    }

    // MARK: - Core POST

    /// `/player` body.
    private func makePlayerBody(
        videoId: String,
        playlistId: String?,
        client: YouTubeClient,
        locale: YouTubeLocale,
        options: PlayerRequestOptions
    ) -> [String: Any] {
        var body: [String: Any] = [
            "context": contextDict(client: client, locale: locale),
            "videoId": videoId,
            "contentCheckOk": true,
            "racyCheckOk": true
        ]
        if !client.useMusicPlayerEndpoint {
            body["videoCheckOk"] = true
        }
        if let playlistId {
            body["playlistId"] = playlistId
        }
        if let signatureTimestamp = options.signatureTimestamp {
            var contentPlaybackContext: [String: Any] = ["signatureTimestamp": signatureTimestamp]
            if !client.useMusicPlayerEndpoint {
                contentPlaybackContext["html5Preference"] = "HTML5_PREF_WANTS"
            }
            body["playbackContext"] = ["contentPlaybackContext": contentPlaybackContext]
        }
        if let poToken = options.poToken {
            body["serviceIntegrityDimensions"] = ["poToken": poToken]
        }
        if client.isEmbedded {
            body["thirdParty"] = ["embedUrl": "https://www.youtube.com/embed/\(videoId)"]
        }
        return body
    }

    func post(
        endpoint: String,
        body: [String: Any],
        client: YouTubeClient?,
        retryPolicy: RetryPolicy = .innerTube
    ) async throws -> TubeJSON {
        let data = try await postData(endpoint: endpoint, body: body, client: client, retryPolicy: retryPolicy)
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw InnerTubeError.decodingFailed
        }
        // Every response carries the visitor id; keep the latest for later calls.
        if let responseContext = json["responseContext"] as? [String: Any],
           let visitorData = responseContext["visitorData"] as? String {
            auth.visitorData = visitorData
        }
        return TubeJSON(json)
    }

    func postData(
        endpoint: String,
        body: [String: Any],
        client: YouTubeClient?,
        retryPolicy: RetryPolicy = .innerTube
    ) async throws -> Data {
        let client = client ?? config.defaultClient
        let requestID = String(UUID().uuidString.prefix(8))
        let request = RequestBuilder.buildRequest(
            config: config,
            endpoint: endpoint,
            body: body,
            client: client,
            auth: auth
        )
        let hasCookie = request.value(forHTTPHeaderField: "Cookie") != nil
        let hasAuth = request.value(forHTTPHeaderField: "Authorization") != nil
        let hasAuthUser = request.value(forHTTPHeaderField: "X-Goog-AuthUser") != nil
        let authAvailable = auth.sapisid != nil && !auth.cookies.isEmpty
        let sapisid = auth.sapisid != nil ? "yes" : "no"
        let visitorData = auth.visitorData != nil ? "yes" : "no"
        let dataSyncId = auth.dataSyncId != nil ? "yes" : "no"
        let poToken = body["serviceIntegrityDimensions"] != nil ? "yes" : "no"
        let url = request.url?.absoluteString ?? "?"
        ApolloTubeLog.debug(
            "[HTTP][\(requestID)] → \(endpoint) url=\(url)"
                + " client=\(client.clientName)/\(client.clientVersion) clientId=\(client.clientId)"
                + " clientLoginSupported=\(client.loginSupported) authAvailable=\(authAvailable)"
                + " cookies=\(auth.cookies.count) sapisid=\(sapisid) visitorData=\(visitorData)"
                + " dataSyncId=\(dataSyncId) hasCookie=\(hasCookie) hasAuth=\(hasAuth)"
                + " hasAuthUser=\(hasAuthUser) poToken=\(poToken)"
                + " body=\(Self.bodyDiagnostics(body))"
        )
        let operation: @Sendable () async throws -> Data = { [session] in
            try await retryPolicy.run(
            { try await Self.postOnce(request: request, session: session, requestID: requestID, endpoint: endpoint) },
            isRetryable: Self.isRetryable,
            onRetry: { attempt, error in
                ApolloTubeLog.debug("[HTTP][\(requestID)] retry=\(attempt + 1) endpoint=\(endpoint)")
            }
            )
        }
        try Task.checkCancellation()
        // Only share guest player requests. Authenticated requests and custom
        // retry policies retain their existing independent execution.
        guard endpoint == "player", auth.cookies.isEmpty, auth.sapisid == nil,
              auth.dataSyncId == nil,
              retryPolicy.maxAttempts == RetryPolicy.innerTube.maxAttempts,
              retryPolicy.baseDelay == RetryPolicy.innerTube.baseDelay,
              retryPolicy.factor == RetryPolicy.innerTube.factor,
              retryPolicy.maxDelay == RetryPolicy.innerTube.maxDelay,
              retryPolicy.jitter == RetryPolicy.innerTube.jitter,
              let key = PlayerRequestKey(request: request, scope: requestScope) else {
            return try await operation()
        }
        return try await sharePlayerRequest(key, operation: operation)
    }

    // Injectable operation for deterministic concurrency tests without network.
    func sharePlayerRequest(_ key: PlayerRequestKey,
                            operation: @escaping @Sendable () async throws -> Data) async throws -> Data {
        try Task.checkCancellation()
        guard key.scope == requestScope else { throw CancellationError() }
        if let existing = playerRequests[key] {
            let data = try await existing.value
            try Task.checkCancellation()
            guard key.scope == requestScope else { throw CancellationError() }
            return data
        }
        guard playerRequests.count < 16 else { return try await operation() }
        let task = Task { try await operation() }
        playerRequests[key] = task
        defer { playerRequests.removeValue(forKey: key) }
        let data = try await task.value
        try Task.checkCancellation()
        guard key.scope == requestScope else { throw CancellationError() }
        return data
    }

    private nonisolated static func postOnce(
        request: URLRequest,
        session: URLSession,
        requestID: String,
        endpoint: String
    ) async throws -> Data {
        let (data, response) = try await session.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            ApolloTubeLog.error("[HTTP][\(requestID)] ← endpoint=\(endpoint) invalid response")
            throw InnerTubeError.invalidResponse
        }
        let responseHeaders = httpResponse.allHeaderFields.keys.compactMap { $0 as? String }.sorted().joined(separator: ",")
        let status = httpResponse.statusCode
        let contentType = httpResponse.value(forHTTPHeaderField: "Content-Type") ?? "none"
        ApolloTubeLog.debug(
            "[HTTP][\(requestID)] ← endpoint=\(endpoint) status=\(status)"
                + " bytes=\(data.count) contentType=\(contentType) headers=[\(responseHeaders)]"
        )
        guard (200 ... 299).contains(httpResponse.statusCode) else {
            ApolloTubeLog.debug("[HTTP][\(requestID)] failed status=\(status) bytes=\(data.count)")
            throw InnerTubeError.httpError(statusCode: httpResponse.statusCode, data: data)
        }
        return data
    }

    private nonisolated static func bodyDiagnostics(_ body: [String: Any]) -> String {
        let keys = body.keys.sorted().joined(separator: ",")
        let context = body["context"] as? [String: Any]
        let client = context?["client"] as? [String: Any]
        let user = context?["user"] as? [String: Any]
        let clientName = client?["clientName"] as? String ?? "?"
        let clientVersion = client?["clientVersion"] as? String ?? "?"
        let browseID = body["browseId"] as? String ?? "-"
        let onBehalf = user?["onBehalfOfUser"] != nil ? "yes" : "no"
        let continuation = body["continuation"] as? String
        let queryLength = (body["query"] as? String)?.count ?? 0
        return "keys=[\(keys)] contextClient=\(clientName)/\(clientVersion)"
            + " userOnBehalfOfUser=\(onBehalf) browseId=\(browseID)"
            + " continuation=\(continuation == nil ? "no" : "yes") queryLength=\(queryLength)"
    }

    private nonisolated static let isRetryable: @Sendable (Error) -> Bool = { error in
        if case InnerTubeError.httpError(let code, _) = error {
            // 5xx and rate-limits are transient; 4xx (bad request, blocked) are not.
            return code >= 500 || code == 429
        }
        switch error {
        case InnerTubeError.decodingFailed, InnerTubeError.invalidResponse:
            // A 200 with an undecodable body will not recover by retrying.
            return false
        case is CancellationError:
            return false
        case let urlError as URLError:
            return urlError.code != .cancelled
        default:
            return true
        }
    }

    // MARK: - Context

    func contextDict(
        client: YouTubeClient?,
        locale: YouTubeLocale?
    ) -> [String: Any] {
        let client = client ?? config.defaultClient
        let locale = locale ?? config.defaultLocale

        var clientDict: [String: Any] = [
            "clientName": client.clientName,
            "clientVersion": client.clientVersion,
            "gl": locale.gl,
            "hl": locale.hl
        ]
        if let visitorData = auth.visitorData {
            clientDict["visitorData"] = visitorData
        }
        if client.includeUserAgentInContext {
            clientDict["userAgent"] = client.userAgent
        }
        if let osName = client.osName { clientDict["osName"] = osName }
        if let osVersion = client.osVersion { clientDict["osVersion"] = osVersion }
        if let deviceMake = client.deviceMake { clientDict["deviceMake"] = deviceMake }
        if let deviceModel = client.deviceModel { clientDict["deviceModel"] = deviceModel }
        if let androidSdkVersion = client.androidSdkVersion {
            clientDict["androidSdkVersion"] = androidSdkVersion
        }
        if let platform = client.platform { clientDict["platform"] = platform }
        if let clientScreen = client.clientScreen { clientDict["clientScreen"] = clientScreen }
        if let embedUrl = client.embedUrl {
            clientDict["embedUrl"] = embedUrl
        }

        var context: [String: Any] = [
            "client": clientDict,
            "request": ["internalExperimentFlags": [] as [String], "useSsl": true]
        ]
        // DATASYNC_ID is only needed for explicit delegated/channel sessions.
        // Sending it for the normal signed-in account makes WEB browse and
        // account_menu return a generic backend 500.
        context["user"] = ["lockedSafetyMode": false]
        return context
    }
}

// Request equality is intentionally conservative: body bytes and all explicit
// headers must match. No credential-bearing keys are logged or persisted.
struct PlayerRequestKey: Hashable, Sendable {
    struct Header: Hashable, Sendable {
        let name: String
        let value: String
    }
    let scope: UUID
    let url: String
    let body: Data
    let headers: [Header]

    init?(request: URLRequest, scope: UUID) {
        guard request.httpMethod == "POST", let url = request.url?.absoluteString,
              let body = request.httpBody, request.httpBodyStream == nil,
              request.value(forHTTPHeaderField: "Authorization") == nil,
              request.value(forHTTPHeaderField: "Cookie") == nil else { return nil }
        self.scope = scope
        self.url = url
        self.body = body
        self.headers = (request.allHTTPHeaderFields ?? [:]).map {
            Header(name: $0.key.lowercased(), value: $0.value)
        }.sorted { $0.name == $1.name ? $0.value < $1.value : $0.name < $1.name }
    }
}
