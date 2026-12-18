//
//  ArtworkLoader.swift
//  Apollo
//
// Created by 686udjie on 12/09/2026.
//

import Foundation
import Nuke
import UIKit

/// Shared Nuke access for imperative (non-view) artwork loads. Consolidates
/// the copy-pasted cache-check-then-fetch pairs in NowPlaying,
/// MiniPlayerBarView, DownloadManager and ArtistDetailView.
///
/// Note: `image(for:)` already consults the memory + disk caches before
/// hitting the network, so callers must not pre-check the cache themselves.
enum ArtworkLoader {
    /// Cached image without hitting the network (nil on cache miss).
    static func cachedImage(for url: URL) -> UIImage? {
        ImagePipeline.shared.cache.cachedImage(for: ImageRequest(url: url), caches: .all)?.image
    }

    /// Cached image when present, otherwise fetches (and caches) it.
    static func image(for url: URL) async throws -> UIImage {
        try await ImagePipeline.shared.image(for: url)
    }

    /// Best-effort cache warm, never throws.
    static func warm(_ url: URL) {
        Task { _ = try? await ImagePipeline.shared.image(for: url) }
    }
}

/// App-side artwork helpers. CDN size rewriting lives in ApolloTube's
/// `ArtworkURLs`; this is only what the app adds on top.
enum ArtworkURLs {
    /// i.ytimg fallback artwork for a video id.
    static func fallback(for videoId: String) -> String {
        ApolloTube.ArtworkURLs.fallback(for: videoId)
    }

    /// Only genuine YouTube IDs may be mapped to a YouTube artwork URL.
    /// Native catalogue IDs are not video IDs.
    static func videoFallback(for id: String) -> String? {
        guard id.range(of: "^[A-Za-z0-9_-]{11}$", options: .regularExpression) != nil else { return nil }
        return fallback(for: id)
    }

    /// Rewrites a `w<N>-h<N>` thumbnail URL to the requested square size.
    static func sized(_ url: String?, width: Int, height: Int) -> String? {
        ApolloTube.ArtworkURLs.sized(url, width: width, height: height)
    }

    // MARK: - Size ladder

    /// Smallest ladder rung covering `pixels` (never below the row rung).
    static func rung(for pixels: CGFloat) -> Int {
        ApolloTube.ArtworkURLs.rung(for: pixels)
    }

    // MARK: - CDN upgrade

    /// Convenience: artwork at the player rung.
    static func highRes(_ url: String?) -> String? {
        guard let upgraded = ApolloTube.ArtworkURLs.highRes(url) else { return nil }
        guard let parsed = URL(string: upgraded),
              let host = parsed.host,
              host == "mzstatic.com" || host.hasSuffix(".mzstatic.com") else { return upgraded }
        // iTunes artwork encodes dimensions in the last path component,
        // unlike YouTube Music's w<N>-h<N> URLs. Preserve crop/format suffixes.
        var components = URLComponents(url: parsed, resolvingAgainstBaseURL: false)
        components?.path = parsed.path.replacingOccurrences(
            of: #"(?<=/)\d+x\d+(?=[^/]*\.[^/]+$)"#,
            with: "1200x1200", options: .regularExpression
        )
        return components?.url?.absoluteString ?? upgraded
    }

    /// 1280px variant of a ytimg thumbnail URL.
    static func maxResVariant(_ url: String?) -> String? {
        ApolloTube.ArtworkURLs.maxResVariant(url)
    }

    /// 640px variant. Exists far more often than maxres, beats hqdefault.
    static func sdVariant(_ url: String?) -> String? {
        ApolloTube.ArtworkURLs.sdVariant(url)
    }
}
