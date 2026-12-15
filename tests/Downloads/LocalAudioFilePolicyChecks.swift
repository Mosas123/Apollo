import Foundation

@main
struct LocalAudioFilePolicyChecks {
    static func main() {
        let id = "podcast:https://cdn.example.com/episode.mp3?token=secret"
        let name = LocalAudioFilePolicy.storedFilename(
            title: "My / Episode: One?",
            videoId: id,
            fileExtension: "mp3"
        )
        precondition(!name.contains("/"))
        precondition(!name.contains("?"))
        precondition(name.hasSuffix(".mp3"))
        precondition(LocalAudioFilePolicy.videoId(from: name) == id)

        let canonical = "deezer:track:123456"
        let canonicalName = LocalAudioFilePolicy.storedFilename(
            title: "Never Gonna Give You Up",
            videoId: canonical,
            fileExtension: "m4a"
        )
        precondition(LocalAudioFilePolicy.videoId(from: canonicalName) == canonical)

        // Old downloads used the raw id inside brackets.
        precondition(
            LocalAudioFilePolicy.videoId(from: "Old Song [dQw4w9WgXcQ].m4a") == "dQw4w9WgXcQ"
        )
        precondition(
            LocalAudioFilePolicy.videoId(from: "no id here.m4a") == nil
        )

        let longID = "podcast:rss1:" + String(repeating:"A",count:900)
        let longName = LocalAudioFilePolicy.storedFilename(title:String(repeating:"🎵",count:150),
            videoId:longID,fileExtension:"mp3")
        precondition(longName.utf8.count <= 240)
        precondition(LocalAudioFilePolicy.videoId(from:longName) == nil)
        precondition(LocalAudioFilePolicy.isHashedPodcastFilename(longName))
        precondition(LocalAudioFilePolicy.matchesStoredFilename(longName,videoId:longID))
        precondition(!LocalAudioFilePolicy.matchesStoredFilename(longName,videoId:longID + "B"))
        print("LocalAudioFilePolicyChecks passed")
    }
}
