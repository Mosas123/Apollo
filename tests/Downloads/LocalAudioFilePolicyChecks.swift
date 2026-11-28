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

        let spotify = "spotify:track:4uLU6hMCjMI75M1A2tKUQC"
        let spotifyName = LocalAudioFilePolicy.storedFilename(
            title: "Never Gonna Give You Up",
            videoId: spotify,
            fileExtension: "m4a"
        )
        precondition(LocalAudioFilePolicy.videoId(from: spotifyName) == spotify)

        // Old downloads used the raw id inside brackets.
        precondition(
            LocalAudioFilePolicy.videoId(from: "Old Song [dQw4w9WgXcQ].m4a") == "dQw4w9WgXcQ"
        )
        precondition(
            LocalAudioFilePolicy.videoId(from: "no id here.m4a") == nil
        )

        print("LocalAudioFilePolicyChecks passed")
    }
}
