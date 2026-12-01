import AVFoundation
import Foundation

/// What the audio model heard in one song, or why it couldn't listen.
enum RadioAudioStyleOutcome: Sendable {
    case heard(RadioStyleHearing)
    /// It can't listen to this song (no preview, too short).
    case unavailable(String)
    /// Something broke on the way (network, decoding): worth another try.
    case failed(String)
}

/// The radio's ears: downloads a song's 30 s Deezer preview (about 0.5 MB),
/// turns it into the model's mel patches and asks the style model, and
/// measures tempo, hits, loudness and brightness on the same frames. For
/// seeds (genre and energy) and the songs of the queue (energy), only when
/// the user turned it on and the model is installed. Results are cached on
/// disk for 90 days, so a song is heard once.
actor RadioAudioStyle {
    static let shared = RadioAudioStyle()

    private static let ttl: TimeInterval = 90 * 24 * 60 * 60
    private static let maxPreviewBytes = 4 * 1024 * 1024

    /// Nil when the audio source can answer now; otherwise why not.
    func unavailableReason() async -> String? {
        guard SettingsStore.shared.radioAudioStyle else { return "off" }
        guard await RadioStyleModel.shared.isInstalled else {
            let update = await RadioStyleModel.shared.needsUpdate
            return update ? "model needs an update (Settings → Song style from audio)" : "model not downloaded"
        }
        return nil
    }

    /// What was heard earlier in this song, if anything.
    func cached(_ song: SongItem) async -> RadioStyleHearing? {
        let key = Self.cacheKey(song)
        guard !key.isEmpty else { return nil }
        return await RadioDiscoveryCache.shared.load(RadioStyleHearing.self, for: key)
    }

    func listen(to song: SongItem) async -> RadioAudioStyleOutcome {
        if let reason = await unavailableReason() { return .unavailable(reason) }
        if let known = await cached(song) { return .heard(known) }

        guard let preview = await DeezerRadioClient.shared.preview(
            isrc: song.isrc,
            title: song.title,
            artists: song.artists.map(\.name)
        ) else { return .unavailable("no preview") }

        do {
            let file = try await download(preview.url)
            defer { try? FileManager.default.removeItem(at: file) }
            let signal = try Self.decode(file)
            let source = "Deezer preview of \(preview.title) — \(preview.artist) (\(preview.trackID))"
            guard let hearing = try await analyze(signal: signal, source: source) else {
                return .unavailable("preview too short")
            }
            await remember(hearing, for: song)
            Log.player.info("RADIO_STYLE \(song.title) \(RadioStylePolicy.details(hearing))")
            return .heard(hearing)
        } catch {
            Log.player.error("RADIO_STYLE failed: \(String(describing: error))")
            return .failed("failed: \(Self.describe(error))")
        }
    }

    /// What the model hears in a 16 kHz mono signal (at least 3 s). Throws
    /// when the model can't run.
    func analyze(signal: [Float], source: String) async throws -> RadioStyleHearing? {
        guard signal.count >= RadioStyleFrontEnd.sampleRate * 3 else { return nil }
        let started = Date()
        let mel = RadioStyleFrontEnd.melFrames(signal)
        let patches = RadioStyleFrontEnd.patches(mel)
        guard !patches.isEmpty else { return nil }
        let output = try await RadioStyleModel.shared.output(patches: patches)
        let labels = await RadioStyleModel.shared.labels
        let moodNames = await RadioStyleModel.shared.moodNames
        var hearing = RadioStylePolicy.hearing(
            rows: output.activations,
            labels: labels,
            source: source,
            moodRows: output.moods,
            moodNames: moodNames
        )
        // Tempo, hits, loudness and brightness come from the same frames.
        hearing.sound = RadioSoundPolicy.reading(mel: mel, signal: signal)
        let elapsed = Int(Date().timeIntervalSince(started) * 1000)
        Log.player.info("RADIO_STYLE analyzed patches=\(patches.count) ms=\(elapsed)")
        return hearing
    }

    /// Keeps what was heard for this song (90 days); a later, fuller
    /// hearing (the song itself while it plays) replaces a preview's.
    func remember(_ hearing: RadioStyleHearing, for song: SongItem) async {
        let key = Self.cacheKey(song)
        guard !key.isEmpty else { return }
        await RadioDiscoveryCache.shared.store(hearing, for: key, ttl: Self.ttl)
    }

    // MARK: - Helpers

    private static func cacheKey(_ song: SongItem) -> String {
        let key = RadioKeys.key(song)
        // v4: hearings carry the sound measures (tempo, hits, loudness).
        return key.isEmpty ? "" : "style.v4.\(key)"
    }

    private func download(_ url: URL) async throws -> URL {
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        let (temporary, response) = try await URLSession.shared.download(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            try? FileManager.default.removeItem(at: temporary)
            throw RadioAudioStyleError.http(http.statusCode)
        }
        let size = (try? temporary.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size > 0, size <= Self.maxPreviewBytes else {
            try? FileManager.default.removeItem(at: temporary)
            throw RadioAudioStyleError.badPreview
        }
        // AVAudioFile picks the decoder from the extension.
        let named = FileManager.default.temporaryDirectory
            .appendingPathComponent("radio-preview-\(UUID().uuidString).mp3")
        try FileManager.default.moveItem(at: temporary, to: named)
        return named
    }

    /// The whole file as 16 kHz mono samples.
    private static func decode(_ file: URL) throws -> [Float] {
        let audio = try AVAudioFile(forReading: file)
        let format = audio.processingFormat
        let frames = AVAudioFrameCount(audio.length)
        guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else {
            throw RadioAudioStyleError.badPreview
        }
        try audio.read(into: buffer)
        guard let data = buffer.floatChannelData else { throw RadioAudioStyleError.badPreview }
        let length = Int(buffer.frameLength)
        let channels = (0..<Int(format.channelCount)).map { channel in
            Array(UnsafeBufferPointer(start: data[channel], count: length))
        }
        return RadioStyleFrontEnd.monoSignal(channels: channels, sampleRate: format.sampleRate)
    }

    private static func describe(_ error: Error) -> String {
        RadioStyleErrorText.describe(error)
    }
}

enum RadioAudioStyleError: Error, CustomStringConvertible {
    case http(Int)
    case badPreview

    var description: String {
        switch self {
        case let .http(code): return "preview HTTP \(code)"
        case .badPreview: return "unreadable preview"
        }
    }
}
