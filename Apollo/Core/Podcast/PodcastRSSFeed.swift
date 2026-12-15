import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

struct PodcastEpisode: Hashable, Sendable {
    let title: String
    let guid: String?
    let duration: Int?
    let publishedAt: Date?
    let audioURL: URL
    let mimeType: String?
}

struct PodcastFeedContent: Sendable {
    let title: String
    let author: String?
    let artworkURL: URL?
    let episodes: [PodcastEpisode]
}

/// RSS IDs survive refreshes and signed enclosure changes when a GUID exists.
/// Existing URL-based podcast IDs remain supported by the player.
enum PodcastRSSIdentity {
    private struct EpisodeKey: Codable {
        let feed: URL
        let guid: String?
        let enclosure: URL?
    }

    static func publicURL(_ url: URL) -> Bool {
        guard let p = URLComponents(url:url,resolvingAgainstBaseURL:false),
              let host = p.host, !host.isEmpty, p.user == nil, p.password == nil,
              ["http","https"].contains(p.scheme?.lowercased() ?? "") else { return false }
        return true
    }

    static func showID(_ feed: URL) -> String? {
        guard publicURL(feed), feed.absoluteString.utf8.count <= 2048 else { return nil }
        return "rss-show:" + encode(Data(feed.absoluteString.utf8))
    }

    static func feedURL(_ id: String) -> URL? {
        guard id.hasPrefix("rss-show:"), let data = decode(String(id.dropFirst(9))),
              let raw = String(data:data,encoding:.utf8), let url = URL(string:raw),
              publicURL(url) else { return nil }
        return url
    }

    static func episodeID(feed: URL,episode: PodcastEpisode) -> String? {
        guard publicURL(feed), publicURL(episode.audioURL) else { return nil }
        let guid = episode.guid.flatMap { $0.isEmpty ? nil : $0 }
        let key = EpisodeKey(feed:feed,guid:guid,enclosure:guid == nil ? episode.audioURL : nil)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let data = try? encoder.encode(key), data.count <= 4096 else { return nil }
        return "podcast:rss1:" + encode(data)
    }

    static func match(_ id: String,episodes: [PodcastEpisode]) -> PodcastEpisode? {
        guard let key = key(id) else { return nil }
        let rows = episodes.filter {
            if let guid = key.guid { return $0.guid == guid }
            return $0.audioURL == key.enclosure
        }
        guard rows.count == 1 else { return nil }
        return rows.first
    }

    static func episodeFeed(_ id: String) -> URL? { key(id)?.feed }

    private static func key(_ id: String) -> EpisodeKey? {
        guard id.hasPrefix("podcast:rss1:"), let data = decode(String(id.dropFirst(13))),
              let key = try? JSONDecoder().decode(EpisodeKey.self,from:data), publicURL(key.feed),
              (key.guid != nil) != (key.enclosure != nil),
              key.enclosure.map(publicURL) ?? true else { return nil }
        return key
    }

    private static func encode(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of:"+",with:"-")
            .replacingOccurrences(of:"/",with:"_").replacingOccurrences(of:"=",with:"")
    }

    private static func decode(_ token: String) -> Data? {
        guard !token.isEmpty, token.utf8.count <= 6000 else { return nil }
        var raw = token.replacingOccurrences(of:"-",with:"+").replacingOccurrences(of:"_",with:"/")
        while raw.count % 4 != 0 { raw += "=" }
        return Data(base64Encoded:raw)
    }
}

actor PodcastRSSFeedLoader {
    static let shared = PodcastRSSFeedLoader()

    private struct Entry {
        let content: PodcastFeedContent?
        let at: Date
        let negative: Bool
    }

    private var cache: [String: Entry] = [:]
    private let ttl: TimeInterval = 60 * 60
    private let negativeTTL: TimeInterval = 5 * 60

    func content(for feedURL: URL) async -> PodcastFeedContent? {
        guard PodcastRSSIdentity.publicURL(feedURL) else { return nil }
        let key = feedURL.absoluteString
        if let entry = cache[key] {
            let effective = entry.negative ? negativeTTL : ttl
            if Date().timeIntervalSince(entry.at) < effective {
                return entry.content
            }
        }

        var request = URLRequest(url: feedURL)
        request.timeoutInterval = 8
        request.setValue(
            "Apollo/0.14.0 (Podcast RSS reader; com.cl0udly.Apollo)",
            forHTTPHeaderField: "User-Agent"
        )
        request.setValue("application/rss+xml, application/xml, text/xml", forHTTPHeaderField: "Accept")

        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode) else {
            cache[key] = Entry(content: nil, at: Date(), negative: true)
            return nil
        }

        guard let content = Self.parse(data: data, fallbackTitle: feedURL.host ?? "Podcast") else {
            cache[key] = Entry(content: nil, at: Date(), negative: true)
            return nil
        }
        cache[key] = Entry(content: content, at: Date(), negative: false)
        return content
    }

    /// Pure parser used by the loader and by deterministic tests. No network,
    /// no cache, and only http(s) enclosure/media URLs are accepted.
    nonisolated static func parse(data: Data, fallbackTitle: String = "Podcast") -> PodcastFeedContent? {
        guard data.count <= 8 * 1024 * 1024 else { return nil }
        let parser = PodcastRSSParser()
        let xml = XMLParser(data: data)
        xml.shouldResolveExternalEntities = false
        xml.delegate = parser
        guard xml.parse(), !parser.episodes.isEmpty else { return nil }
        return PodcastFeedContent(
            title: parser.channelTitle ?? fallbackTitle,
            author: parser.channelAuthor,
            artworkURL: parser.channelArtworkURL,
            episodes: parser.episodes
        )
    }
}

private final class PodcastRSSParser: NSObject, XMLParserDelegate {
    private(set) var channelTitle: String?
    private(set) var channelAuthor: String?
    private(set) var channelArtworkURL: URL?
    private(set) var episodes: [PodcastEpisode] = []

    private var currentText = ""
    private var inItem = false
    private var itemTitle: String?
    private var itemGUID: String?
    private var itemDuration: Int?
    private var itemDate: Date?
    private var itemAudioURL: URL?
    private var itemMimeType: String?

    private static let dateFormatters: [DateFormatter] = {
        let formats = [
            "EEE, dd MMM yyyy HH:mm:ss Z",
            "EEE, dd MMM yyyy HH:mm:ss zzz",
            "yyyy-MM-dd'T'HH:mm:ssZ",
            "yyyy-MM-dd HH:mm:ss Z"
        ]
        return formats.map { format in
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = format
            return formatter
        }
    }()

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let name = localName(elementName)
        currentText = ""

        if name == "item" {
            inItem = true
            itemTitle = nil
            itemGUID = nil
            itemDuration = nil
            itemDate = nil
            itemAudioURL = nil
            itemMimeType = nil
            return
        }

        if !inItem, name == "image", let raw = attributeDict["href"],
           let url = URL(string: raw) {
            channelArtworkURL = url
        }

        if inItem, name == "enclosure", let raw = attributeDict["url"],
           let url = URL(string: raw), PodcastRSSIdentity.publicURL(url),
           attributeDict["type"].map({ !$0.lowercased().hasPrefix("video/") }) ?? true {
            itemAudioURL = url
            itemMimeType = attributeDict["type"]
        }

        // Some feeds expose audio only through media:content.
        if inItem, name == "content", itemAudioURL == nil, let raw = attributeDict["url"],
           let url = URL(string: raw), let type = attributeDict["type"],
           type.lowercased().hasPrefix("audio/"), PodcastRSSIdentity.publicURL(url) {
            itemAudioURL = url
            itemMimeType = type
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        currentText += string
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        if let text = String(data: CDATABlock, encoding: .utf8) {
            currentText += text
        }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let name = localName(elementName)
        let text = currentText.trimmingCharacters(in: .whitespacesAndNewlines)

        if inItem {
            switch name {
            case "title": itemTitle = text
            case "guid": itemGUID = text
            case "duration": itemDuration = parseDuration(text)
            case "pubDate": itemDate = parseDate(text)
            case "item":
                if let audioURL = itemAudioURL, episodes.count < 5000 {
                    episodes.append(
                        PodcastEpisode(
                            title: itemTitle ?? "Episode",
                            guid: itemGUID,
                            duration: itemDuration,
                            publishedAt: itemDate,
                            audioURL: audioURL,
                            mimeType: itemMimeType
                        )
                    )
                }
                inItem = false
            default:
                break
            }
        } else {
            switch name {
            case "title" where channelTitle == nil: channelTitle = text
            case "author" where channelAuthor == nil: channelAuthor = text
            case "name" where channelAuthor == nil: channelAuthor = text
            case "url" where channelArtworkURL == nil:
                if let url = URL(string: text) { channelArtworkURL = url }
            default: break
            }
        }

        currentText = ""
    }

    private func localName(_ name: String) -> String {
        name.split(separator: ":").last.map(String.init) ?? name
    }

    private func parseDuration(_ value: String) -> Int? {
        guard !value.isEmpty else { return nil }
        let parts = value.split(separator:":",omittingEmptySubsequences:false)
        let numbers = parts.compactMap { Int($0) }
        guard parts.count == numbers.count, (1...3).contains(numbers.count),
              numbers.allSatisfy({ (0...604800).contains($0) }) else { return nil }
        if numbers.count > 1 && numbers.dropFirst().contains(where:{ $0 >= 60 }) { return nil }
        let seconds = numbers.reduce(0) { $0 * 60 + $1 }
        return seconds <= 604800 ? seconds : nil
    }

    private func parseDate(_ value: String) -> Date? {
        for formatter in Self.dateFormatters {
            if let date = formatter.date(from: value) { return date }
        }
        return nil
    }
}
