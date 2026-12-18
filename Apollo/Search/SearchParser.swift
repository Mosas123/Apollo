//
//  SearchParser.swift
//  Apollo
//
//  Created by 686udjie on 03/07/2026.
//

import Foundation

struct SearchSection: Identifiable {
    // The parser merges sections by title; keep that identity stable when
    // sorted or library sections are rebuilt during a scroll update.
    var id: String { title }
    var title: String
    var items: [YTItem]
}

enum SearchParser {

    static func parseSearchResults(from json: [String: Any]) -> [SearchSection] {
        guard let contents = json["contents"] as? [String: Any] else { return [] }

        let sectionList: [[String: Any]]?

        if let tabbed = contents["tabbedSearchResultsRenderer"] as? [String: Any],
           let tabs = tabbed["tabs"] as? [[String: Any]],
           let firstTab = tabs.first,
           let tabRenderer = firstTab["tabRenderer"] as? [String: Any],
           let content = tabRenderer["content"] as? [String: Any],
           let slr = content["sectionListRenderer"] as? [String: Any] {

            sectionList = slr["contents"] as? [[String: Any]]

        } else if let slr = contents["sectionListRenderer"] as? [String: Any] {
            sectionList = slr["contents"] as? [[String: Any]]
        } else {
            sectionList = nil
        }

        guard let list = sectionList else { return [] }

        var allSections: [SearchSection] = []

        for sectionDict in list {

            // MARK: Top result
            if let cardShelf = sectionDict["musicCardShelfRenderer"] as? [String: Any] {

                let basicHeader = (cardShelf["header"] as? [String: Any])?["musicCardShelfHeaderBasicRenderer"] as? [String: Any]
                let title = runsText(basicHeader?["title"]) ?? "Top result"

                var items: [YTItem] = []

                if let top = parseTopResult(from: cardShelf) {
                    items.append(top)
                }

                if let cardContents = cardShelf["contents"] as? [[String: Any]] {
                    for itemDict in cardContents {
                        if let renderer = itemDict["musicResponsiveListItemRenderer"] as? [String: Any],
                           let item = YTItem.fromResponsiveListItem(renderer),
                           items.first?.id != item.id {
                            items.append(item)
                        }
                    }
                }

                if !items.isEmpty {
                    allSections.append(SearchSection(title: title, items: items))
                }
            }

            // MARK: Shelf
            if let shelf = sectionDict["musicShelfRenderer"] as? [String: Any] {

                let items: [YTItem] = (shelf["contents"] as? [[String: Any]] ?? []).compactMap { dict in
                    guard let renderer = dict["musicResponsiveListItemRenderer"] as? [String: Any] else {
                        return nil
                    }
                    return YTItem.fromResponsiveListItem(renderer)
                }

                guard !items.isEmpty else { continue }

                if let title = runsText(shelf["title"]),
                   title != "Songs", title != "Videos" {
                    allSections.append(SearchSection(title: title, items: items))
                } else {
                    // InnerTube sometimes mixes OMV/UGC video rows into
                    // shelves labeled Songs. Honor each row's watch endpoint
                    // type instead of presenting a music video as album audio.
                    allSections.append(contentsOf: groupItemsByType(items))
                }
            }

            // MARK: Fallback section
            if let itemSection = sectionDict["itemSectionRenderer"] as? [String: Any] {

                let items: [YTItem] = (itemSection["contents"] as? [[String: Any]] ?? []).compactMap { dict in
                    guard let renderer = dict["musicResponsiveListItemRenderer"] as? [String: Any] else {
                        return nil
                    }
                    return YTItem.fromResponsiveListItem(renderer)
                }

                if !items.isEmpty {
                    allSections.append(contentsOf: groupItemsByType(items))
                }
            }
        }

        let sectionOrder = [
            "Top result",
            "Songs",
            "Albums",
            "Artists",
            "Videos",
            "Playlists",
            "Podcasts",
            "Episodes",
            "Profiles"
        ]

        let grouped = Dictionary(grouping: allSections, by: { $0.title })

        let merged = grouped.map { key, value in
            SearchSection(title: key, items: value.flatMap { $0.items })
        }
        .sorted {
            (sectionOrder.firstIndex(of: $0.title) ?? 999) <
            (sectionOrder.firstIndex(of: $1.title) ?? 999)
        }
        return merged
    }

    /// Catalogue-only traversal. Keep UI search unchanged; a filtered response
    /// may contain a different selected tab or a continuation payload.
    static func catalogueSearchPage(from json: [String: Any]) -> (sections: [SearchSection], continuation: String?) {
        var shelves: [[String: Any]] = []
        if let continuation = json["continuationContents"] as? [String: Any],
           let shelf = continuation["musicShelfContinuation"] as? [String: Any] {
            shelves = [["musicShelfRenderer": shelf]]
        } else if let actions = json["onResponseReceivedActions"] as? [[String: Any]] {
            for action in actions {
                if let append = action["appendContinuationItemsAction"] as? [String: Any],
                   let items = append["continuationItems"] as? [[String: Any]] {
                    shelves.append(["musicShelfRenderer": ["contents": items]])
                }
            }
        }
        if shelves.isEmpty, let contents = json["contents"] as? [String: Any] {
            if let direct = contents["sectionListRenderer"] as? [String: Any] {
                shelves = direct["contents"] as? [[String: Any]] ?? []
            } else if let tabbed = contents["tabbedSearchResultsRenderer"] as? [String: Any],
                      let tabs = tabbed["tabs"] as? [[String: Any]] {
                let renderers = tabs.compactMap { $0["tabRenderer"] as? [String: Any] }
                let tab = renderers.first { $0["selected"] as? Bool == true && $0["content"] != nil }
                    ?? renderers.first { $0["content"] != nil }
                let content = tab?["content"] as? [String: Any]
                let list = content?["sectionListRenderer"] as? [String: Any]
                shelves = list?["contents"] as? [[String: Any]] ?? []
            }
        }
        var token: String?
        for entry in shelves {
            guard let shelf = entry["musicShelfRenderer"] as? [String: Any] else { continue }
            if let continuations = shelf["continuations"] as? [[String: Any]],
               let next = continuations.first?["nextContinuationData"] as? [String: Any],
               let value = next["continuation"] as? String, !value.isEmpty {
                token = value
                break
            }
            let items = (shelf["contents"] as? [[String: Any]]) ?? (shelf["items"] as? [[String: Any]]) ?? []
            for item in items {
                guard let renderer = item["continuationItemRenderer"] as? [String: Any],
                      let endpoint = renderer["continuationEndpoint"] as? [String: Any] else { continue }
                let direct = endpoint["continuationCommand"] as? [String: Any]
                let executor = endpoint["commandExecutorCommand"] as? [String: Any]
                let commands = executor?["commands"] as? [[String: Any]] ?? []
                let nested = commands.compactMap { $0["continuationCommand"] as? [String: Any] }
                    .first { $0["request"] as? String == "CONTINUATION_REQUEST_TYPE_SEARCH" || $0["request"] as? String == "CONTINUATION_REQUEST_TYPE_BROWSE" }
                if let value = (direct ?? nested)?["token"] as? String, !value.isEmpty {
                    token = value
                    break
                }
            }
            if token != nil { break }
        }
        // Legacy continuation payloads sometimes call the row array "items".
        let normalized = shelves.map { entry -> [String: Any] in
            guard var shelf = entry["musicShelfRenderer"] as? [String: Any],
                  shelf["contents"] == nil, let items = shelf["items"] else { return entry }
            shelf["contents"] = items
            return ["musicShelfRenderer": shelf]
        }
        let sections = parseSearchResults(from: ["contents": ["sectionListRenderer": ["contents": normalized]]])
        return (sections, token)
    }

    /// Diagnostic-only traversal of the same search shelf shapes used above.
    /// Counts raw byline ambiguity; does not establish track credit coverage.
    static func creditAuditSummary(from json: [String: Any]) -> String {
        guard let contents = json["contents"] as? [String: Any] else { return "rows:0" }
        let direct = contents["sectionListRenderer"] as? [String: Any]
        let tabbed = contents["tabbedSearchResultsRenderer"] as? [String: Any]
        let tabs = tabbed?["tabs"] as? [[String: Any]]
        let tab = tabs?.first?["tabRenderer"] as? [String: Any]
        let content = tab?["content"] as? [String: Any]
        let sectionList = (content?["sectionListRenderer"] as? [String: Any]) ?? direct
        let sections = sectionList?["contents"] as? [[String: Any]] ?? []
        var counts: [String: Int] = [:]
        var rows = 0
        // Bound additional diagnostic work; do not alter the normal search.
        for section in sections.prefix(32) {
            for key in ["musicCardShelfRenderer", "musicShelfRenderer", "itemSectionRenderer"] {
                guard let shelf = section[key] as? [String: Any],
                      let items = shelf["contents"] as? [[String: Any]] else { continue }
                for item in items.prefix(128) {
                    guard rows < 128,
                          let renderer = item["musicResponsiveListItemRenderer"] as? [String: Any],
                          let columns = renderer["flexColumns"] as? [[String: Any]], columns.count > 1,
                          let column = columns[1]["musicResponsiveListItemFlexColumnRenderer"] as? [String: Any],
                          let text = column["text"] as? [String: Any],
                          let runs = text["runs"] as? [[String: Any]] else { continue }
                    rows += 1
                    if runs.count > 64 {
                        counts["oversizedByline", default: 0] += 1
                        continue
                    }
                    for flag in ArtistCredits.audit(runs: runs).flags {
                        counts[flag, default: 0] += 1
                    }
                }
            }
        }
        let flags = counts.keys.sorted().map { "\($0):\(counts[$0, default: 0])" }
        return (["rows:\(rows)"] + flags).joined(separator: ",")
    }

    // MARK: - Private

    private static func groupItemsByType(_ items: [YTItem]) -> [SearchSection] {
        var groups: [String: [YTItem]] = [:]

        for item in items {
            let key: String

            switch item {
            case .song(let s): key = s.isMusicVideo ? "Videos" : "Songs"
            case .album: key = "Albums"
            case .artist: key = "Artists"
            case .playlist: key = "Playlists"
            case .podcast: key = "Podcasts"
            case .episode: key = "Episodes"
            }

            groups[key, default: []].append(item)
        }

        return ["Songs", "Albums", "Artists", "Videos", "Playlists", "Podcasts", "Episodes"].compactMap { name in
            guard let items = groups[name], !items.isEmpty else { return nil }
            return SearchSection(title: name, items: items)
        }
    }

    private static func parseTopResult(from cardShelf: [String: Any]) -> YTItem? {

        // ✅ FIX: no ?? operator (avoids tuple parsing crash)
        var nav: [String: Any]?

        if let onTap = cardShelf["onTap"] as? [String: Any] {
            nav = onTap
        } else if let navigationEndpoint = cardShelf["navigationEndpoint"] as? [String: Any] {
            nav = navigationEndpoint
        }

        let title = runsText(cardShelf["title"]) ?? "Unknown"
        let thumbnailUrl = InnerTubeJSON.musicThumbnailURL(cardShelf)

        if let watch = nav?["watchEndpoint"] as? [String: Any],
           let videoId = watch["videoId"] as? String {
            let configs = watch["watchEndpointMusicSupportedConfigs"] as? [String: Any]
            let musicConfig = configs?["watchEndpointMusicConfig"] as? [String: Any]
            let type = musicConfig?["musicVideoType"] as? String
#if PM01_CAPTURE
            if let trace = PM01Capture.current {
                let raw = PM01Capture.Metadata(id: PM01Capture.publicID(videoId, provider: .youtube),
                    title: title, creditForm: "rawTopSubtitle", media: type,
                    subtitleRuns: ((cardShelf["subtitle"] as? [String: Any])?["runs"] as? [[String: Any]])?
                        .prefix(17).compactMap { $0["text"] as? String })
                PM01Capture.emit(trace, .raw, .returned, rows: [.init(0, raw)])
            }
#endif
            let metadata = topRecordingMetadata(cardShelf)
            return .song(SongItem(
                videoId: videoId,
                title: title,
                artists: metadata.artists,
                album: nil,
                duration: metadata.duration,
                thumbnailUrl: thumbnailUrl,
                isExplicit: false,
                playlistId: watch["playlistId"] as? String,
                isVideo: MusicRecordingSelectionPolicy.isVideoRecording(type) ? true : nil,
                musicVideoType: type
            ))
        }

        guard let browse = nav?["browseEndpoint"] as? [String: Any],
              let browseId = browse["browseId"] as? String else { return nil }

        let supportedConfigs = browse["browseEndpointContextSupportedConfigs"] as? [String: Any]
        let musicConfig = supportedConfigs?["browseEndpointContextMusicConfig"] as? [String: Any]
        let pageType = musicConfig?["pageType"] as? String

        switch pageType {
        case "MUSIC_PAGE_TYPE_ALBUM", "MUSIC_PAGE_TYPE_AUDIOBOOK":
            return .album(AlbumItem(
                browseId: browseId,
                title: title,
                artists: [],
                year: nil,
                thumbnailUrl: thumbnailUrl,
                playlistId: nil,
                isExplicit: false
            ))

        case "MUSIC_PAGE_TYPE_ARTIST", "MUSIC_PAGE_TYPE_USER_CHANNEL":
            return .artist(ArtistItem(
                browseId: browseId,
                name: title,
                thumbnailUrl: thumbnailUrl,
                isSubscribed: false
            ))

        case "MUSIC_PAGE_TYPE_PLAYLIST":
            return .playlist(PlaylistItem(
                id: browseId.replacingOccurrences(of: "VL", with: ""),
                title: title,
                author: nil,
                thumbnailUrl: thumbnailUrl,
                songCount: nil
            ))

        case "MUSIC_PAGE_TYPE_PODCAST_SHOW_DETAIL_PAGE":
            return .podcast(PodcastItem(
                browseId: browseId,
                title: title,
                author: nil,
                thumbnailUrl: thumbnailUrl
            ))

        default:
            if browseId.hasPrefix("VL") {
                return .playlist(PlaylistItem(
                    id: browseId.replacingOccurrences(of: "VL", with: ""),
                    title: title,
                    author: nil,
                    thumbnailUrl: thumbnailUrl,
                    songCount: nil
                ))
            } else if browseId.hasPrefix("UC") || browseId.hasPrefix("MPCH") {
                return .artist(ArtistItem(
                    browseId: browseId,
                    name: title,
                    thumbnailUrl: thumbnailUrl,
                    isSubscribed: false
                ))
            } else if browseId.hasPrefix("MPREb_") {
                return .album(AlbumItem(
                    browseId: browseId,
                    title: title,
                    artists: [],
                    year: nil,
                    thumbnailUrl: thumbnailUrl,
                    playlistId: nil,
                    isExplicit: false
                ))
            }

            return nil
        }
    }

    // The same recording byline parser as a normal song shelf. A top card
    // is a carrier candidate, not an exception with unknown performer/time.
    private static func topRecordingMetadata(_ cardShelf: [String: Any]) -> (artists: [YTArtist], duration: Int) {
        let runs = (cardShelf["subtitle"] as? [String: Any])?["runs"] as? [[String: Any]] ?? []
        return (cataloguePerformerCredits(runs).map { YTArtist(name: $0.name, id: $0.browseId) },
                DurationFormat.parseRendererDuration(cardShelf))
    }

    private static func runsText(_ value: Any?) -> String? {
        guard let dict = value as? [String: Any],
              let runs = dict["runs"] as? [[String: Any]],
              let first = runs.first else { return nil }

        return first["text"] as? String
    }
}
