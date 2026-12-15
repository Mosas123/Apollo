import Foundation

@main struct CarrierHandoffLab {
    static func check(_ name: String, _ value: Bool) {
        guard value else { print("FAIL \(name)"); exit(1) }
        print("PASS \(name)")
    }

    static func song(_ id: String, title: String = "GANG GANG", artist: String = "JACKBOYS",
                     type: String? = "MUSIC_VIDEO_TYPE_ATV", duration: Int = 240) -> SongItem {
        SongItem(videoId:id,title:title,artists:[YTArtist(name:artist,id:nil)],
            album:"JACKBOYS",duration:duration,isExplicit:true,musicVideoType:type,
            catalogID:id.hasPrefix("deezer:") ? id : nil,isrc:"USSM12503074")
    }

    static func result(_ id: String, mime: String = "audio/webm", type: String? = "MUSIC_VIDEO_TYPE_ATV") -> PlaybackResult {
        PlaybackResult(streamUrl:"https://example.invalid/audio?fixture=1",itag:251,
            mimeType:mime,bitrate:160000,audioQuality:"high",videoId:id,title:"GANG GANG",
            author:"JACKBOYS",duration:240,expiresInSeconds:3600,clientName:"fixture",
            musicVideoType:type,hasVideoContent:false,muxedStreamUrl:nil,loudnessDb:nil)
    }

    static func main() {
        let selected = song("deezer:track:9")
        let a = song("AAAAAAAAAAA"), b = song("BBBBBBBBBBB",type:nil)
        let wrong = song("CCCCCCCCCCC",artist:"Other artist")
        let video = song("DDDDDDDDDDD",type:"MUSIC_VIDEO_TYPE_OMV")
        var mismatch = a; mismatch.isrc = "USSM12503075"
        check("same recording, multiple alternatives in provider order",
            DeezerCarrierHandoff.candidates(for:selected,rows:[b,wrong,video,a,a]).map(\.videoId) == [a.videoId,b.videoId])
        check("wrong artist, recording and video are rejected",
            !DeezerCarrierHandoff.matches(selected,wrong) &&
            !DeezerCarrierHandoff.matches(selected,mismatch) &&
            !DeezerCarrierHandoff.matches(selected,video))
        let collaboration = song("deezer:track:10",title:"Dracula (with JENNIE)",artist:"Tame Impala")
        let feature = song("EEEEEEEEEEE",title:"Dracula (feat. JENNIE)",artist:"Tame Impala")
        let solo = song("FFFFFFFFFFF",title:"Dracula",artist:"Tame Impala")
        let otherGuest = song("GGGGGGGGGGG",title:"Dracula (feat. Other)",artist:"Tame Impala")
        let live = song("HHHHHHHHHHH",title:"Dracula (Live) (feat. JENNIE)",artist:"Tame Impala")
        check("collaboration query preserves the full credit before simplified fallback",
              DeezerCarrierHandoff.searchQueries(for:collaboration) == ["Tame Impala Dracula (with JENNIE)", "Tame Impala Dracula"])
        check("same featured credit accepted, solo, other guest and live rejected",
              DeezerCarrierHandoff.matches(collaboration,feature) &&
              !DeezerCarrierHandoff.matches(collaboration,solo) &&
              !DeezerCarrierHandoff.matches(collaboration,otherGuest) &&
              !DeezerCarrierHandoff.matches(collaboration,live))
        let original = result(a.videoId)
        let bound = DeezerCarrierHandoff.bindYouTube(original,carrier:a,selected:selected)
        check("original audio URL and canonical queue ID preserved",
            bound?.videoId == selected.videoId && bound?.streamUrl == original.streamUrl &&
            bound?.mimeType == original.mimeType && bound?.muxedStreamUrl == nil)
        check("wrong provider ID and video MIME rejected",
            DeezerCarrierHandoff.bindYouTube(result(b.videoId),carrier:a,selected:selected) == nil &&
            DeezerCarrierHandoff.bindYouTube(result(a.videoId,mime:"video/mp4"),carrier:a,selected:selected) == nil &&
            DeezerCarrierHandoff.bindYouTube(result(a.videoId,type:"MUSIC_VIDEO_TYPE_OMV"),carrier:a,selected:selected) == nil)
        check("downloaded and streaming formats share audio identity",
            ["audio/webm","audio/ogg","audio/flac","audio/mp4"].allSatisfy {
                DeezerCarrierHandoff.audioURL(result(a.videoId,mime:$0)) != nil
            })
    }
}
