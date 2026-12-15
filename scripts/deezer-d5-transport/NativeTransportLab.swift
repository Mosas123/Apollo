import Foundation
enum NativeLabError: Error { case assertion(String) }
@main struct NativeTransportLab {
    static func check(_ ok:Bool,_ name:String) throws { guard ok else { throw NativeLabError.assertion(name) } }
    static func test(_ name:String,_ body:() throws -> Void) throws {
        do { try body(); print("PASS \(name)") } catch { print("FAIL \(name): \(error)"); throw error }
    }
    static func reject(_ request:URLRequest) throws {
        do { try DeezerNativeTransportPolicy.validate(request); throw NativeLabError.assertion("accepted request") }
        catch DeezerNativeTransportError.invalidRequest {}
    }
    static func main() {
        do {
            let request = try DeezerPublicRoutes.search(.track,query:"A+B",window:DeezerPageWindow(offset:2,limit:5))
            let url = request.url!
            try test("public read-only factory needs no manual metadata scope; no request sent") {
                _ = try DeezerNativeTransport.liveExchange()
                try check(DeezerNativeTransport.activeEndpoints == DeezerNativeTransportPolicy.publicDevelopmentEndpoints,
                    "default route contract")
            }
            try test("canonical existing search and detail requests admitted by shape only") {
                for kind in DeezerSearchKind.allCases {
                    try DeezerNativeTransportPolicy.validate(DeezerPublicRoutes.search(kind,query:"A+B",window:DeezerPageWindow(offset:2,limit:5)))
                    try DeezerNativeTransportPolicy.validate(DeezerPublicRoutes.detail(kind,id:3457399831))
                }
            }
            try test("existing discovery and exact-code request shapes") {
                let routes:[DeezerDiscoveryRoute] = [.chart(genreID:0,kind:.track),.genres,.genre(id:1),.genreArtists(id:1),.editorials,.editorialSelection(id:0),.editorialReleases(id:1),.editorialChart(id:1),.artistTop(id:1),.artistAlbums(id:1),.artistRelated(id:1),.artistPlaylists(id:1),.albumTracks(id:1),.playlistTracks(id:1),.artistRadio(id:1),.genreRadios(id:1),.station(id:1),.stationTracks(id:1),.podcastChart(genreID:0),.podcast(id:1),.podcastEpisodes(id:1),.episode(id:1)]
                for route in routes { try DeezerNativeTransportPolicy.validate(route.request(window:DeezerPageWindow(limit:5))) }
                try DeezerNativeTransportPolicy.validate(DeezerExactCode.isrc("USSM12503074").request())
                try DeezerNativeTransportPolicy.validate(DeezerExactCode.upc("036000291452").request())
            }
            try test("foreign origins credentials ports and fragments rejected") {
                for bad in ["http://api.deezer.com/track/9","https://api.deezer.com.evil.invalid/track/9","https://user@api.deezer.com/track/9","https://api.deezer.com:443/track/9","https://api.deezer.com/track/9#x"] {
                    var r = request; r.url = URL(string:bad); try reject(r)
                }
            }
            try test("nonmetadata routes and noncanonical numeric IDs rejected") {
                for bad in ["/user/me","/track/9/stream","/track/0","/track/09","/track/9223372036854775808","/track/%39"] {
                    var r = request; r.url = URL(string:"https://api.deezer.com"+bad); try reject(r)
                }
            }
            try test("no browser or credential headers and no request bodies") {
                for header in ["Cookie","Authorization","User-Agent","Referer"] {
                    var r = request; r.setValue("fixture",forHTTPHeaderField:header); try reject(r)
                }
                var r = request; r.httpMethod = "POST"; try reject(r)
                r = request; r.httpBody = Data([1]); try reject(r)
                r = request; r.httpShouldHandleCookies = true; try reject(r)
            }
            try test("no duplicate or secret query parameters") {
                for q in ["q=A&limit=5&limit=10","q=A&limit=51","q=A&limit=5&index=1001","q=A&limit=5&access_token=fixture","q=A","limit=5","q=%0A&limit=5"] {
                    var r = request; r.url = URL(string:"https://api.deezer.com/search/track?"+q); try reject(r)
                }
            }
            try test("HTTP denial and redirects never accepted") {
                for status in [301,302,401,403,429,503] {
                    let response = HTTPURLResponse(url:url,statusCode:status,httpVersion:nil,headerFields:["Content-Type":"application/json"])!
                    do { _ = try DeezerNativeTransportPolicy.validateResponse(response,requestedURL:url); throw NativeLabError.assertion("accepted status") }
                    catch DeezerHTTPError.http(let code) { try check(code == status,"status") }
                }
            }
            try test("response identity MIME and declared length validated") {
                let ok = HTTPURLResponse(url:url,statusCode:200,httpVersion:nil,headerFields:["Content-Type":"application/json","Content-Length":"10"])!
                _ = try DeezerNativeTransportPolicy.validateResponse(ok,requestedURL:url)
                let wrong = HTTPURLResponse(url:URL(string:"https://example.invalid")!,statusCode:200,httpVersion:nil,headerFields:["Content-Type":"application/json"])!
                do { _ = try DeezerNativeTransportPolicy.validateResponse(wrong,requestedURL:url); throw NativeLabError.assertion("wrong URL") }
                catch DeezerNativeTransportError.unexpectedResponse {}
                let html = HTTPURLResponse(url:url,statusCode:200,httpVersion:nil,headerFields:["Content-Type":"text/html"])!
                do { _ = try DeezerNativeTransportPolicy.validateResponse(html,requestedURL:url); throw NativeLabError.assertion("html") }
                catch DeezerHTTPError.unexpectedContentType {}
                let large = HTTPURLResponse(url:url,statusCode:200,httpVersion:nil,headerFields:["Content-Type":"application/json","Content-Length":"2000001"])!
                do { _ = try DeezerNativeTransportPolicy.validateResponse(large,requestedURL:url); throw NativeLabError.assertion("size") }
                catch DeezerHTTPError.oversized {}
            }
            try test("actual body cap enforced independently of declared length") {
                try DeezerNativeTransportPolicy.checkAppend(currentCount:0)
                try DeezerNativeTransportPolicy.checkAppend(currentCount:DeezerHTTPPolicy.maxBytes-1)
                do { try DeezerNativeTransportPolicy.checkAppend(currentCount:DeezerHTTPPolicy.maxBytes); throw NativeLabError.assertion("overflow") }
                catch DeezerHTTPError.oversized {}
            }
            try test("route approval is exact and cannot widen to sibling routes") {
                let track = try DeezerPublicRoutes.search(.track,query:"A+B",window:DeezerPageWindow(limit:5))
                try DeezerNativeTransportPolicy.validateScope(track,allowed:[.searchTracks])
                for other in [try DeezerPublicRoutes.search(.album,query:"A+B",window:DeezerPageWindow(limit:5)),
                              try DeezerPublicRoutes.detail(.track,id:9),
                              try DeezerExactCode.isrc("USSM12503074").request()] {
                    do { try DeezerNativeTransportPolicy.validateScope(other,allowed:[.searchTracks]); throw NativeLabError.assertion("scope widened") }
                    catch CatalogError.unsupported {}
                }
                do { try DeezerNativeTransportPolicy.validateScope(track,allowed:[]); throw NativeLabError.assertion("empty scope") }
                catch CatalogError.unsupported {}
                try check(DeezerNativeTransportPolicy.effectiveEndpoints(nil) == DeezerNativeTransportPolicy.publicDevelopmentEndpoints,
                    "fixed default metadata route policy")
                try check(DeezerNativeTransportPolicy.effectiveEndpoints(["trackDetail"]) == [.trackDetail],
                    "explicit narrowing")
                try check(DeezerNativeTransportPolicy.effectiveEndpoints("bad").isEmpty,"malformed restriction fails closed")
                try check(DeezerNativeTransportPolicy.effectiveEndpoints([String]()).isEmpty,"empty explicit restriction fails closed")
                try check(!DeezerNativeTransportPolicy.permitsRecordingEvidence([]),"empty scope cannot resolve recording")
                try check(!DeezerNativeTransportPolicy.permitsRecordingEvidence([.searchTracks,.isrcLookup]),"search and ISRC scope are insufficient")
                try check(DeezerNativeTransportPolicy.permitsRecordingEvidence([.trackDetail]),"exact detail scope")
                try check(DeezerNativeTransportPolicy.permitsRecordingEvidence([.searchTracks,.trackDetail]),"search plus exact detail")
                try check(DeezerNativeTransport.activeEndpoints.contains(.trackDetail),"default exact track route")
                try check(!DeezerNativeTransport.activeEndpoints.contains(.episodeDetail),"no expansion of public route contract")
                try check(DeezerNativeTransportPolicy.configuredEndpoints(["searchTracks","trackDetail"]) == [.searchTracks,.trackDetail],"explicit route subset")
                for names in [["searchTracks","searchTracks"],["trackDetail","unknown"],["podcastDetail"],["/track/9"],["*"]] {
                    try check(DeezerNativeTransportPolicy.configuredEndpoints(names).isEmpty,"invalid config fails closed")
                }
            }
            try test("all endpoint families are distinct and scope never bypasses request validation") {
                let examples: [(DeezerNativeEndpoint,String)] = [
                    (.searchTracks,"/search/track"),
                    (.searchAlbums,"/search/album"),
                    (.searchArtists,"/search/artist"),
                    (.searchPlaylists,"/search/playlist"),
                    (.trackDetail,"/track/9"),
                    (.albumDetail,"/album/9"),
                    (.artistDetail,"/artist/9"),
                    (.playlistDetail,"/playlist/9"),
                    (.genreDetail,"/genre/9"),
                    (.stationDetail,"/radio/9"),
                    (.podcastDetail,"/podcast/9"),
                    (.episodeDetail,"/episode/9"),
                    (.isrcLookup,"/track/isrc:USSM12503074"),
                    (.upcLookup,"/album/upc:0036000291452"),
                    (.chartTracks,"/chart/0/tracks"),
                    (.chartAlbums,"/chart/0/albums"),
                    (.chartArtists,"/chart/0/artists"),
                    (.chartPlaylists,"/chart/0/playlists"),
                    (.chartPodcasts,"/chart/0/podcasts"),
                    (.genres,"/genre"),
                    (.editorials,"/editorial"),
                    (.genreArtists,"/genre/9/artists"),
                    (.genreRadios,"/genre/9/radios"),
                    (.editorialSelection,"/editorial/0/selection"),
                    (.editorialReleases,"/editorial/0/releases"),
                    (.editorialCharts,"/editorial/0/charts"),
                    (.artistTop,"/artist/9/top"),
                    (.artistAlbums,"/artist/9/albums"),
                    (.artistRelated,"/artist/9/related"),
                    (.artistPlaylists,"/artist/9/playlists"),
                    (.artistRadio,"/artist/9/radio"),
                    (.albumTracks,"/album/9/tracks"),
                    (.playlistTracks,"/playlist/9/tracks"),
                    (.stationTracks,"/radio/9/tracks"),
                    (.podcastEpisodes,"/podcast/9/episodes")
                ]
                try check(Set(examples.map { $0.0 }) == Set(DeezerNativeEndpoint.allCases),"all families")
                for (endpoint,path) in examples {
                    try check(DeezerNativeEndpoint.classify(path) == endpoint,"route classification: \(endpoint) \(path)")
                }
                let normalized = try DeezerExactCode.upc("036000291452").request()
                try check(normalized.url?.path == "/album/upc:0036000291452","canonical UPC path")
                try DeezerNativeTransportPolicy.validateScope(normalized,allowed:[.upcLookup])
                try check(DeezerNativeEndpoint.classify("/album/upc:036000291452") == nil,"raw UPC is not a canonical route")
                var invalid = request
                invalid.setValue("fixture",forHTTPHeaderField:"Authorization")
                do { try DeezerNativeTransportPolicy.validateScope(invalid,allowed:[.searchTracks]); throw NativeLabError.assertion("invalid request") }
                catch DeezerNativeTransportError.invalidRequest {}
            }
            print("D5.2A PASS: 12/12 cases")
        } catch { print("D5.2A FAIL \(error)"); exit(1) }
    }
}
