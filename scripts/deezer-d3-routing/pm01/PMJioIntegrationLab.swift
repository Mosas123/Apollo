import Foundation

@main struct PMJioIntegrationLab {
    enum Failure: Error { case invalid }
    static func check(_ condition:Bool,_ label:String) throws {
        if !condition { print("PM08_FAIL \(label)"); throw Failure.invalid }
    }
    static func carrier(artists:[String], featured:[String] = [], title:String = "A &amp; B",
                        album:String = "Release", code:String? = "USAAA2600001",
                        rootAlbum:String? = nil, rootCode:String? = nil, duration:String = "201") async throws -> MusicCatalogTrack {
        var more:[String:Any] = ["album":album,"duration":duration,
            "artistMap":["primary_artists":artists.map { ["name":$0] },
                         "featured_artists":featured.map { ["name":$0] }]]
        if let code { more["isrc"] = code }
        var row:[String:Any] = ["id":"fixture","title":title,"artist":"display","more_info":more]
        if let rootAlbum { row["album"] = rootAlbum }
        if let rootCode { row["isrc"] = rootCode }
        let data = try JSONSerialization.data(withJSONObject:["results":[row]])
        let client = JioSaavnClient(transport:{request in
            guard let url = request.url else { throw Failure.invalid }
            return (data,URLResponse(url:url,mimeType:"application/json",expectedContentLength:data.count,textEncodingName:nil))
        })
        guard let result = try await client.search(query:"fixture",limit:1).first else { throw Failure.invalid }
        return result
    }
    static func main() async throws {
        let selected = SongItem(videoId:"deezer:track:123",title:"A & B",
            artists:[YTArtist(name:"Band, Inc.",id:nil),YTArtist(name:"Singer",id:nil)],
            album:"Release",duration:201,isExplicit:true,musicVideoType:nil,
            catalogID:"deezer:track:123",isrc:"USAAA2600001")
        let good = try await carrier(artists:["Band, Inc."],featured:["Singer"])
        try check(good.jioMetadata?.atomicCredits == ["Band, Inc.","Singer"],"atomic credits")
        try check(good.jioMetadata?.album == "Release" && good.isrc == "USAAA2600001","album/code")
        try check(good.title == "A &amp; B" && good.artist == "Band, Inc.","legacy display")
        try check(DeezerCarrierHandoff.jioRejection(selected,good) == nil,"structured same metadata")
        let noCode = try await carrier(artists:["Band, Inc."],featured:["Singer"],code:nil)
        try check(noCode.isrc == nil && DeezerCarrierHandoff.jioRejection(selected,noCode) == nil,"missing code not fabricated")
        let malformed = try await carrier(artists:["Band, Inc."],featured:["Singer"],code:"invalid")
        try check(malformed.isrc == nil && DeezerCarrierHandoff.jioRejection(selected,malformed) == nil,"malformed code treated as absent")
        let contradictory = try await carrier(artists:["Band, Inc."],featured:["Singer"],rootCode:"GBBBB2600002")
        try check(contradictory.isrc == nil && DeezerCarrierHandoff.jioRejection(selected,contradictory) == nil,"contradictory code treated as absent")
        let wrongArtistBadCode = try await carrier(artists:["Other"],code:"invalid")
        try check(DeezerCarrierHandoff.jioRejection(selected,wrongArtistBadCode) == "performer","bad code cannot rescue wrong artist")
        let solo = try await carrier(artists:["Band, Inc."])
        try check(DeezerCarrierHandoff.jioRejection(selected,solo) == "performer","solo")
        let split = try await carrier(artists:["Band","Inc."],featured:["Singer"])
        try check(DeezerCarrierHandoff.jioRejection(selected,split) == "performer","atomic name not split")
        let wrongCode = try await carrier(artists:["Band, Inc."],featured:["Singer"],code:"USAAA2600002")
        try check(DeezerCarrierHandoff.jioRejection(selected,wrongCode) == "isrc","wrong code")
        let wrongAlbum = try await carrier(artists:["Band, Inc."],featured:["Singer"],album:"Other release",code:nil)
        try check(DeezerCarrierHandoff.jioRejection(selected,wrongAlbum) == nil,"different release preserves previous timing-based gate")
        let conflict = try await carrier(artists:["Band, Inc."],featured:["Singer"],rootAlbum:"Contradiction")
        try check(DeezerCarrierHandoff.jioRejection(selected,conflict) == "metadataConflict","conflicting payload")
        let remix = try await carrier(artists:["Band, Inc."],featured:["Singer"],title:"A & B (Remix)")
        try check(DeezerCarrierHandoff.jioRejection(selected,remix) != nil,"wrong version")
        let wrongDuration = try await carrier(artists:["Band, Inc."],featured:["Singer"],duration:"300")
        try check(DeezerCarrierHandoff.jioRejection(selected,wrongDuration) == "duration","wrong duration")
        var requestedSplit = selected
        requestedSplit.artists = [YTArtist(name:"Band",id:nil),YTArtist(name:"Inc.",id:nil),YTArtist(name:"Singer",id:nil)]
        try check(DeezerCarrierHandoff.jioRejection(requestedSplit,good) == "performer","no split of provider atomic names")
        try check(TextMatch.decodeProviderEntities("&amp;amp;") == "&amp;","single decode")
        let absentTiming = try await carrier(artists:["Band, Inc."],featured:["Singer"],duration:"0")
        try check(DeezerCarrierHandoff.jioRejection(selected,absentTiming) == "missingEvidence","album alone cannot authorize")
        let codeOtherAlbum = try await carrier(artists:["Band, Inc."],featured:["Singer"],album:"Compilation")
        let ordered = DeezerCarrierHandoff.jioRankedCandidates(selected,rows:[wrongAlbum,noCode,codeOtherAlbum,good])
        try check(ordered.map{$0.jioMetadata?.album ?? ""} == ["Release","Compilation","Release","Other release"],"code then album ranking")
        try check(ordered.map{$0.isrc != nil} == [true,true,false,false],"code preference")
        let lessPrecise = try await carrier(artists:["Band, Inc."],featured:["Singer"],duration:"206")
        try check(DeezerCarrierHandoff.jioRankedCandidates(selected,rows:[lessPrecise,noCode]).first == noCode,"timing outranks ISRC")
        let stable = DeezerCarrierHandoff.jioRankedCandidates(selected,rows:[good,good])
        try check(stable.count == 2 && stable[0] == good && stable[1] == good,"stable tie order")
        print("PM13_JIO_INTEGRATION_PASS checks=22 playback=false")
    }
}
