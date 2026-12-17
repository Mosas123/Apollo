#if PM01_CAPTURE
import Foundation

/// Test-build-only, local-only metadata capture. No provider/network API here.
enum PM01Capture {
    // Any canonical Deezer track in a diagnostic-enabled build. The sink
    // retains the existing hard session caps; no non-canonical IDs are exported.
    static func acceptsCanonicalID(_ id: String) -> Bool {
        let prefix = "deezer:track:"
        guard id.hasPrefix(prefix) else { return false }
        let digits = id.dropFirst(prefix.count)
        return (1...19).contains(digits.utf8.count)
            && digits.utf8.allSatisfy { (48...57).contains($0) }
            && digits.first != "0"
            && Int64(digits) != nil
    }

    enum Provider: String, Codable, Sendable { case youtube, jio, addon }
    enum Stage: String, Codable, Sendable { case search, identity, album, albumCache, lookup, carrier, cache, handoff }
    enum Phase: String, Codable, Sendable { case raw, parsed, outcome }
    enum Status: String, Codable, Sendable {
        case returned, requestFailed, cancelled, noResult, eligible, rejected, unavailable, bound, cacheHit, selected
    }

    struct Trace: Sendable {
        let canonicalID: String
        let provider: Provider
        let stage: Stage
        let queryIndex: Int?
        let id = UUID().uuidString
        let started = DispatchTime.now().uptimeNanoseconds
    }

    @TaskLocal static var current: Trace? = nil

    static func trace(_ id: String?, _ provider: Provider, _ stage: Stage, queryIndex: Int? = nil) -> Trace? {
        guard let id, acceptsCanonicalID(id) else { return nil }
        return Trace(canonicalID: id, provider: provider, stage: stage, queryIndex: queryIndex)
    }

    // Metadata only. Never pass endpoint, URL, request headers, account or installation fields.
    struct Metadata: Codable, Sendable {
        let id: String?
        let title: String?
        let artists: [String]
        let creditForm: String
        let album: String?
        let duration: Int?
        let isrc: String?
        let explicit: Bool?
        let media: String?
        let subtitleRuns: [String]?
        let isHiRes: Bool?
        let isAtmos: Bool?
        let isAtmosOnly: Bool?
        let metadataConflicts: [String]?
        let truncated: Bool

        init(id: String? = nil, title: String? = nil, artists: [String] = [],
             creditForm: String = "unknown", album: String? = nil, duration: Int? = nil,
             isrc: String? = nil, explicit: Bool? = nil, media: String? = nil,
             subtitleRuns: [String]? = nil, isHiRes: Bool? = nil, isAtmos: Bool? = nil,
             isAtmosOnly: Bool? = nil, metadataConflicts: [String]? = nil) {
            self.id = id
            self.title = PM01Capture.text(title)
            self.artists = artists.prefix(12).compactMap { PM01Capture.text($0) }
            self.creditForm = creditForm
            self.album = PM01Capture.text(album)
            self.duration = duration.flatMap { $0 > 0 && $0 <= 86400 ? $0 : nil }
            self.isrc = PM01Capture.isrc(isrc)
            self.explicit = explicit
            self.media = PM01Capture.text(media)
            self.subtitleRuns = subtitleRuns.map { $0.prefix(16).compactMap { PM01Capture.text($0) } }
            self.isHiRes = isHiRes
            self.isAtmos = isAtmos
            self.isAtmosOnly = isAtmosOnly
            self.metadataConflicts = metadataConflicts.map { $0.filter { ["credits", "album", "isrc"].contains($0) }.sorted() }
            self.truncated = artists.count > 12 || (subtitleRuns?.count ?? 0) > 16
                || ([title, album, media].compactMap { $0 } + artists + (subtitleRuns ?? []))
                    .contains { $0.count > 160 || PM01Capture.text($0) == nil }
        }
    }

    // Only parsed offer metadata, never a carrier URL or decoded-audio claim.
    struct StreamEvidence: Codable, Sendable {
        let requestedQuality: String?
        let declaredTier: String?
        let bitrate: Int?
        let sampleRateHz: Int?
        let bitDepth: Int?
        let isHiRes: Bool
        let isAtmos: Bool
        let isEncrypted: Bool

        init(requestedQuality: String, declaredTier: String, bitrate: Int,
             sampleRateHz: Int?, bitDepth: Int?, isHiRes: Bool, isAtmos: Bool, isEncrypted: Bool) {
            self.requestedQuality = PM01Capture.text(requestedQuality)
            self.declaredTier = PM01Capture.text(declaredTier)
            self.bitrate = (1...100_000_000).contains(bitrate) ? bitrate : nil
            self.sampleRateHz = sampleRateHz.flatMap { (1...1_000_000).contains($0) ? $0 : nil }
            self.bitDepth = bitDepth.flatMap { (1...64).contains($0) ? $0 : nil }
            self.isHiRes = isHiRes
            self.isAtmos = isAtmos
            self.isEncrypted = isEncrypted
        }
    }

    struct Row: Codable, Sendable {
        let ordinal: Int
        let metadata: Metadata
        let reason: String?
        let eligible: Bool?
        let identityEligible: Bool?
        let identityReason: String?
        let qualityReason: String?
        let stream: StreamEvidence?
        init(_ ordinal: Int, _ metadata: Metadata, reason: String? = nil, eligible: Bool? = nil,
             identityEligible: Bool? = nil, identityReason: String? = nil, qualityReason: String? = nil,
             stream: StreamEvidence? = nil) {
            self.ordinal = ordinal
            self.metadata = metadata
            self.reason = PM01Capture.text(reason)
            self.eligible = eligible
            self.identityEligible = identityEligible
            self.identityReason = PM01Capture.text(identityReason)
            self.qualityReason = PM01Capture.text(qualityReason)
            self.stream = stream
        }
    }

    struct Event: Codable, Sendable {
        var schema = 1
        let build: String?
        let canonicalID: String
        let requestID: String
        let provider: Provider
        let stage: Stage
        let phase: Phase
        let queryIndex: Int?
        let status: Status
        let elapsedMs: UInt64
        let source: Metadata?
        let rows: [Row]
        let totalRows: Int
        let truncated: Bool
    }

    static func text(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        let lower = value.lowercased()
        guard !["http:", "https:", "://", "www.", "bearer ", "authorization", "cookie=", "token=", "signature=", "apikey=", "api_key=", "password="].contains(where: { lower.contains($0) }) else { return nil }
        let safe = value.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }.map { String($0) }.joined()
        return safe.isEmpty ? nil : String(safe.prefix(160))
    }

    static func duration(_ value: Any?) -> Int? {
        if let integer = value as? Int { return (1...86400).contains(integer) ? integer : nil }
        if let number = value as? Double, number.isFinite, number >= 1, number <= 86400 { return Int(number) }
        guard let string = value as? String, string.utf8.count <= 12 else { return nil }
        let parts = string.split(separator: ":", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count) else { return nil }
        var seconds = 0
        for part in parts {
            guard let component = Int(part), (0...86400).contains(component) else { return nil }
            seconds = seconds * 60 + component
            guard seconds <= 86400 else { return nil }
        }
        return seconds > 0 ? seconds : nil
    }

    static func isrc(_ value: String?) -> String? {
        guard let value else { return nil }
        let normalized = value.replacingOccurrences(of: "-", with: "").uppercased()
        guard normalized.range(of: #"^[A-Z]{2}[A-Z0-9]{3}[0-9]{7}$"#, options: .regularExpression) != nil else { return nil }
        return normalized
    }

    static func publicID(_ id: String, provider: Provider) -> String? {
        let pattern: String
        switch provider {
        case .youtube: pattern = #"^[A-Za-z0-9_-]{11}$"#
        case .jio: pattern = #"^[A-Za-z0-9_-]{1,32}$"#
        case .addon: return nil
        }
        return id.range(of: pattern, options: .regularExpression) != nil ? id : nil
    }

    static func addonID(installation: String, id: String) -> String? {
        store.opaqueID(installation: installation, id: id)
    }

    static func emit(_ trace: Trace?, _ phase: Phase, _ status: Status,
                     source: Metadata? = nil, rows: [Row] = [], totalRows: Int? = nil) {
        guard let trace, acceptsCanonicalID(trace.canonicalID) else { return }
        let limited = Array(rows.prefix(24))
        let total = totalRows ?? rows.count
        let event = Event(build: text(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String),
                          canonicalID: trace.canonicalID, requestID: trace.id, provider: trace.provider,
                          stage: trace.stage, phase: phase, queryIndex: trace.queryIndex, status: status,
                          elapsedMs: (DispatchTime.now().uptimeNanoseconds - trace.started) / 1_000_000,
                          source: source, rows: limited, totalRows: total,
                          truncated: total > limited.count || limited.contains { $0.metadata.truncated }
                              || source?.truncated == true)
        store.submit(event)
    }

    private static let store = PM01CaptureStore(url: FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)
        .first?.appendingPathComponent("pm01-capture.jsonl"))
}

/// Bounded async sink: no IO on resolver task, no log rotation or uploads.
/// A new process replaces this diagnostic-only file on its first captured event.
final class PM01CaptureStore: @unchecked Sendable {
    private let url: URL?
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "Apollo.PM01Capture")
    private let byteLimit: Int
    private let eventLimit: Int
    private var bytes = 0
    private var count = 0
    private var capped = false
    private var opaque: [String: [String: String]] = [:]
    private var opaqueCount = 0
    // Writer state is queue-confined.
    private var started = false
    private var failed = false

    init(url: URL?, byteLimit: Int = 2_000_000, eventLimit: Int = 1000) {
        self.url = url
        self.byteLimit = max(256, byteLimit)
        self.eventLimit = max(1, eventLimit)
    }

    func opaqueID(installation: String, id: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        if let existing = opaque[installation]?[id] { return existing }
        guard opaqueCount < 2000, installation.utf8.count <= 2048, id.utf8.count <= 2048 else { return nil }
        opaqueCount += 1
        let value = "addon-row-" + String(opaqueCount)
        opaque[installation, default: [:]][id] = value
        return value
    }

    func submit(_ event: PM01Capture.Event) {
        guard url != nil, PM01Capture.acceptsCanonicalID(event.canonicalID),
              var encoded = try? JSONEncoder().encode(event) else { return }
        encoded.append(0x0A)
        lock.lock(); defer { lock.unlock() }
        guard !capped else { return }
        // Reserve space for a terminal cap marker.
        guard count < eventLimit, bytes + encoded.count <= byteLimit - 128 else {
            capped = true
            enqueue(Data("{\"schema\":1,\"status\":\"captureLimitReached\",\"truncated\":true}\n".utf8))
            return
        }
        bytes += encoded.count
        count += 1
        enqueue(encoded)
    }

    private func enqueue(_ data: Data) {
        queue.async { [self] in
            guard let url, !failed else { return }
            do {
                if !started {
                    try Data().write(to: url, options: .atomic)
                    started = true
                }
                let handle = try FileHandle(forWritingTo: url)
                defer { try? handle.close() }
                try handle.seekToEnd()
                try handle.write(contentsOf: data)
            } catch { failed = true }
        }
    }

    // Test synchronization only; never called by playback.
    func flushForTesting() { queue.sync {} }
}
#endif
