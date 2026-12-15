import Foundation
@main struct NavigationLab {
    static func check(_ name:String,_ condition:() -> Bool) {
        guard condition() else { print("D5.1C FAIL \(name)"); exit(1) }
        print("PASS \(name)")
    }
    static func song(_ id:String, catalogueID:String? = nil) -> SongItem {
        SongItem(videoId:id,title:"Fixture",artists:[],duration:120,isExplicit:false,catalogID:catalogueID)
    }
    static func main() {
        typealias N = DeezerNavigation
        check("canonical public music links") {
            DeezerSearchKind.allCases.allSatisfy {
                N.shareURL("deezer:\($0.rawValue):3457399831",kind:$0)?.absoluteString ==
                    "https://www.deezer.com/\($0.rawValue)/3457399831"
            }
        }
        check("malformed and mismatched kinds cannot generate links") {
            ["deezer:album:9","deezer:track:09","Deezer:track:9","deezer:track:0","deezer:track:9/evil",
             "deezer:track:9223372036854775808","deezer:track:+9","deezer:track:9?x=1"].allSatisfy {
                N.shareURL($0,kind:.track) == nil
            }
        }
        check("reserved malformed IDs never evaluate legacy fallback") {
            var count = 0
            let result = N.shareURL("deezer:track:09",kind:.track) {
                count += 1; return URL(string:"https://example.invalid")
            }
            return result == nil && count == 0
        }
        check("other provider share behavior stays unchanged") {
            var count = 0
            let result = N.shareURL("retired:album:abc",kind:.album) {
                count += 1; return URL(string:"https://example.invalid")
            }
            return result?.host == "example.invalid" && count == 1
        }
        check("canonical song uses Deezer landing page") {
            N.songShareURL(song("deezer:track:9",catalogueID:"deezer:track:9"))?.absoluteString ==
                "https://www.deezer.com/track/9"
        }
        check("carrier shares canonical catalogue not audio provider") {
            N.songShareURL(song("AAAAAAAAAAA",catalogueID:"deezer:track:9"))?.path == "/track/9"
        }
        check("conflicting or invalid song provenance rejected") {
            N.songShareURL(song("deezer:track:9",catalogueID:"deezer:track:10")) == nil &&
                N.songShareURL(song("bad",catalogueID:"deezer:track:9")) == nil
        }
        check("canonical tap selects only valid provenance; legacy carrier stays blocked") {
            N.canSelectCanonicalSong(song("deezer:track:9",catalogueID:"deezer:track:9")) &&
                !N.canSelectCanonicalSong(song("deezer:track:9")) &&
                !N.canSelectCanonicalSong(song("deezer:track:9",catalogueID:"deezer:track:10")) &&
                !N.canSelectCanonicalSong(song("deezer:track:09",catalogueID:"deezer:track:09")) &&
                !N.canSelectCanonicalSong(song("AAAAAAAAAAA",catalogueID:"deezer:track:9")) &&
                N.blocksSong(song("deezer:track:9")) &&
                N.blocksSong(song("AAAAAAAAAAA",catalogueID:"deezer:track:9")) &&
                N.blocksSong(song("deezer:track:09"))
        }
        check("music item router reserves catalogue identifiers") {
            N.blocksItem(.song(song("deezer:track:9"))) &&
            N.blocksItem(.artist(.init(browseId:"deezer:artist:2",name:"Artist",thumbnailUrl:nil,isSubscribed:false))) &&
            N.blocksItem(.playlist(.init(id:"deezer:playlist:4",title:"List",author:nil,thumbnailUrl:nil,songCount:nil)))
        }
        check("existing music routes unaffected") {
            !N.blocksItem(.song(song("AAAAAAAAAAA"))) &&
            !N.blocksItem(.song(song("retired:track:abc"))) &&
            !N.blocksItem(.playlist(.init(id:"local-list",title:"List",author:nil,thumbnailUrl:nil,songCount:nil)))
        }
        check("main entry classifies canonical ID before legacy local lookup") {
            DeezerPlaybackBoundary.primaryRoute(requestedID:"deezer:track:9",activeID:nil,
                selectedID:nil,selectedCatalogueID:nil) == .catalogueTrack(9) &&
            DeezerPlaybackBoundary.primaryRoute(requestedID:"deezer:track:09",activeID:nil,
                selectedID:nil,selectedCatalogueID:nil) == .unsupported
        }
        check("main entry uses exact active selection provenance") {
            DeezerPlaybackBoundary.primaryRoute(requestedID:"AAAAAAAAAAA",activeID:"AAAAAAAAAAA",
                selectedID:"AAAAAAAAAAA",selectedCatalogueID:"deezer:track:9") == .pendingCarrier(9) &&
            DeezerPlaybackBoundary.primaryRoute(requestedID:"deezer:track:9",activeID:"deezer:track:9",
                selectedID:"deezer:track:9",selectedCatalogueID:"deezer:track:10") == .unsupported
        }
        check("unrelated active or stale queue does not contaminate legacy playback") {
            DeezerPlaybackBoundary.primaryRoute(requestedID:"AAAAAAAAAAA",activeID:"BBBBBBBBBBB",
                selectedID:"AAAAAAAAAAA",selectedCatalogueID:"deezer:track:9") == .other &&
            DeezerPlaybackBoundary.primaryRoute(requestedID:"AAAAAAAAAAA",activeID:"AAAAAAAAAAA",
                selectedID:"BBBBBBBBBBB",selectedCatalogueID:"deezer:track:9") == .other &&
            DeezerPlaybackBoundary.primaryRoute(requestedID:"AAAAAAAAAAA",activeID:"AAAAAAAAAAA",
                selectedID:"AAAAAAAAAAA",selectedCatalogueID:nil) == .other
        }
        check("canonical queue intent rejects stale generation and repeated position") {
            guard let intent = DeezerQueuePlaybackIntent(requestedID:"deezer:track:9",
                activeID:"deezer:track:9",selectedID:"deezer:track:9",selectedCatalogueID:"deezer:track:9",
                generation:7,index:0) else { return false }
            return intent.owns(activeID:"deezer:track:9",selectedID:"deezer:track:9",selectedCatalogueID:"deezer:track:9",
                generation:7,index:0) &&
                !intent.owns(activeID:"deezer:track:9",selectedID:"deezer:track:9",selectedCatalogueID:"deezer:track:9",
                generation:8,index:0) &&
                !intent.owns(activeID:"deezer:track:9",selectedID:"deezer:track:9",selectedCatalogueID:"deezer:track:9",
                generation:7,index:1)
        }
        check("queue intent rejects carrier and missing or conflicting canonical selection") {
            DeezerQueuePlaybackIntent(requestedID:"AAAAAAAAAAA",activeID:"AAAAAAAAAAA",selectedID:"AAAAAAAAAAA",
                selectedCatalogueID:"deezer:track:9",generation:7,index:0) == nil &&
            DeezerQueuePlaybackIntent(requestedID:"deezer:track:9",activeID:"deezer:track:9",selectedID:nil,
                selectedCatalogueID:nil,generation:7,index:0) == nil &&
            DeezerQueuePlaybackIntent(requestedID:"deezer:track:9",activeID:"deezer:track:9",selectedID:"deezer:track:9",
                selectedCatalogueID:"deezer:track:10",generation:7,index:0) == nil
        }
        check("configuration failure holds only canonical selections") {
            let id = "deezer:track:9"
            return DeezerPlaybackConfigurationError.holdsSelection(
                DeezerPlaybackConfigurationError.metadataScopeUnavailable,playbackID:id) &&
                DeezerPlaybackConfigurationError.holdsSelection(
                    DeezerPlaybackConfigurationError.noSourceForSelectedQuality,playbackID:id) &&
                !DeezerPlaybackConfigurationError.holdsSelection(
                    DeezerPlaybackConfigurationError.metadataScopeUnavailable,playbackID:"AAAAAAAAAAA") &&
                !DeezerPlaybackConfigurationError.holdsSelection(
                    DeezerPlaybackConfigurationError.noSourceForSelectedQuality,playbackID:"deezer:track:09") &&
                !DeezerPlaybackConfigurationError.holdsSelection(
                    CancellationError(),playbackID:id) &&
                !DeezerPlaybackConfigurationError.holdsSelection(
                    CatalogError.unsupported,playbackID:id)
        }
        print("D5.1C + main entry + queue intent PASS: 16/16 cases")
    }
}
