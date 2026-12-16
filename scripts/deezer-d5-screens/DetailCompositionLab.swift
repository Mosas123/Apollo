import Foundation

enum DetailCompositionLabError: Error { case assertion(String) }
actor DetailScreenFixture {
    private(set) var paths: [String] = []
    let privatePlaylist: Bool
    let fail: String?
    let releaseVariants: Bool
    init(privatePlaylist: Bool = false, fail: String? = nil, releaseVariants: Bool = false) {
        self.privatePlaylist = privatePlaylist; self.fail = fail; self.releaseVariants = releaseVariants
    }
    func exchange(_ request: URLRequest) throws -> DeezerHTTPPayload {
        let path = request.url?.path ?? ""
        paths.append(path)
        if path == fail { return .init(status:403,mimeType:"application/json",body:Data("{}".utf8)) }
        let body: String
        switch path {
        case "/album/7": body = #"{"id":7,"title":"Album","artist":{"id":2,"name":"Album artist"},"nb_tracks":4,"release_date":"2025-01-01","cover_xl":"https://example.invalid/cover.jpg"}"#
        case "/album/7/tracks":
            let offset = URLComponents(url:request.url!,resolvingAgainstBaseURL:false)?.queryItems?.first(where:{$0.name == "index"})?.value
            body = offset == "2"
                ? #"{"data":[{"id":10,"title":"Third","duration":100},{"id":11,"title":"Fourth","duration":110}],"total":4}"#
                : #"{"data":[{"id":9,"title":"First","duration":120},{"id":1,"title":"Second","artist":{"id":3,"name":"Guest"},"duration":90}],"total":4}"#
        case "/playlist/4": body = privatePlaylist ? #"{"id":4,"title":"Private","public":false}"# : #"{"id":4,"title":"Public","public":true,"nb_tracks":2}"#
        case "/playlist/4/tracks":
            let offset = URLComponents(url:request.url!,resolvingAgainstBaseURL:false)?.queryItems?.first(where:{$0.name == "index"})?.value
            body = offset == "2"
                ? #"{"data":[{"id":9,"title":"First"},{"id":10,"title":"Third"}],"total":4}"#
                : #"{"data":[{"id":9,"title":"First"},{"id":9,"title":"First"}],"total":2}"#
        case "/track/9": body = #"{"id":9,"title":"First","artist":{"id":2,"name":"Artist"},"album":{"id":7,"title":"Album"},"contributors":[{"id":3,"name":"Guest","role":"Featured"},{"id":4,"name":"Guest","role":"Main"},{"id":5,"name":"Writer","role":"Writer"}]}"#
        case "/artist/2": body = #"{"id":2,"name":"Artist","nb_fan":123}"#
        case "/artist/2/top": body = #"{"data":[{"id":9,"title":"First","artist":{"id":2,"name":"Artist"}}],"total":1}"#
        case "/artist/2/albums":
            let offset = URLComponents(url:request.url!,resolvingAgainstBaseURL:false)?.queryItems?.first(where:{$0.name == "index"})?.value
            if releaseVariants {
                body = offset == "3"
                    ? #"{"data":[{"id":12,"title":"Same release","record_type":"EP"},{"id":13,"title":"Collection","record_type":"compile"}],"total":5}"#
                    : #"{"data":[{"id":7,"title":"Same release","record_type":"album"},{"id":8,"title":"Same release","record_type":"ep"},{"id":11,"title":"Same release","record_type":"album","artist":{"id":3,"name":"Guest"}}],"total":5}"#
                break
            }
            body = offset == "2"
                ? #"{"data":[{"id":12,"title":"Another single","record_type":"single"}],"total":3}"#
                : #"{"data":[{"id":7,"title":"Album","record_type":"album"},{"id":8,"title":"Single","record_type":"single"}],"total":3}"#
        case "/artist/2/related": body = #"{"data":[{"id":3,"name":"Guest"}],"total":1}"#
        case "/artist/2/playlists": body = #"{"data":[{"id":4,"title":"Public","public":true},{"id":5,"title":"Private","public":false}],"total":2}"#
        case "/editorial/12/selection": body = #"{"data":[{"id":7,"title":"Pick"}],"total":1}"#
        case "/editorial/12/releases": body = #"{"data":[{"id":8,"title":"New"}],"total":1}"#
        default: throw DetailCompositionLabError.assertion("unexpected "+path)
        }
        return .init(status:200,mimeType:"application/json",body:Data(body.utf8))
    }
}
@main struct DetailCompositionLab {
    @MainActor static func make(_ f: DetailScreenFixture) -> DeezerDetailComposition {
        .init(client:DeezerUnifiedCatalogue { try await f.exchange($0) })
    }
    @MainActor static func check(_ ok:Bool,_ note:String) throws { guard ok else { throw DetailCompositionLabError.assertion(note) } }
    @MainActor static func test(_ name:String,_ body:@MainActor () async throws -> Void) async throws {
        do { try await body(); print("PASS \(name)") }
        catch { print("FAIL \(name): \(error)"); throw error }
    }
    @MainActor static func main() async {
        do {
            try await test("album detail preserves parent and partial page") {
                let d = try await make(DetailScreenFixture()).album("deezer:album:7",limit:2)
                try check(d.value.browseId == "deezer:album:7" && d.value.songCount == 4 && d.nextOffset == 2,"page")
                try check(d.value.songs.map(\.videoId) == ["deezer:track:9","deezer:track:1"] && d.value.duration == 210,"order")
                try check(d.value.songs.allSatisfy { $0.albumId == "deezer:album:7" } && d.value.year == 2025,"album")
            }
            try await test("sparse relation never invents performer credits") {
                let d = try await make(DetailScreenFixture()).album("deezer:album:7",limit:2)
                try check(d.value.songs[0].artists.isEmpty && d.value.songs[1].artists.first?.id == "deezer:artist:3","credits")
            }
            try await test("playlist preserves repeated recording positions") {
                let d = try await make(DetailScreenFixture()).playlist("deezer:playlist:4",limit:2)
                try check(d.nextOffset == nil && d.value.songs.map(\.videoId) == ["deezer:track:9","deezer:track:9"],"repeat")
                try check(d.value.songs.allSatisfy { $0.albumId == nil },"unknown album")
            }
            try await test("private playlist never fetches relation") {
                let f = DetailScreenFixture(privatePlaylist:true)
                do { _ = try await make(f).playlist("deezer:playlist:4"); throw DetailCompositionLabError.assertion("accepted") }
                catch CatalogError.unsupported {}
                let p = await f.paths
                try check(p == ["/playlist/4"],"no relation")
            }
            try await test("artist top discography related and public playlists") {
                let d = try await make(DetailScreenFixture()).artist("deezer:artist:2",limit:2)
                try check(d.value.browseId == "deezer:artist:2" && d.value.songs.count == 1,"artist")
                try check(d.value.albums.map(\.browseId) == ["deezer:album:7"] && d.value.singles.map(\.browseId) == ["deezer:album:8"],"releases")
                try check(d.value.relatedArtists.count == 1 && d.value.playlists.count == 1 && d.albumsNextOffset == 2,"relations")
            }
            try await test("editorial selections and releases remain separate") {
                let f = DetailScreenFixture()
                let sections = try await make(f).editorial(.editorial(12),limit:2)
                try check(sections.map(\.title) == ["Editorial picks","New releases"],"sections")
                try check(sections.flatMap(\.items).map(\.id) == ["deezer:album:7","deezer:album:8"],"ids")
            }
            try await test("genre cannot be used as editorial scope") {
                let f = DetailScreenFixture()
                do { _ = try await make(f).editorial(.genre(12)); throw DetailCompositionLabError.assertion("accepted") }
                catch CatalogError.invalidResponse {}
                let p = await f.paths
                try check(p.isEmpty,"no exchange")
            }
            try await test("wrong detail kind and noncanonical IDs fail before exchange") {
                let f = DetailScreenFixture(), d = make(f)
                for key in ["deezer:artist:7","deezer:album:07","deezer:album:0","spotify:album:7"] {
                    do { _ = try await d.album(key); throw DetailCompositionLabError.assertion("accepted") }
                    catch CatalogError.invalidResponse {}
                }
                let p = await f.paths
                try check(p.isEmpty,"no exchange")
            }
            try await test("relation denial propagates without fallback") {
                let f = DetailScreenFixture(fail:"/album/7/tracks")
                do { _ = try await make(f).album("deezer:album:7"); throw DetailCompositionLabError.assertion("accepted") }
                catch DeezerHTTPError.http(403) {}
                let p = await f.paths
                try check(p == ["/album/7","/album/7/tracks"],"no fallback")
            }
            try await test("cancelled detail never starts exchange") {
                let f = DetailScreenFixture(), d = make(f)
                let task = Task { @MainActor in
                    withUnsafeCurrentTask { $0?.cancel() }
                    do { _ = try await d.artist("deezer:artist:2"); throw DetailCompositionLabError.assertion("accepted") }
                    catch is CancellationError {}
                }
                try await task.value
                let p = await f.paths
                try check(p.isEmpty,"cancelled")
            }

            try await test("canonical targets reject track, malformed and wrong-kind keys") {
                for key in ["deezer:artist:7", "deezer:album:07", "deezer:album:0", " Deezer:album:7", "deezer:album:9223372036854775808", "spotify:album:7"] {
                    try check(DeezerDetailTarget(key:key,kind:.album) == nil,"invalid target")
                }
                try check(DeezerDetailTarget(key:"deezer:track:9",kind:.track) == nil,"track forbidden")
                try check(DeezerDetailTarget(key:"deezer:album:7",kind:.album)?.key == "deezer:album:7","canonical")
            }
            try await test("typed album dispatch retains incomplete page") {
                let f = DetailScreenFixture()
                let page = try await make(f).load(DeezerDetailTarget(key:"deezer:album:7",kind:.album)!)
                guard case .album(let p) = page else { throw DetailCompositionLabError.assertion("wrong route") }
                try check(page.title == "Album" && p.value.browseId == "deezer:album:7","identity")
                let paths = await f.paths
                try check(paths == ["/album/7","/album/7/tracks"],"route")
            }
            try await test("typed artist dispatch preserves related catalogue IDs") {
                let f = DetailScreenFixture()
                let page = try await make(f).load(DeezerDetailTarget(key:"deezer:artist:2",kind:.artist)!)
                guard case .artist(let p) = page else { throw DetailCompositionLabError.assertion("wrong route") }
                try check(page.title == "Artist" && p.value.relatedArtists.first?.browseId == "deezer:artist:3","related")
                let paths = await f.paths
                try check(paths == ["/artist/2","/artist/2/top","/artist/2/albums","/artist/2/related","/artist/2/playlists"],"route")
            }
            try await test("typed playlist dispatch keeps duplicate tracks") {
                let page = try await make(DetailScreenFixture()).load(DeezerDetailTarget(key:"deezer:playlist:4",kind:.playlist)!)
                guard case .playlist(let p) = page else { throw DetailCompositionLabError.assertion("wrong route") }
                try check(page.title == "Public" && !page.isPartial && p.value.songs.count == 2,"playlist")
            }
            try await test("typed detail denial has no legacy fallback") {
                let f = DetailScreenFixture(fail:"/artist/2")
                do { _ = try await make(f).load(DeezerDetailTarget(key:"deezer:artist:2",kind:.artist)!); throw DetailCompositionLabError.assertion("accepted") }
                catch DeezerHTTPError.http(403) {}
                let paths = await f.paths
                try check(paths == ["/artist/2"],"no fallback")
            }
            try await test("typed detail cancellation prevents exchange") {
                let f = DetailScreenFixture(), d = make(f)
                let task = Task { @MainActor in
                    withUnsafeCurrentTask { $0?.cancel() }
                    do { _ = try await d.load(DeezerDetailTarget(key:"deezer:playlist:4",kind:.playlist)!); throw DetailCompositionLabError.assertion("accepted") }
                    catch is CancellationError {}
                }
                try await task.value
                let paths = await f.paths
                try check(paths.isEmpty,"no exchange")
            }
            try await test("album continuation preserves parent and numeric offset") {
                let f = DetailScreenFixture(), d = make(f)
                let target = DeezerDetailTarget(key:"deezer:album:7",kind:.album)!
                let initial = DeezerDetailPage.album(try await d.album(target.key,limit:2))
                let next = try await d.moreTracks(target,initial:initial,offset:2,limit:2)
                try check(next.value.map(\.videoId) == ["deezer:track:10","deezer:track:11"],"offset")
                try check(next.value.allSatisfy {$0.albumId == target.key} && next.nextOffset == nil,"parent and end")
                let paths = await f.paths
                try check(paths == ["/album/7","/album/7/tracks","/album/7/tracks"],"no repeated detail")
            }
            try await test("playlist continuation preserves repeated recording positions") {
                let d = make(DetailScreenFixture())
                let target = DeezerDetailTarget(key:"deezer:playlist:4",kind:.playlist)!
                let first = try await d.playlist(target.key,limit:2)
                let next = try await d.moreTracks(target,initial:.playlist(first),offset:2,limit:2)
                try check((first.value.songs + next.value).map(\.videoId) == ["deezer:track:9","deezer:track:9","deezer:track:9","deezer:track:10"],"repeat")
                try check(next.nextOffset == nil && next.value.allSatisfy {$0.albumId == nil},"no invented album")
            }
            try await test("continuation rejects wrong target and invalid offsets") {
                let f = DetailScreenFixture(), d = make(f)
                let target = DeezerDetailTarget(key:"deezer:album:7",kind:.album)!
                let initial = DeezerDetailPage.album(try await d.album(target.key,limit:2))
                for offset in [0,-1,1001] {
                    do { _ = try await d.moreTracks(target,initial:initial,offset:offset); throw DetailCompositionLabError.assertion("accepted") }
                    catch DeezerRouteError.invalidOffset {}
                }
                do {
                    _ = try await d.moreTracks(DeezerDetailTarget(key:"deezer:album:8",kind:.album)!,initial:initial,offset:2)
                    throw DetailCompositionLabError.assertion("accepted")
                } catch CatalogError.invalidResponse {}
                let paths = await f.paths
                try check(paths == ["/album/7","/album/7/tracks"],"no invalid exchange")
            }
            try await test("artist release cursor follows raw records across album and single groups") {
                let f = DetailScreenFixture(), d = make(f)
                let target = DeezerDetailTarget(key:"deezer:artist:2",kind:.artist)!
                let initial = try await d.artist(target.key,limit:2)
                try check(initial.cursors == [.releases:2],"independent cursors")
                let next = try await d.moreArtist(target,initial:initial,relation:.releases,offset:2,limit:2)
                guard case .releases(let albums,let singles) = next.value else { throw DetailCompositionLabError.assertion("route") }
                try check(albums.isEmpty && singles.map(\.browseId) == ["deezer:album:12"] && next.nextOffset == nil,"raw cursor")
                let paths = await f.paths
                try check(paths.last == "/artist/2/albums" && paths.count == 6,"one relation")
            }
            try await test("artist typed continuation keeps each relation separate") {
                let d = make(DetailScreenFixture())
                let target = DeezerDetailTarget(key:"deezer:artist:2",kind:.artist)!
                let initial = try await d.artist(target.key,limit:2)
                let top = try await d.moreArtist(target,initial:initial,relation:.top,offset:2,limit:2)
                let related = try await d.moreArtist(target,initial:initial,relation:.related,offset:2,limit:2)
                let lists = try await d.moreArtist(target,initial:initial,relation:.playlists,offset:2,limit:2)
                guard case .top(let songs) = top.value, case .related(let artists) = related.value,
                      case .playlists(let playlists) = lists.value else { throw DetailCompositionLabError.assertion("relation") }
                try check(songs.map(\.videoId) == ["deezer:track:9"] && artists.map(\.browseId) == ["deezer:artist:3"] &&
                    playlists.map(\.id) == ["deezer:playlist:4"],"typed rows and private filtering")
            }
            try await test("artist continuation rejects wrong identity and invalid offset without exchange") {
                let f = DetailScreenFixture(), d = make(f)
                let target = DeezerDetailTarget(key:"deezer:artist:2",kind:.artist)!
                let initial = try await d.artist(target.key)
                for offset in [0,-1,1001] {
                    do { _ = try await d.moreArtist(target,initial:initial,relation:.releases,offset:offset); throw DetailCompositionLabError.assertion("accepted") }
                    catch DeezerRouteError.invalidOffset {}
                }
                do {
                    _ = try await d.moreArtist(DeezerDetailTarget(key:"deezer:artist:3",kind:.artist)!,initial:initial,relation:.related,offset:2)
                    throw DetailCompositionLabError.assertion("accepted")
                } catch CatalogError.invalidResponse {}
                let paths = await f.paths
                try check(paths.count == 5,"no extra exchange")
            }
            try await test("shared catalogue session keeps one actor across all projections") {
                let f = DetailScreenFixture()
                let session = DeezerCatalogueScreenSession(client:DeezerUnifiedCatalogue { try await f.exchange($0) })
                try check(session.screen.client === session.client && session.details.client === session.client &&
                    session.evidence.catalogue === session.client,"shared actor")
                let target = DeezerDetailTarget(key:"deezer:album:7",kind:.album)!
                _ = try await session.details.load(target)
                _ = try await session.details.load(target)
                let paths = await f.paths
                try check(paths == ["/album/7","/album/7/tracks"],"shared cache")
            }
            try await test("release classification preserves distinct editions and raw cursor") {
                let d = make(DetailScreenFixture(releaseVariants:true))
                let target = DeezerDetailTarget(key:"deezer:artist:2",kind:.artist)!
                let page = try await d.artist(target.key,limit:3)
                try check(page.value.albums.map(\.browseId) == ["deezer:album:7","deezer:album:11"],"distinct IDs")
                try check(page.value.singles.map(\.browseId) == ["deezer:album:8"] && page.albumsNextOffset == 3,"EP and cursor")
                let next = try await d.moreArtist(target,initial:page,relation:.releases,offset:3,limit:3)
                guard case .releases(let albums,let singles) = next.value else { throw DetailCompositionLabError.assertion("wrong relation") }
                try check(albums.map(\.browseId) == ["deezer:album:13"] && singles.map(\.browseId) == ["deezer:album:12"] && next.nextOffset == nil,"continuation")
            }
            try await test("exact recording navigation preserves collaborating homonyms and excludes writer") {
                let f = DetailScreenFixture()
                let d = make(f)
                let guests = try await d.artistDestinations(trackKey:"deezer:track:9",name:"Guest")
                let writer = try await d.artistDestinations(trackKey:"deezer:track:9",name:"Writer")
                let album = try await d.albumDestination(trackKey:"deezer:track:9")
                try check(guests.map(\.browseId) == ["deezer:artist:3","deezer:artist:4"],"no homonym merge")
                try check(writer.isEmpty && album == "deezer:album:7","exact credits and album")
                let paths = await f.paths
                try check(paths == ["/track/9"],"exact cached detail, no name search")
                do {
                    _ = try await d.artistDestinations(trackKey:"deezer:track:09",name:"Guest")
                    throw DetailCompositionLabError.assertion("accepted invalid key")
                } catch CatalogError.invalidResponse {}
            }
            print("D5.1B + D5.3C.3A + pagination + session + R4 PASS: 25/25 cases")
        } catch { print("D5.1B FAIL \(error)"); exit(1) }
    }
}
