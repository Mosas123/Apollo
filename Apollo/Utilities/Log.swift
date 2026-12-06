//
//  Log.swift
//  Apollo
//
//  Created by 686udjie on 20/07/2026.
//

import OSLog
import Synchronization
@preconcurrency import ApolloTube

/// Private diagnostic logs; share sanitized snapshots through Settings.
/// Retain one prior session and rotate the current log at ~1 MB.
final class FileLog: @unchecked Sendable {
    static let shared = FileLog()

    private let queue = DispatchQueue(label: "com.686udjie.Apollo.FileLog")
    private let maxBytes = 1_000_000
    // Persistent handle + running size avoids a stat + open/close per line.
    // Only touched from `queue`.
    private var handle: FileHandle?
    private var currentSize = 0
    // Queue-confined: an earlier logger can run before ApolloApp.init, so the
    // first append also prepares the session if startup has not done so yet.
    private var launchPrepared = false

    private var privateRoot: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first?
            .appendingPathComponent("Diagnostics", isDirectory: true)
    }

    private var legacyRoot: URL? {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
    }

    var fileURL: URL? {
        privateRoot?.appendingPathComponent("log.txt")
    }

    // Queue-confined. Do not rotate over unresolved migration evidence.
    private var legacyWarning = false
    private var migrationBlocked = false
    private var migrationAttempted = false
    private var migrationReady = false
    // A fresh, isolated session must never overwrite unresolved migration evidence.
    private var recoveryLogURL: URL?
    private var ownedSnapshots = Set<URL>()

    func hasLegacyDiagnosticWarning() async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: self.legacyWarning) }
        }
    }

    private func regularFile(_ url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else { return false }
        return values.isRegularFile == true && values.isSymbolicLink != true
    }

    private func exists(_ url: URL) throws -> Bool {
        do {
            _ = try FileManager.default.attributesOfItem(atPath: url.path)
            return true
        } catch let error as NSError {
            if error.domain == NSCocoaErrorDomain && (error.code == NSFileNoSuchFileError || error.code == NSFileReadNoSuchFileError) {
                return false
            }
            throw error
        }
    }

    private func preparePrivateRoot(_ root: URL) throws {
        let fm = FileManager.default
        if !(try exists(root)) {
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
        }
        let values = try root.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else { throw ExportError.invalidDestination }
    }

    // A verified copy must exist before deleting any legacy file.
    // On failure preserve evidence and retry on the next process launch.
    private func migrateLegacy(to root: URL) -> Bool {
        guard let legacyRoot else { legacyWarning = true; migrationBlocked = true; return false }
        let fm = FileManager.default
        legacyWarning = false
        migrationBlocked = false
        for name in ["log.txt", "log.previous.txt"] {
            let source = legacyRoot.appendingPathComponent(name)
            let destination = root.appendingPathComponent(name)
            var verified = false
            do {
                guard try exists(source) else { continue }
                guard regularFile(source) else { throw ExportError.invalidSource }
                let safe = LogRedaction.history(try Data(contentsOf: source))
                if try exists(destination) {
                    guard regularFile(destination), try Data(contentsOf: destination) == safe else {
                        throw ExportError.invalidDestination
                    }
                } else {
                    try safe.write(to: destination, options: .withoutOverwriting)
                }
                guard regularFile(destination), try Data(contentsOf: destination) == safe else {
                    throw ExportError.invalidDestination
                }
                verified = true
                try fm.removeItem(at: source)
            } catch {
                legacyWarning = true
                if !verified { migrationBlocked = true }
            }
        }
        return !legacyWarning
    }

    private init() {}

    /// One reset per process, not per scene activation or return from background.
    /// Synchronous with pending writes to avoid replacing a live file handle.
    /// If logging happens before ApolloApp.init, the first append performs the
    /// same reset and this method will not erase those early launch lines.
    func beginNewLaunch() {
        queue.sync {
            guard let url = self.fileURL else { return }
            _ = self.prepareLaunchFileIfNeeded(url) || self.prepareRecoverySession(url)
        }
    }

    /// Runs only on the serial file queue. Close the writer before atomically
    /// replacing the previous process's log, then reopen on first append.
    /// Keep at most one previous session so a crash remains diagnosable after
    /// relaunch without mixing old messages into the fresh log.
    /// Never append to stale log data if the reset failed.
    private func prepareLaunchFileIfNeeded(_ url: URL) -> Bool {
        guard recoveryLogURL == nil else { return false }
        guard !launchPrepared else { return true }
        let root = url.deletingLastPathComponent()
        do { try preparePrivateRoot(root) } catch {
            legacyWarning = true
            migrationBlocked = true
            return false
        }
        if !migrationAttempted {
            migrationReady = migrateLegacy(to: root)
            migrationAttempted = true
        }
        // Even a verified-but-unremoved legacy file prevents rotation,
        // so a subsequent launch can retry without losing the matching copy.
        guard migrationReady else { return false }
        // Reject symlinks before rotation. Retain existing backup-directory
        // failure semantics, where a failed backup does not block startup.
        for name in ["log.txt", "log.previous.txt"] {
            let target = root.appendingPathComponent(name)
            do {
                if try exists(target) {
                    let values = try target.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .isDirectoryKey])
                    guard values.isSymbolicLink != true,
                          values.isRegularFile == true || values.isDirectory == true else {
                        legacyWarning = true; migrationBlocked = true; return false
                    }
                }
            } catch { legacyWarning = true; migrationBlocked = true; return false }
        }
        try? handle?.close()
        handle = nil

        let previousURL = url.deletingLastPathComponent()
            .appendingPathComponent("log.previous.txt")
        // Preserve diagnostic lines, but never copy legacy raw messages into
        // the shareable backup. If the current session is empty, sanitize the
        // existing backup instead. A backup failure must not block startup.
        if let oldLog = try? Data(contentsOf: url), !oldLog.isEmpty {
            writeSanitizedBackup(oldLog, to: previousURL)
        } else if let previous = try? Data(contentsOf: previousURL), !previous.isEmpty {
            writeSanitizedBackup(previous, to: previousURL)
        }
        do {
            try Data().write(to: url, options: .atomic)
            currentSize = 0
            launchPrepared = true
            return true
        } catch {
            return false
        }
    }

    // Queue confined. Use a unique private directory for a blocked migration.
    // Never rotate or truncate the two canonical files in this mode.
    private func prepareRecoverySession(_ canonical: URL) -> Bool {
        if recoveryLogURL != nil { return true }
        let root = canonical.deletingLastPathComponent()
        do {
            try preparePrivateRoot(root)
            let directory = root.appendingPathComponent("recovery-" + UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            let destination = directory.appendingPathComponent("log.txt")
            try Data().write(to: destination, options: .withoutOverwriting)
            recoveryLogURL = destination
            currentSize = 0
            return true
        } catch {
            return false
        }
    }

    // Prefer privacy over retaining a potentially unsanitized legacy backup.
    // Never recursively remove a directory occupying the backup path.
    private func writeSanitizedBackup(_ data: Data, to url: URL) {
        do {
            try LogRedaction.history(data).write(to: url, options: .atomic)
        } catch {
            var directory: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &directory),
               !directory.boolValue {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    enum ExportError: Error { case unavailable, invalidSource, invalidDestination }

    /// Export only an immutable sanitized snapshot; never hand the original
    /// Documents URL to a share activity. Serialize with rotation and appends.
    func exportSnapshot(previous: Bool) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do {
                    guard let current = self.fileURL else { throw ExportError.unavailable }
                    let name = previous ? "log.previous.txt" : "log.txt"
                    let source: URL
                    if let recovery = self.recoveryLogURL, !previous {
                        source = recovery
                    } else {
                        guard !self.migrationBlocked else { throw ExportError.unavailable }
                        source = current.deletingLastPathComponent().appendingPathComponent(name)
                    }
                    let values = try source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                    guard values.isRegularFile == true, values.isSymbolicLink != true else {
                        throw ExportError.invalidSource
                    }
                    let safe = LogRedaction.history(try Data(contentsOf: source))
                    let fm = FileManager.default
                    // Fresh private temporary directory; user can Save to Files
                    // through the native share sheet. No writes into Downloads.
                    let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
                    try fm.createDirectory(at: dir, withIntermediateDirectories: false)
                    do {
                        let destination = dir.appendingPathComponent(name)
                        try safe.write(to: destination, options: .withoutOverwriting)
                        guard try Data(contentsOf: destination) == safe else { throw ExportError.invalidDestination }
                        self.ownedSnapshots.insert(destination)
                        continuation.resume(returning: destination)
                    } catch {
                        try? fm.removeItem(at: dir)
                        throw error
                    }
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Only release a snapshot issued by this process, after its share activity
    /// completes. Never recursively delete arbitrary paths or follow a symlink.
    func releaseSnapshot(_ snapshot: URL) {
        queue.async {
            guard self.ownedSnapshots.contains(snapshot) else { return }
            let fm = FileManager.default
            let directory = snapshot.deletingLastPathComponent()
            guard let values = try? directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                  values.isDirectory == true, values.isSymbolicLink != true,
                  self.regularFile(snapshot),
                  let children = try? fm.contentsOfDirectory(atPath: directory.path),
                  children == [snapshot.lastPathComponent] else { return }
            do {
                try fm.removeItem(at: snapshot)
                self.ownedSnapshots.remove(snapshot)
                // rmdir only removes an empty directory; never recurse.
                _ = directory.path.withCString { rmdir($0) }
            } catch {
                // Preserve the file if cleanup fails; the OS may purge temp storage.
            }
        }
    }

    func append(_ category: String, _ level: String, _ message: String) {
        queue.async { [weak self] in
            guard let self, let canonical = self.fileURL else { return }
            if self.recoveryLogURL == nil {
                guard self.prepareLaunchFileIfNeeded(canonical) || self.prepareRecoverySession(canonical) else { return }
            }
            let url = self.recoveryLogURL ?? canonical
            let stamp = Self.formatter.string(from: Date())
            let line = "\(stamp) [\(level)][\(category)] \(LogRedaction.message(message))\n"
            guard let data = line.data(using: .utf8) else { return }

            if self.handle == nil {
                self.openHandle(url)
            }

            if self.currentSize > self.maxBytes {
                // Rotate: keep it simple — start a fresh file.
                try? self.handle?.close()
                self.handle = nil
                try? data.write(to: url, options: .atomic)
                self.currentSize = data.count
                self.openHandle(url)
                return
            }

            if let handle = self.handle {
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: data)
                self.currentSize += data.count
            } else {
                try? data.write(to: url, options: .atomic)
                self.currentSize = data.count
            }
        }
    }

    private func openHandle(_ url: URL) {
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil)
        }
        guard let file = try? FileHandle(forWritingTo: url) else { return }
        handle = file
        currentSize = (try? file.seekToEnd()).map { Int($0) } ?? 0
    }

    private static let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter
    }()
}

struct AppLogger {
    let logger: Logger
    var category: String = ""
    /// mpv streams every internal log line through here — far too chatty to
    /// mirror onto disk.
    var writesToDisk: Bool = true
    var redact: Bool = true

    private func emit(_ level: String, _ message: String) {
        guard writesToDisk else { return }
        FileLog.shared.append(category, level, message)
    }

    func debug(_ message: String) {
        let safeMessage = LogRedaction.message(message)
        emit("DEBUG", safeMessage)
        if redact {
            logger.debug("\(safeMessage, privacy: .private)")
        } else {
            logger.debug("\(safeMessage)")
        }
    }

    func info(_ message: String) {
        let safeMessage = LogRedaction.message(message)
        emit("INFO", safeMessage)
        if redact {
            logger.info("\(safeMessage, privacy: .private)")
        } else {
            logger.info("\(safeMessage)")
        }
    }

    func notice(_ message: String) {
        let safeMessage = LogRedaction.message(message)
        emit("NOTICE", safeMessage)
        if redact {
            logger.notice("\(safeMessage, privacy: .private)")
        } else {
            logger.notice("\(safeMessage)")
        }
    }

    func warning(_ message: String) {
        let safeMessage = LogRedaction.message(message)
        emit("WARNING", safeMessage)
        if redact {
            logger.warning("\(safeMessage, privacy: .private)")
        } else {
            logger.warning("\(safeMessage)")
        }
    }

    func error(_ message: String) {
        let safeMessage = LogRedaction.message(message)
        emit("ERROR", safeMessage)
        if redact {
            logger.error("\(safeMessage, privacy: .private)")
        } else {
            logger.error("\(safeMessage)")
        }
    }

    func fault(_ message: String) {
        let safeMessage = LogRedaction.message(message)
        emit("FAULT", safeMessage)
        if redact {
            logger.fault("\(safeMessage, privacy: .private)")
        } else {
            logger.fault("\(safeMessage)")
        }
    }
}

enum Log {
    private static let subsystem = Bundle.main.bundleIdentifier ?? "com.686udjie.Apollo"

    static func wireApolloTube() {
        guard ApolloTubeLog.handler == nil else { return }
        let logger = Logger(
            subsystem: subsystem,
            category: "ApolloTube"
        )
        ApolloTubeLog.handler = { message, level in
            let safeMessage = LogRedaction.message(message)
            switch level {
            case .debug:
                logger.debug("\(safeMessage, privacy: .private)")
            case .info:
                logger.info("\(safeMessage, privacy: .private)")
            case .notice:
                logger.notice("\(safeMessage, privacy: .public)")
                FileLog.shared.append("ApolloTube", "NOTICE", safeMessage)
            case .error:
                logger.error("\(safeMessage, privacy: .public)")
                FileLog.shared.append("ApolloTube", "ERROR", safeMessage)
            }
        }
    }

    static let perf = AppLogger(logger: Logger(subsystem: subsystem, category: "Perf"), category: "perf", redact: false)
    static let player = AppLogger(logger: Logger(subsystem: subsystem, category: "Player"), category: "player", redact: false)
    static let sponsorBlock = AppLogger(logger: Logger(subsystem: subsystem, category: "SponsorBlock"), category: "sponsorBlock", redact: false)
    static let mpv = AppLogger(logger: Logger(subsystem: subsystem, category: "mpv"), category: "mpv", writesToDisk: false, redact: false)
    static let nowPlaying = AppLogger(logger: Logger(subsystem: subsystem, category: "NowPlaying"), category: "nowPlaying")
    static let login = AppLogger(logger: Logger(subsystem: subsystem, category: "Login"), category: "login")
    static let loginViewModel = AppLogger(logger: Logger(subsystem: subsystem, category: "LoginViewModel"), category: "loginViewModel")
    static let db = AppLogger(logger: Logger(subsystem: subsystem, category: "DB"), category: "db")
    static let playlistDetail = AppLogger(logger: Logger(subsystem: subsystem, category: "PlaylistDetail"), category: "playlistDetail")
    static let parser = AppLogger(logger: Logger(subsystem: subsystem, category: "Parser"), category: "parser")
    static let albumDetail = AppLogger(logger: Logger(subsystem: subsystem, category: "AlbumDetail"), category: "albumDetail")
    static let albumDetailViewModel = AppLogger(
        logger: Logger(subsystem: subsystem, category: "AlbumDetailViewModel"), category: "albumDetailViewModel")
    static let artistDetail = AppLogger(logger: Logger(subsystem: subsystem, category: "ArtistDetail"), category: "artistDetail")
    static let podcastDetail = AppLogger(logger: Logger(subsystem: subsystem, category: "PodcastDetail"), category: "podcastDetail")
    static let historyView = AppLogger(logger: Logger(subsystem: subsystem, category: "HistoryView"), category: "historyView")
    static let homeScreenView = AppLogger(logger: Logger(subsystem: subsystem, category: "HomeScreenView"), category: "homeScreenView")
    static let homeViewModel = AppLogger(logger: Logger(subsystem: subsystem, category: "HomeViewModel"), category: "homeViewModel")
    static let explore = AppLogger(logger: Logger(subsystem: subsystem, category: "Explore"), category: "explore")
    static let libraryView = AppLogger(logger: Logger(subsystem: subsystem, category: "LibraryView"), category: "libraryView")
    static let innerTube = AppLogger(logger: Logger(subsystem: subsystem, category: "InnerTube"), category: "innerTube")
    static let playbackState = AppLogger(logger: Logger(subsystem: subsystem, category: "PlaybackState"), category: "playbackState")
    static let registerPlayback = AppLogger(logger: Logger(subsystem: subsystem, category: "RegisterPlayback"), category: "registerPlayback")
    static let search = AppLogger(logger: Logger(subsystem: subsystem, category: "Search"), category: "search")
    static let searchView = AppLogger(logger: Logger(subsystem: subsystem, category: "SearchView"), category: "searchView")
    static let downloadManager = AppLogger(logger: Logger(subsystem: subsystem, category: "DownloadManager"), category: "downloadManager")
    static let sync = AppLogger(logger: Logger(subsystem: subsystem, category: "Sync"), category: "sync")
    static let addSong = AppLogger(logger: Logger(subsystem: subsystem, category: "AddSong"), category: "addSong")
    static let settings = AppLogger(logger: Logger(subsystem: subsystem, category: "Settings"), category: "settings")
}


enum LogRedaction {
    // Defense in depth for free-form disk logs, not a complete secret detector.
    private static let urlPattern = #"(?i)\bhttps?://[^\s<>\"']+"#
    private static let headerPattern = #"(?i)\b(?:authorization|proxy-authorization|cookie|set-cookie)\s*[:=][^\r\n]*"#
    private static let secretPattern = #"(?i)\b(?:access[_-]?token|refresh[_-]?token|api[_-]?key|token|password|secret|credential)\s*[:=]\s*(?:"[^"\r\n]*"|'[^'\r\n]*'|[^\s,;]+)"#
    // Quoted structured fields and folded credentials require conservative
    // handling before the ordinary single-line patterns.
    private static let structuredSecretPattern = #"(?i)["'](?:authorization|proxy-authorization|cookie|set-cookie|access[_-]?token|refresh[_-]?token|api[_-]?key|token|password|secret|credential)["']\s*:\s*(?:"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|[^\s,}]+)"#
    private static let quotedSecretPattern = #"(?i)\b(?:access[_-]?token|refresh[_-]?token|api[_-]?key|token|password|secret|credential)\s*[:=]\s*(?:"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*')"#
    private static let foldedHeaderPattern = #"(?i)\b(?:authorization|proxy-authorization|cookie|set-cookie)\s*[:=][^\r\n]*(?:\r?\n[ \t]+[^\r\n]*)+"#
    private static let bearerPattern = #"(?i)\bbearer[ \t]+[^\s,;"'<>]+"#
    private static let encodedURLPattern = #"(?i)\bhttps?%3a%2f%2f[^\s<>\"']+"#
    private static let escapedURLPattern = #"(?i)\bhttps?:\\/\\/[^\s<>\"']+"#
    // Addon identifiers carry opaque provider configuration, including private
    // manifest URLs. Do not decode, hash, or retain any part of their payload.
    // Match literal and percent-encoded separators, including malformed IDs.
    private static let addonPattern = #"(?i)\baddon(?::|%3a)[^\s<>"',;()\[\]{}]+"#
    private static let rules: [(NSRegularExpression, String)] = [
        (try! NSRegularExpression(pattern: addonPattern), "<addon-redacted>"),
        (try! NSRegularExpression(pattern: structuredSecretPattern), "<secret-redacted>"),
        (try! NSRegularExpression(pattern: quotedSecretPattern), "<secret-redacted>"),
        (try! NSRegularExpression(pattern: foldedHeaderPattern), "<header-redacted>"),
        (try! NSRegularExpression(pattern: encodedURLPattern), "<url>"),
        (try! NSRegularExpression(pattern: escapedURLPattern), "<url>"),
        (try! NSRegularExpression(pattern: urlPattern), "<url>"),
        (try! NSRegularExpression(pattern: headerPattern), "<header-redacted>"),
        (try! NSRegularExpression(pattern: secretPattern), "<secret-redacted>"),
        (try! NSRegularExpression(pattern: bearerPattern), "<secret-redacted>"),
        (try! NSRegularExpression(pattern: #"[\p{Cc}\p{Zl}\p{Zp}]"#), " ")
    ]

    static func message(_ raw: String) -> String {
        var result = raw
        for (regex, replacement) in rules {
            result = regex.stringByReplacingMatches(in: result, range: NSRange(result.startIndex..., in: result), withTemplate: replacement)
        }
        return result
    }

    // Decode legacy text defensively, preserving LF-delimited records.
    static func history(_ data: Data) -> Data {
        let text = String(decoding: data, as: UTF8.self)
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        // Run credential rules across the entire history before sanitizing
        // individual lines. Preserve line boundaries outside matched secrets.
        var sanitized = normalized
        for (regex, replacement) in rules.dropLast() {
            sanitized = regex.stringByReplacingMatches(in: sanitized, range: NSRange(sanitized.startIndex..., in: sanitized), withTemplate: replacement)
        }
        for (regex, replacement) in rules.dropLast() {
            sanitized = regex.stringByReplacingMatches(in: sanitized, range: NSRange(sanitized.startIndex..., in: sanitized), withTemplate: replacement)
        }
        let controls = try! NSRegularExpression(pattern: #"[\p{Cc}\p{Zl}\p{Zp}&&[^\n]]"#)
        let result = controls.stringByReplacingMatches(in: sanitized, range: NSRange(sanitized.startIndex..., in: sanitized), withTemplate: " ")
        return Data(result.utf8)
    }

    /// Never print signed query tokens from Qobuz/addon/CDN URLs into logs.
    static func url(_ raw: String) -> String {
        guard let components = URLComponents(string: raw) else { return "<url>" }
        guard let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host, !host.isEmpty else { return "<url>" }
        // Credentials may live in path segments as well as query parameters.
        // Keep only the scheme and a fixed marker; even a hostname can be private.
        return "\(scheme)://<redacted>"
    }
}

/// High-resolution, lock-guarded timing tracer for skip/playback latency.
/// Emits centrally sanitized `PERF_*` lines to OSLog and private diagnostics.
enum PlaybackPerf {
    private struct Trace: Sendable {
        let startedAt: TimeInterval
        var lastStepAt: TimeInterval
        var videoId: String
        var firstAudioLogged = false
    }

    private struct State: Sendable {
        var traces: [Int: Trace] = [:]
        var latestGeneration: Int = 0
    }

    private static let state = Mutex(State())

    static func now() -> TimeInterval {
        ProcessInfo.processInfo.systemUptime
    }

    static func elapsedMs(since start: TimeInterval) -> Int {
        max(0, Int(((now() - start) * 1000).rounded()))
    }

    static func begin(
        generation: Int,
        trigger: String,
        videoId: String,
        startedAt: TimeInterval? = nil
    ) {
        let current = now()
        let root = startedAt ?? current
        state.withLock { s in
            if s.traces.count >= 24 {
                let cutoff = generation - 16
                s.traces = s.traces.filter { $0.key >= cutoff }
            }
            s.traces[generation] = Trace(startedAt: root, lastStepAt: current, videoId: videoId)
            s.latestGeneration = max(s.latestGeneration, generation)
        }
        let carried = startedAt.map { " carriedMs=\(max(0, Int(((current - $0) * 1000).rounded())))" } ?? ""
        Log.perf.info("PERF_START gen=\(generation) trigger=\(trigger) videoId=\(videoId)\(carried)")
    }

    static func ensureStarted(generation: Int, trigger: String, videoId: String) {
        let created = state.withLock { s -> Bool in
            if s.traces[generation] != nil { return false }
            let t = now()
            s.traces[generation] = Trace(startedAt: t, lastStepAt: t, videoId: videoId)
            s.latestGeneration = max(s.latestGeneration, generation)
            return true
        }
        if created {
            Log.perf.info("PERF_START gen=\(generation) trigger=\(trigger) videoId=\(videoId)")
        }
    }

    static func step(
        generation: Int? = nil,
        _ name: String,
        videoId: String? = nil,
        stepMs explicitStepMs: Int? = nil,
        detail: String? = nil
    ) {
        let t = now()
        let info = state.withLock { s -> (gen: Int, totalMs: Int, deltaMs: Int, vid: String)? in
            let gen = generation ?? s.latestGeneration
            guard var trace = s.traces[gen] else { return nil }
            if let videoId, trace.videoId != videoId {
                trace.videoId = videoId
            }
            let totalMs = max(0, Int(((t - trace.startedAt) * 1000).rounded()))
            let deltaMs = explicitStepMs ?? max(0, Int(((t - trace.lastStepAt) * 1000).rounded()))
            trace.lastStepAt = t
            s.traces[gen] = trace
            return (gen, totalMs, deltaMs, trace.videoId)
        }
        let extra = detail.map { " \($0)" } ?? ""
        guard let info else {
            let stepPart = explicitStepMs.map { " stepMs=\($0)" } ?? ""
            Log.perf.info("PERF_STEP gen=\(generation ?? -1) step=\(name) videoId=\(videoId ?? "?")\(stepPart)\(extra)")
            return
        }
        Log.perf.info(
            "PERF_STEP gen=\(info.gen) step=\(name) totalMs=\(info.totalMs) stepMs=\(info.deltaMs) videoId=\(info.vid)\(extra)"
        )
    }

    static func firstAudio(
        generation: Int? = nil,
        backend: String,
        videoId: String?,
        detail: String? = nil
    ) {
        let t = now()
        let info = state.withLock { s -> (gen: Int, totalMs: Int, deltaMs: Int, vid: String)? in
            let gen = generation ?? s.latestGeneration
            guard var trace = s.traces[gen], !trace.firstAudioLogged else { return nil }
            if let videoId, !trace.videoId.isEmpty, trace.videoId != videoId {
                return nil
            }
            trace.firstAudioLogged = true
            let totalMs = max(0, Int(((t - trace.startedAt) * 1000).rounded()))
            let deltaMs = max(0, Int(((t - trace.lastStepAt) * 1000).rounded()))
            trace.lastStepAt = t
            s.traces[gen] = trace
            return (gen, totalMs, deltaMs, trace.videoId)
        }
        guard let info else { return }
        let extra = detail.map { " \($0)" } ?? ""
        Log.perf.notice(
            "PERF_FIRST_AUDIO gen=\(info.gen) backend=\(backend) totalMs=\(info.totalMs) afterPrevMs=\(info.deltaMs) videoId=\(info.vid)\(extra)"
        )
    }
}
