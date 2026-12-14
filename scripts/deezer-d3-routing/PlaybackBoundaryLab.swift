import Foundation

@main struct PlaybackBoundaryLab {
    static func check(_ name: String, _ body: () -> Bool) {
        guard body() else { print("D3.4A FAIL \(name)"); exit(1) }
        print("PASS \(name)")
    }
    static func main() {
        typealias B = DeezerPlaybackBoundary
        check("canonical selected track requires resolution") {
            B.route(playbackID:"deezer:track:9") == .catalogueTrack(9) &&
            B.route(playbackID:"deezer:track:9",catalogueID:"deezer:track:9") == .catalogueTrack(9)
        }
        check("all Deezer music and nonmusic browse IDs stay out of playback") {
            ["album","artist","playlist","podcast","episode","audiobook","chapter"].allSatisfy {
                B.route(playbackID:"deezer:\($0):9") == .unsupported &&
                B.blocksLegacyPlayback(playbackID:"deezer:\($0):9")
            }
        }
        check("malformed namespace remains reserved") {
            ["deezer","deezer:","deezer:track","Deezer:track:9"," deezer:track:9 ","deezer:track:09",
             "deezer:track:0","deezer:track:-1","deezer:track:+1","deezer:track:９","deezer:track:9223372036854775808",
             "deezer:track:9:extra"].allSatisfy {
                B.route(playbackID:$0) == .unsupported && B.blocksLegacyPlayback(playbackID:$0)
            }
        }
        check("64-bit positive identity preserved") {
            B.trackID("deezer:track:9223372036854775807") == Int64.max &&
            B.trackID("deezer:track:3457399831") == 3457399831
        }
        check("catalogue identity conflicts fail closed") {
            ["deezer:track:10","spotify:track:abc","deezer:album:9",""].allSatisfy {
                B.route(playbackID:"deezer:track:9",catalogueID:$0) == .unsupported
            }
        }
        check("apparent resolved carrier cannot bypass disabled catalogue") {
            ["AAAAAAAAAAA","qobuz:9","addon:opaque","jiosaavn:track"].allSatisfy {
                B.route(playbackID:$0,catalogueID:"deezer:track:9") == .pendingCarrier(9) &&
                B.blocksLegacyPlayback(playbackID:$0,catalogueID:"deezer:track:9")
            }
        }
        check("malformed catalogue provenance remains blocked") {
            B.route(playbackID:"AAAAAAAAAAA",catalogueID:"deezer:album:9") == .unsupported &&
            B.route(playbackID:"not-a-carrier",catalogueID:"deezer:track:9") == .unsupported
        }
        check("existing Spotify and direct audio routes unchanged") {
            ["spotify:track:abc","AAAAAAAAAAA","qobuz:9","addon:opaque","audius:9","jiosaavn:track",
             "pencari:9","podcast:episode","unknown:9",""].allSatisfy {
                B.route(playbackID:$0) == .other && !B.blocksLegacyPlayback(playbackID:$0)
            }
        }
        check("resolved Spotify provenance and unrelated identifiers unchanged") {
            !B.blocksLegacyPlayback(playbackID:"AAAAAAAAAAA",catalogueID:"spotify:track:abc") &&
            !B.blocksLegacyPlayback(playbackID:"notdeezer:track:9") &&
            !B.blocksLegacyPlayback(playbackID:"deezerish:track:9")
        }
        check("classification never strips a Deezer ID into a carrier") {
            CatalogueCarrierID(playbackID:"deezer:track:9") == nil &&
            B.blocksLegacyPlayback(playbackID:"deezer:track:9",catalogueID:nil)
        }
        print("D3.4A PASS: 10/10 cases")
    }
}
