import Foundation
import os
import ApoloEngine

/// Audio playback adapter for Apollo.
///
/// This adapter deliberately does NOT register system media commands or own
/// AVAudioSession: Apollo already owns both.
@MainActor
final class ApoloAudioBackend {
    private struct SeekSignalState: Sendable {
        var armed = false
        var sawSeek = false
        var firstPCMPTS: Double?
    }

    private let engine = ApoloEngine(
        managesSystemMediaControls: false,
        managesAudioSession: false,
        prefetchRemoteRanges: true,
        expandedRemotePrefetch: true
    )
    // Dedicated catalogue backend retains its admitted file through load,
    // playback, stop and any pending operations. Never reuse this slot for
    // a second asset; the controller must retire this backend as a unit.
    private var ownedCatalogueAsset: DeezerOwnedPlaybackAsset?
    private var streamingCatalogueCandidate: DeezerScopedStreamCandidate?
    var ownsCatalogueAsset: Bool { ownedCatalogueAsset != nil || streamingCatalogueCandidate != nil }
    func ownsStreamingCatalogue(_ candidate: DeezerScopedStreamCandidate) -> Bool {
        streamingCatalogueCandidate === candidate
    }
    func ownsCatalogueAsset(_ asset: DeezerOwnedPlaybackAsset) -> Bool {
        ownedCatalogueAsset === asset
    }
    private let seekSignal = OSAllocatedUnfairLock(initialState: SeekSignalState())
    private let rendererPCMRevision = OSAllocatedUnfairLock(initialState: UInt64(0))

    /// First-PCM diagnostic events are renderer evidence, not proof of
    /// audible output. Absence is not proof of silence on a resumed epoch.
    var firstPCMRevision: UInt64 { rendererPCMRevision.withLock { $0 } }


    /// Echoes engine-driven automatic advances back to the app queue.
    var onTrackChange: ((ApoloTrack) -> Void)?

    /// True when the engine already holds a prepared successor for the active
    /// route; the app must not reload on EOF in that case.
    var hasPreparedNext: Bool { engine.hasPreparedNext }
    var preparedNextExternalID: String? { engine.preparedNextExternalID }
    var currentExternalID: String? { engine.currentExternalID }

    init() {
        engine.onTrackChange = { [weak self] track in
            self?.onTrackChange?(track)
        }
        // Apolo emits numeric telemetry only: no source URL or HTTP headers.
        // The existing serialized file logger makes these metrics available
        // in the iPhone Files app without any Mac/Xcode connection.
        engine.setDiagnosticHandler { [weak self] event in
            Log.player.info("APOLO_DIAG \(event)")
            self?.recordSeekDiagnostic(event)
            self?.recordRendererDiagnostic(event)
        }
    }

    var state: PlaybackState { engine.state }
    var currentTime: TimeInterval { engine.currentTime }
    var duration: TimeInterval { engine.duration }
    var usesLibavcodecRoute: Bool { engine.diagnostics.route == .libavcodec }
    /// Live ID3/ICY station song title from Apolo; the app owns enrichment.
    var liveTitle: String? { engine.liveTitle }

    func preparePostSeekSignal() {
        seekSignal.withLock {
            $0 = SeekSignalState(armed: true, sawSeek: false, firstPCMPTS: nil)
        }
    }

    func postSeekFirstPCMPTS() -> Double? {
        seekSignal.withLock { $0.firstPCMPTS }
    }

    private nonisolated func recordRendererDiagnostic(_ event: String) {
        guard event.hasPrefix("renderer.firstPCM "),
              let pts = Self.parseDiagnosticDouble(key: "pts=", in: event),
              pts.isFinite else { return }
        rendererPCMRevision.withLock { $0 &+= 1 }
    }

    private nonisolated func recordSeekDiagnostic(_ event: String) {
        if event.hasPrefix("renderer.seek ") {
            seekSignal.withLock { state in
                guard state.armed else { return }
                state.sawSeek = true
            }
        } else if event.hasPrefix("renderer.firstPCM "),
                  let pts = Self.parseDiagnosticDouble(key: "pts=", in: event) {
            seekSignal.withLock { state in
                guard state.armed, state.sawSeek, state.firstPCMPTS == nil else { return }
                state.firstPCMPTS = pts
            }
        }
    }

    private nonisolated static func parseDiagnosticDouble(key: String, in event: String) -> Double? {
        guard let keyRange = event.range(of: key) else { return nil }
        let suffix = event[keyRange.upperBound...]
        let token = suffix.prefix { !$0.isWhitespace }
        return Double(token)
    }

    /// Apply the current UI's native band values to the existing engine.
    /// Repeated observation notifications must not rebuild identical filters.
    func applyEqualizer(enabled: Bool, gains: [Double]) {
        let settings = EqualizerSettings(bandsDB: ApolloEqualizerPolicy.activeGains(enabled: enabled, values: gains))
        guard engine.equalizer != settings else { return }
        engine.equalizer = settings
    }

    var volume: Float {
        get { engine.volume }
        set { engine.volume = max(0, min(1, newValue)) }
    }

    func load(
        audioURL: URL,
        httpHeaders: [String: String] = [:],
        title: String,
        artist: String,
        album: String? = nil,
        artworkData: Data? = nil,
        sourceMIMEType: String? = nil,
        isAtmos: Bool = false,
        externalID: String? = nil
    ) async throws {
        try await engine.load(
            url: audioURL,
            httpHeaders: httpHeaders,
            metadata: NowPlayingMetadata(
                title: title,
                artist: artist,
                album: album,
                artworkData: artworkData
            ),
            sourceMIMEType: sourceMIMEType,
            isAtmos: isAtmos,
            externalID: externalID
        )
    }

    /// Actual application adapter for an already authorized, inspected
    /// local asset. The normal controller must provide a dedicated fresh
    /// backend and own selection generation, audio session and failure.
    /// This method never chooses another source.
    func loadOwnedCatalogue(_ handoff: DeezerOwnedAudioHandoff,
                            current: CatalogueAddonResolutionContext, now: Date) async throws {
        let asset = try handoff.consumePlaybackAsset(current:current,now:now)
        try await loadOwnedCatalogueAsset(asset,current:current,now:now)
    }

    func loadOwnedCatalogueAsset(_ asset: DeezerOwnedPlaybackAsset,
                                 current: CatalogueAddonResolutionContext, now: Date) async throws {
        guard !ownsCatalogueAsset, currentExternalID == nil else {
            throw DeezerOwnedAudioError.alreadyConsumed
        }
        try asset.claimForRenderer(current:current,now:now)
        ownedCatalogueAsset = asset
        try await load(audioURL:asset.url,title:asset.song.title,
                       artist:asset.song.artistNamesDisplay,album:asset.song.album,
                       sourceMIMEType:asset.mimeType,externalID:asset.song.videoId)
        try Task.checkCancellation()
        guard currentExternalID == asset.song.videoId else {
            throw DeezerMediaAdmissionError.staleContext
        }
    }

    /// Standard streaming route: retain exact canonical identity and let
    /// the existing engine open the authorized provider URL itself.
    func loadStreamingCatalogue(_ candidate: DeezerScopedStreamCandidate,
                                current: CatalogueAddonResolutionContext, now: Date) async throws {
        guard !ownsCatalogueAsset, currentExternalID == nil else {
            throw DeezerOwnedAudioError.alreadyConsumed
        }
        try candidate.claimStandardRenderer(
            scope:DeezerSourceTransportScope.configuredDirectProduction(enabledKeys:current.enabledKeys),
            current:current,now:now)
        streamingCatalogueCandidate = candidate
        try await load(audioURL:candidate.url,title:candidate.song.title,
                       artist:candidate.song.artistNamesDisplay,album:candidate.song.album,
                       sourceMIMEType:candidate.mimeType,externalID:candidate.song.videoId)
        try Task.checkCancellation()
        guard currentExternalID == candidate.song.videoId else {
            throw DeezerMediaAdmissionError.staleContext
        }
    }

    /// Continuous internet radio: do not use the finite-file `load` path.
    /// Apollo still owns session, lock-screen metadata, and playback commands.
    func loadLive(
        stationURL: URL,
        httpHeaders: [String: String] = [:],
        title: String,
        artist: String,
        artworkData: Data? = nil,
        sourceMIMEType: String? = nil
    ) async throws {
        try await engine.loadLive(
            url: stationURL,
            httpHeaders: httpHeaders,
            metadata: NowPlayingMetadata(
                title: title,
                artist: artist,
                artworkData: artworkData
            ),
            sourceMIMEType: sourceMIMEType
        )
    }

    /// Preloads the next finite track on the current route.
    func enqueueNext(
        audioURL: URL,
        httpHeaders: [String: String] = [:],
        title: String,
        artist: String,
        album: String? = nil,
        artworkData: Data? = nil,
        videoId: String,
        sourceMIMEType: String? = nil,
        isAtmos: Bool = false
    ) async {
        await engine.enqueueNext(
            ApoloTrack(
                url: audioURL,
                httpHeaders: httpHeaders,
                metadata: NowPlayingMetadata(
                    title: title,
                    artist: artist,
                    album: album,
                    artworkData: artworkData
                ),
                sourceMIMEType: sourceMIMEType,
                isAtmos: isAtmos,
                externalID: videoId
            )
        )
    }

    func play() { engine.play() }
    func pause() { engine.pause() }
    func seek(to seconds: TimeInterval) async { await engine.seek(to: seconds) }
    func stop() { engine.stop() }
}
