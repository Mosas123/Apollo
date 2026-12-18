//
//  ApolloApp.swift
//  Apollo
//
//  Created by 686udjie on 28/06/2026.
//

import Nuke
import SwiftUI
import UIKit

@main
struct ApolloApp: App {
    @State private var settings = SettingsStore.shared
    // The existing native factory is fail-closed. Keep one actor for the
    // app lifetime if a future approved catalogue contract enables it.
    private let deezerSession: DeezerCatalogueScreenSession?
    private let artistReleaseExpansion: DeezerArtistReleaseExpansion?
    private let recordingAliasVerifier: CatalogRecordingAliasVerifier?

    init() {
        // New process = clean Documents/log.txt; foreground transitions do not
        // reset it. FileLog also handles any messages emitted before this init.
        FileLog.shared.beginNewLaunch()
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "unknown"
        Log.player.info("APP_LOG_SESSION_START build=\(build)")
        // The cutover branch never falls back to the previous music catalogue.
        // When the native factory is disabled this exchange sends no requests.
        let liveCatalogue = DeezerNativeTransport.sharedCatalogue
        let client = liveCatalogue ?? DeezerUnifiedCatalogue(exchange: { _ in
            throw CatalogError.unsupported
        })
        deezerSession = DeezerCatalogueScreenSession(client:client)
        let identityResolver = liveCatalogue.map { catalogue in
            CatalogIdentityStore.resolver(scope: CatalogIdentityRequestScope(catalogue: catalogue))
        }
        if let liveCatalogue, let identityResolver {
            artistReleaseExpansion = identityResolver.artistReleaseExpansion(catalogue: liveCatalogue)
            recordingAliasVerifier = identityResolver.recordingAliasVerifier()
        } else {
            artistReleaseExpansion = nil
            recordingAliasVerifier = nil
        }
        Self.resetOldMusicQueueOnce()
        configureNuke()
        configureURLCache()
        ensureDirectories()
        Self.pruneSyncDiagnostics()
        NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { _ in
            // Clear the cache actually installed on the pipeline (see
            // configureNuke); `ImageCache.shared` is a different instance.
            ImagePipeline.shared.configuration.imageCache?.removeAll()
            AsyncImageView.clearArtworkCache()
            URLCache.shared.removeAllCachedResponses()
        }
        Log.wireApolloTube()
        PlayerController.registerRemoteControlSupport()
        observePlaybackSettings()
        Task { await InnerTubeClient.apolloShared.syncApolloLocale() }
    }

    /// Re-applies native playback settings whenever the user changes the
    /// equalizer or the audio filters from any screen.
    private func observePlaybackSettings() {
        func register() {
            withObservationTracking {
                let settings = SettingsStore.shared
                _ = settings.equalizerEnabled
                _ = settings.equalizerGains
                _ = settings.audioNormalization
                _ = settings.gaplessPlayback
            } onChange: {
                Task { @MainActor in
                    PlayerController.shared.applyPlaybackSettings()
                    register()
                }
            }
        }
        register()
    }

    var body: some Scene {
        WindowGroup {
            ContentView(deezerSession:deezerSession)
                .preferredColorScheme(settings.preferredColorScheme)
                .tint(settings.accentColor)
                .environment(settings)
                .environment(\.downloadManager, DownloadManager.shared)
                .environment(\.deezerArtistReleaseExpansion, artistReleaseExpansion)
                .environment(\.catalogRecordingAliasVerifier, recordingAliasVerifier)
        }
    }

    /// Keep a recoverable copy of the old queue. This is independent of
    /// user preferences and never rewrites a later restored queue.
    private static func resetOldMusicQueueOnce() {
        let defaults = UserDefaults.standard
        let marker = "library.musicResetQueue.v14"
        let key = "nowPlaying.queue"
        guard !defaults.bool(forKey:marker) else { return }
        guard let data = defaults.data(forKey:key) else {
            defaults.set(true,forKey:marker)
            return
        }
        guard let songs = try? JSONDecoder().decode([SongItem].self,from:data) else { return }
        let kept = songs.enumerated().filter { _,song in
            guard song.contentKind == nil || song.contentKind == .music else { return true }
            let id = song.videoId
            let knownMusic = id.hasPrefix("deezer:track:") ||
                id.range(of:#"^[A-Za-z0-9_-]{11}$"#,options:.regularExpression) != nil ||
                ["jiosaavn:","qobuz:","audius:","addon:"].contains(where:{ id.hasPrefix($0) })
            return !knownMusic
        }
        if kept.count != songs.count {
            guard let updated = try? JSONEncoder().encode(kept.map(\.element)) else { return }
            let oldIndex = defaults.integer(forKey:"nowPlaying.queueIndex")
            defaults.set(data,forKey:"library.musicResetQueue.backup.v14")
            defaults.set(oldIndex,forKey:"library.musicResetQueue.index.v14")
            if let position = defaults.dictionary(forKey:"nowPlaying.lastPosition") {
                defaults.set(position,forKey:"library.musicResetQueue.position.v14")
            }
            if kept.isEmpty {
                defaults.removeObject(forKey:key)
                defaults.removeObject(forKey:"nowPlaying.queueIndex")
                defaults.removeObject(forKey:"nowPlaying.lastPosition")
            } else {
                let next = kept.firstIndex { $0.offset >= oldIndex } ?? kept.count - 1
                defaults.set(updated,forKey:key)
                defaults.set(next,forKey:"nowPlaying.queueIndex")
                if kept[next].offset != oldIndex { defaults.removeObject(forKey:"nowPlaying.lastPosition") }
            }
        }
        defaults.set(true,forKey:marker)
    }

    private func configureNuke() {
        let dataCache = try? DataCache(name: "com.cl0udly.apollo.nuke")
        // 300 MB is plenty for covers and evicts with LRU; 2 GB accumulated too
        // much compared with other players.
        dataCache?.sizeLimit = 200 * 1024 * 1024

        var config = ImagePipeline.Configuration()
        config.dataCache = dataCache
        config.imageCache = ImageCache(costLimit: 64 * 1024 * 1024)

        ImagePipeline.shared = ImagePipeline(configuration: config)
    }

    /// Bounded HTTP cache for API/JSON responses instead of the system default.
    private func configureURLCache() {
        URLCache.shared = URLCache(
            memoryCapacity: 16 * 1024 * 1024,
            diskCapacity: 64 * 1024 * 1024,
            diskPath: "com.cl0udly.apollo.urlcache"
        )
    }

    /// Diagnostic playlist dumps are timestamped and were never deleted. Keep
    /// only the five newest.
    private static func pruneSyncDiagnostics() {
        let fm = FileManager.default
        guard let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        let dir = docs.appendingPathComponent("sync-debug", isDirectory: true)
        guard let files = try? fm.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        let sorted = files.sorted {
            let a = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let b = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return a > b
        }
        for url in sorted.dropFirst(5) {
            try? fm.removeItem(at: url)
        }
    }

    private func ensureDirectories() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
        try? FileManager.default.createDirectory(at: docs.appendingPathComponent("Downloads"), withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: docs.appendingPathComponent("Player"), withIntermediateDirectories: true)
    }
}
