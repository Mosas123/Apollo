import Foundation

@main
struct PodcastRSSParserChecks {
    static func main() {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <rss version="2.0" xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd"
             xmlns:media="http://search.yahoo.com/mrss/">
          <channel>
            <title>Test Show</title>
            <itunes:author>Show Author</itunes:author>
            <itunes:image href="https://cdn.example.com/show.jpg"/>
            <item>
              <title>Episode One</title>
              <guid>ep-1</guid>
              <itunes:duration>1:02:03</itunes:duration>
              <pubDate>Sat, 28 Nov 2026 10:00:00 +0000</pubDate>
              <enclosure url="https://cdn.example.com/ep1.mp3" type="audio/mpeg"/>
            </item>
            <item>
              <title>Episode Two</title>
              <media:content url="https://cdn.example.com/ep2.m4a" type="audio/mp4"/>
            </item>
            <item>
              <title>Bad scheme</title>
              <enclosure url="file:///etc/passwd" type="audio/mpeg"/>
            </item>
          </channel>
        </rss>
        """
        guard let feed = PodcastRSSFeedLoader.parse(
            data: Data(xml.utf8),
            fallbackTitle: "fallback"
        ) else {
            preconditionFailure("valid RSS must parse")
        }
        precondition(feed.title == "Test Show")
        precondition(feed.author == "Show Author")
        precondition(feed.artworkURL?.absoluteString == "https://cdn.example.com/show.jpg")
        precondition(feed.episodes.count == 2)
        precondition(feed.episodes[0].title == "Episode One")
        precondition(feed.episodes[0].duration == 3723)
        precondition(feed.episodes[0].audioURL.absoluteString == "https://cdn.example.com/ep1.mp3")
        precondition(feed.episodes[1].audioURL.absoluteString == "https://cdn.example.com/ep2.m4a")
        precondition(feed.episodes.allSatisfy { $0.audioURL.scheme == "https" })

        let feedURL = URL(string:"https://cdn.example.com/rss.xml")!
        let showID = PodcastRSSIdentity.showID(feedURL)!
        precondition(PodcastRSSIdentity.feedURL(showID) == feedURL)
        let episodeID = PodcastRSSIdentity.episodeID(feed:feedURL,episode:feed.episodes[0])!
        precondition(PodcastRSSIdentity.episodeFeed(episodeID) == feedURL)
        let changed = PodcastEpisode(title:"Renamed",guid:"ep-1",duration:3723,
            publishedAt:nil,audioURL:URL(string:"https://cdn.example.com/new.mp3")!,mimeType:"audio/mpeg")
        precondition(PodcastRSSIdentity.episodeID(feed:feedURL,episode:changed) == episodeID)
        precondition(PodcastRSSIdentity.match(episodeID,episodes:[changed]) == changed)
        precondition(PodcastRSSIdentity.match(episodeID,episodes:[changed,changed]) == nil)
        precondition(PodcastRSSIdentity.episodeID(feed:feedURL,episode:feed.episodes[1]) != episodeID)
        precondition(PodcastRSSFeedLoader.parse(data: Data("not xml".utf8)) == nil)
        print("PodcastRSSParserChecks passed")
    }
}
