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

    static func result(_ id: String, mime: String = "audio/webm", type: String? = "MUSIC_VIDEO_TYPE_ATV",
                       hasVideo: Bool = false, duration: Int = 240) -> PlaybackResult {
        PlaybackResult(streamUrl:"https://example.invalid/audio?fixture=1",itag:251,
            mimeType:mime,bitrate:160000,audioQuality:"high",videoId:id,title:"GANG GANG",
            author:"JACKBOYS",duration:duration,expiresInSeconds:3600,clientName:"fixture",
            musicVideoType:type,hasVideoContent:hasVideo,muxedStreamUrl:nil,loudnessDb:nil)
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
              DeezerCarrierHandoff.searchQueries(for:collaboration) == ["Tame Impala Dracula (with JENNIE)", "Tame Impala Dracula JENNIE", "Tame Impala Dracula"])
        check("same featured credit accepted, solo, other guest and live rejected",
              DeezerCarrierHandoff.matches(collaboration,feature) &&
              !DeezerCarrierHandoff.matches(collaboration,solo) &&
              !DeezerCarrierHandoff.matches(collaboration,otherGuest) &&
              !DeezerCarrierHandoff.matches(collaboration,live))
        // Real public title representation (official Columbia art-track);
        // only the credited metadata shape is reproduced, not network audio.
        var canonical = collaboration
        canonical.isrc = nil
        canonical.album = "Dracula (with JENNIE)"
        canonical.duration = 209
        var credited = song("IIIIIIIIIII",title:"Dracula",artist:"Tame Impala",duration:209)
        credited.artists.append(YTArtist(name:"JENNIE",id:nil))
        credited.album = "Dracula"
        credited.isrc = nil
        var uncredited = credited
        uncredited.artists = [YTArtist(name:"Tame Impala",id:nil)]
        var guestMismatch = credited
        guestMismatch.artists = [YTArtist(name:"Tame Impala",id:nil),YTArtist(name:"Other",id:nil)]
        var otherRelease = credited; otherRelease.album = "Unrelated compilation"
        var wrongDuration = credited; wrongDuration.duration = 280
        var wrongVersion = credited; wrongVersion.title = "Dracula (Live)"
        var noTiming = credited; noTiming.duration = 0
        var joined = credited; joined.artists = [YTArtist(name:"Tame Impala & JENNIE",id:nil)]
        var unexpectedGuest = credited; unexpectedGuest.title = "Dracula (feat. Other)"
        var promotional = credited; promotional.title = "Dracula (feat. JENNIE) (Official Audio)"
        var wrongPromotional = credited; wrongPromotional.title = "Dracula (feat. Other) (Official Audio)"
        var selectedSolo = canonical; selectedSolo.title = "Dracula"; selectedSolo.album = "Dracula"
        check("legacy single-credit predicate reproduces the observed false negative",
              !TextMatch.verifiedAudioSource(wantedTitle:canonical.title,wantedArtist:"Tame Impala",
                wantedAlbum:canonical.album,wantedDuration:canonical.duration,
                candidateTitle:credited.title,candidateArtist:"Tame Impala",
                candidateAlbum:credited.album,candidateDuration:credited.duration))
        check("official title represented by structured guest credits and exact self-titled release alias",
              DeezerCarrierHandoff.matches(canonical,credited) && DeezerCarrierHandoff.matches(canonical,joined) &&
              DeezerCarrierHandoff.matches(canonical,promotional))
        check("reject wrong guest, solo, duration, version and unknown timing",
              [uncredited,guestMismatch,wrongDuration,wrongVersion,noTiming,unexpectedGuest,wrongPromotional].allSatisfy {
                  !DeezerCarrierHandoff.matches(canonical,$0)
              } && !DeezerCarrierHandoff.matches(selectedSolo,credited))
        check("same recording may appear on another release; album alone is not proof",
              DeezerCarrierHandoff.matches(canonical,otherRelease) &&
              !DeezerCarrierHandoff.matches(canonical,noTiming))
        check("diagnostic differentiates rejection stages",
              DeezerCarrierHandoff.rejection(canonical,uncredited) == "performer" &&
              DeezerCarrierHandoff.rejection(canonical,otherRelease) == nil &&
              DeezerCarrierHandoff.rejection(canonical,wrongDuration) == "duration" &&
              DeezerCarrierHandoff.rejection(canonical,wrongVersion) == "version")
        var sameTitleWrongGuest = feature
        sameTitleWrongGuest.title = "Dracula (feat. Other)"
        var requestedFeat = collaboration; requestedFeat.title = "Dracula (feat. JENNIE)"
        check("different featured guests without with marker rejected",
              !DeezerCarrierHandoff.matches(requestedFeat,sameTitleWrongGuest))
        func jio(_ artist: String, title: String = "Dracula", duration: Int = 209) -> MusicCatalogTrack {
            MusicCatalogTrack(id:.init(source:.jiosaavn,rawValue:"fixture"),title:title,artist:artist,
                 durationSeconds:duration,artworkURL:nil,permalinkURL:nil,isStreamable:true)
        }
        check("Jio combined credits exact; solo and different guest rejected",
              DeezerCarrierHandoff.jioRejection(canonical,jio("Tame Impala, JENNIE")) == nil &&
              DeezerCarrierHandoff.jioRejection(canonical,jio("Tame Impala")) == "performer" &&
              DeezerCarrierHandoff.jioRejection(canonical,jio("Tame Impala, Other")) == "performer")
        check("atomic band not split into false solo credit",
              TextMatch.catalogueAudioRejection(wantedTitle:"Track",wantedArtists:["Earth, Wind & Fire"],
                  wantedAlbum:nil,wantedDuration:200,candidateTitle:"Track",
                  candidateArtists:["Earth"],candidateAlbum:nil,candidateDuration:200) == .performer)
        check("original mix does not silently become a different remix",
              TextMatch.catalogueAudioRejection(wantedTitle:"Sanctum of the Stars (Original Mix)",wantedArtists:["Global Influence"],
                  wantedAlbum:nil,wantedDuration:400,candidateTitle:"Sanctum of the Stars (UCast Remix)",
                  candidateArtists:["Global Influence"],candidateAlbum:nil,candidateDuration:400) == .version)
        let artists = ["Justice", "The Band & Friends", "Guest"]
        check("atomic ampersand credit preserved in joined collaboration",
            TextMatch.catalogueAudioRejection(wantedTitle:"Flower In A Hurricane",wantedArtists:artists,
                wantedAlbum:nil,wantedDuration:221,candidateTitle:"Flower In A Hurricane",
                candidateArtists:["Justice, The Band & Friends & Guest"],candidateAlbum:nil,candidateDuration:221) == nil)
        check("structured collaboration query retains every atomic artist",
            TextMatch.catalogueCollaborationQuery(title:"Flower In A Hurricane",artists:artists) ==
                "Justice Flower In A Hurricane The Band & Friends Guest")
        let witness = CatalogueRecordingWitness(recordingID:UUID(),selectedTitle:"Flower In A Hurricane",
            selectedArtists:artists,selectedDuration:221,selectedISRC:"USAT22606566",
            recordingTitle:"Flower In A Hurricane",recordingArtists:artists,recordingDurationMS:221000,
            rawISRCs:["USAT22606566","USAT22606646"],youtubeIDs:["vUw0fWWWP1Y"],exactDeezerRelation:true)
        check("unique recording witness permits exact raw alias but not score or wrong duration",
            witness?.permitsAlias(title:"Flower In A Hurricane",artists:artists,duration:221,
                requested:"USAT22606566",candidate:"USAT22606646",candidateDuration:221) == true &&
            witness?.permitsAlias(title:"Flower In A Hurricane",artists:artists,duration:221,
                requested:"USAT22606566",candidate:"FR6P12602660",candidateDuration:225) == false &&
            witness?.permitsAlias(title:"Flower In A Hurricane",artists:artists,duration:221,
                requested:"USAT22606566",candidate:"USAT22606646",candidateDuration:225) == false)
        check("relationship ID accepts only exact music URL",
            CatalogueRecordingWitness.youtubeMusicID("https://music.youtube.com/watch?v=vUw0fWWWP1Y") == "vUw0fWWWP1Y" &&
            CatalogueRecordingWitness.youtubeMusicID("https://example.invalid/watch?v=vUw0fWWWP1Y") == nil)
        // Recording-specific fixture derived from public MusicBrainz rows.
        // No live provider stream is requested; score vs album must stay distinct.
        let justiceArtists = ["Justice","Tame Impala","King Gizzard & The Lizard Wizard","SZA"]
        var flower = song("deezer:track:4343840832",title:"Flower In A Hurricane",artist:"Justice",duration:221)
        flower.artists = justiceArtists.map { YTArtist(name:$0,id:nil) }
        flower.isrc = "USAT22606566"
        flower.album = "Flower In A Hurricane"
        var full = song("vUw0fWWWP1Y",title:"Flower In A Hurricane (feat. Tame Impala, King Gizzard & The Lizard Wizard & SZA)",artist:"Justice",duration:221)
        full.isrc = nil
        full.album = nil
        var sparse = full
        sparse.title = flower.title
        sparse.isrc = flower.isrc
        var missing = sparse; missing.isrc = nil
        var wrongGuest = full; wrongGuest.title = "Flower In A Hurricane (feat. Other)"
        var scoreVersion = full; scoreVersion.videoId = "JWxoRY7AFSw"; scoreVersion.isrc = "FR6P12602660"; scoreVersion.duration = 225
        var cover = sparse; cover.artists = [YTArtist(name:"Other",id:nil)]
        var liveFlower = sparse; liveFlower.title += " (Live)"
        var delayed = sparse; delayed.duration = 225
        check("Flower real-shaped full collaboration accepted and no-code missing credits rejected",
            DeezerCarrierHandoff.matches(flower,full) && !DeezerCarrierHandoff.matches(flower,missing))
        check("Flower verified code recovers omitted guests but never wrong guest, score, cover, live or duration",
            DeezerCarrierHandoff.matches(flower,sparse) &&
            [wrongGuest,scoreVersion,cover,liveFlower,delayed].allSatisfy { !DeezerCarrierHandoff.matches(flower,$0) })
        let fullScore = TextMatch.cataloguePlaybackScore(wantedTitle:flower.title,wantedArtists:justiceArtists,wantedAlbum:flower.album,
            candidateTitle:full.title,candidateArtists:full.artists.map(\.name),candidateAlbum:nil)
        let sparseScore = TextMatch.cataloguePlaybackScore(wantedTitle:flower.title,wantedArtists:justiceArtists,wantedAlbum:flower.album,
            candidateTitle:sparse.title,candidateArtists:sparse.artists.map(\.name),candidateAlbum:nil)
        check("50/40/10 score rewards complete atomic credit evidence",
            fullScore.title == 100 && fullScore.artists == 100 && fullScore.total == 90 &&
            sparseScore.artists == 25 && sparseScore.total == 60)
        let flowerWitness = CatalogueRecordingWitness(recordingID:UUID(uuidString:"05d6442f-6b0f-4df6-9a42-7805f6e7bc8c")!,
            selectedTitle:flower.title,selectedArtists:justiceArtists,selectedDuration:221,selectedISRC:"USAT22606566",
            recordingTitle:flower.title,recordingArtists:justiceArtists,recordingDurationMS:221000,
            rawISRCs:["USAT22606566","USAT22606646"],youtubeIDs:["vUw0fWWWP1Y"],exactDeezerRelation:true)!
        func flowerAudio(id:String = "vUw0fWWWP1Y", author:String = "Justice", title:String = "Flower In A Hurricane",
            duration:Int = 221, type:String = "MUSIC_VIDEO_TYPE_ATV") -> PlaybackResult {
            PlaybackResult(streamUrl:"https://example.invalid/audio",itag:251,mimeType:"audio/webm",bitrate:160000,
                audioQuality:"high",videoId:id,title:title,author:author,duration:duration,expiresInSeconds:3600,
                clientName:"fixture",musicVideoType:type,hasVideoContent:false,muxedStreamUrl:nil,loudnessDb:nil)
        }
        check("Flower exact recording relationship rescues primary-only official response",
            DeezerCarrierHandoff.bindWitnessYouTube(flowerAudio(),selected:flower,witness:flowerWitness)?.videoId == flower.videoId)
        check("Flower relationship cannot authorize score, wrong primary, live, wrong time or music video",
            [flowerAudio(id:"JWxoRY7AFSw"),flowerAudio(author:"Other"),flowerAudio(title:"Flower In A Hurricane (Live)"),
             flowerAudio(duration:225),flowerAudio(type:"MUSIC_VIDEO_TYPE_OMV")].allSatisfy {
                DeezerCarrierHandoff.bindWitnessYouTube($0,selected:flower,witness:flowerWitness) == nil
            })
        func spacing(_ code:String?) -> String? {
            TextMatch.cataloguePlaybackRejection(wantedTitle:"Some Thing",wantedArtists:["Artist"],wantedAlbum:nil,
                wantedDuration:200,wantedISRC:"USAAA2600001",candidateTitle:"Something",candidateArtists:["Artist"],
                candidateAlbum:nil,candidateDuration:200,candidateISRC:code)
        }
        check("compacted title only with exact code and independent artist and timing",spacing("USAAA2600001") == nil && spacing(nil) != nil)
        let original = result(a.videoId)
        let bound = DeezerCarrierHandoff.bindYouTube(original,carrier:a,selected:selected)
        check("original audio URL and canonical queue ID preserved",
            bound?.videoId == selected.videoId && bound?.streamUrl == original.streamUrl &&
            bound?.mimeType == original.mimeType && bound?.muxedStreamUrl == nil)
        check("wrong provider ID and video MIME rejected",
            DeezerCarrierHandoff.bindYouTube(result(b.videoId),carrier:a,selected:selected) == nil &&
            DeezerCarrierHandoff.bindYouTube(result(a.videoId,mime:"video/mp4"),carrier:a,selected:selected) == nil &&
            DeezerCarrierHandoff.bindYouTube(result(a.videoId,type:"MUSIC_VIDEO_TYPE_OMV"),carrier:a,selected:selected) == nil)
        let missingType = result(a.videoId,type:nil,hasVideo:true)
        check("verified art track survives untyped player response with cover-still formats",
            DeezerCarrierHandoff.bindYouTube(missingType,carrier:a,selected:selected)?.musicVideoType == "MUSIC_VIDEO_TYPE_ATV")
        check("missing row and response type cannot authorize video-bearing source",
            DeezerCarrierHandoff.youtubeBindingRejection(result(b.videoId,type:nil,hasVideo:true),carrier:b,selected:selected) == "unverifiedVideo")
        check("explicit conflicting video response still rejected",
            DeezerCarrierHandoff.youtubeBindingRejection(result(a.videoId,type:"MUSIC_VIDEO_TYPE_OMV",hasVideo:true),carrier:a,selected:selected) == "videoType" &&
            DeezerCarrierHandoff.youtubeBindingRejection(result(a.videoId,type:"MUSIC_VIDEO_TYPE_UGC"),carrier:a,selected:selected) == "videoType")
        check("duration mismatch cannot be rescued by verified type",
            DeezerCarrierHandoff.youtubeBindingRejection(result(a.videoId,type:nil,hasVideo:true,duration:280),carrier:a,selected:selected) == "duration")
        check("official music audio with cover still is distinct from video",
            DeezerCarrierHandoff.bindYouTube(result(a.videoId,type:"MUSIC_VIDEO_TYPE_OFFICIAL_SOURCE_MUSIC",hasVideo:true),carrier:a,selected:selected) != nil)
        check("downloaded and streaming formats share audio identity",
            ["audio/webm","audio/ogg","audio/flac","audio/mp4"].allSatisfy {
                DeezerCarrierHandoff.audioURL(result(a.videoId,mime:$0)) != nil
            })
    }
}
