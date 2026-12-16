import Foundation

// Recording-scoped evidence only; no audio, no provider-specific playback IDs.
struct PMCreditClaim: Decodable {
    let title: String
    let artists: [String]
    let duration: Int?
    let isrc: String?
    let explicit: Bool?
}
struct PMCreditPair: Decodable {
    let id, group, provider: String
    let source, candidate: PMCreditClaim
}

enum PMDeezerCreditProof {
    static func key(_ value:String) -> String {
        value.folding(options:[.caseInsensitive,.diacriticInsensitive],locale:Locale(identifier:"en_US_POSIX"))
            .replacingOccurrences(of:#"\s+"#,with:" ",options:.regularExpression)
            .trimmingCharacters(in:.whitespacesAndNewlines)
    }
    static func bound(_ claim:PMCreditClaim,to evidence:DeezerRecordingEvidence) -> Bool {
        guard let raw = claim.isrc, let code = DeezerExactCode.normalizedISRC(raw),
              evidence.isrc == code, let a = claim.duration, let b = evidence.durationSeconds,
              (1...86400).contains(a),(1...86400).contains(b),abs(a-b) <= 5,
              claim.explicit == nil || evidence.explicit == nil || claim.explicit == evidence.explicit,
              [evidence.rawTitle,evidence.matchingTitle].map(key).contains(key(claim.title)),
              !claim.artists.isEmpty else { return false }
        let observed = evidence.performers.map(\.name).map(key)
        let names = claim.artists.map(key)
        guard !observed.isEmpty, !names.contains("") else { return false }
        // A flattened provider row can be recognized only as the exact join
        // of already verified atomic credit names, never by splitting it.
        return Set(names).isSubset(of:Set(observed)) ||
            (names.count == 1 && names[0] == observed.joined(separator:", "))
    }
    static func supports(_ a:PMCreditClaim,_ b:PMCreditClaim,details:[DeezerRecordingEvidence]) -> Bool {
        guard let raw = a.isrc, let code = DeezerExactCode.normalizedISRC(raw),
              let other = b.isrc, DeezerExactCode.normalizedISRC(other) == code,
              let x = a.duration, let y = b.duration,(1...86400).contains(x),(1...86400).contains(y),abs(x-y) <= 5 else { return false }
        if let aExplicit = a.explicit, let bExplicit = b.explicit, aExplicit != bExplicit { return false }
        let leftMarkers = TextMatch.versionMarkers(a.title), rightMarkers = TextMatch.versionMarkers(b.title)
        let aliasMarkers: Set<String> = ["mix","remix","extended"]
        guard leftMarkers.subtracting(aliasMarkers) == rightMarkers.subtracting(aliasMarkers) else { return false }
        if leftMarkers != rightMarkers {
            guard !leftMarkers.intersection(aliasMarkers).isEmpty, !rightMarkers.intersection(aliasMarkers).isEmpty else { return false }
        }
        let bothNames = Set(a.artists.map(key) + b.artists.map(key))
        // At least one detail must bind BOTH observed credit forms. For a
        // title alias, separately bind each full title to a same-code detail
        // that has the same complete performer set. Never infer a remix alias
        // solely from title normalization or approximate timing.
        let left = details.filter{bound(a,to:$0)}
        let right = details.filter{bound(b,to:$0)}
        for l in left { for r in right {
            let ln = l.performers.map(\.name).map(key), rn = r.performers.map(\.name).map(key)
            guard Set(ln) == Set(rn) else { continue }
            let proven = Set(ln).union([ln.joined(separator:", "),rn.joined(separator:", ")])
            if bothNames.isSubset(of:proven) { return true }
        }}
        return false
    }
}

// Live laboratory transport. No retries, redirects, cookies, account, preview,
// media or credentials. Shared rate/budget gate for two preselected groups.
final class PMNoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session:URLSession,task:URLSessionTask,willPerformHTTPRedirection response:HTTPURLResponse,
                    newRequest request:URLRequest,completionHandler:@escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
actor PMCreditTransport {
    enum Failure: Error { case limit,invalid }
    let session: URLSession
    private var count = 0
    init() {
        let c = URLSessionConfiguration.ephemeral
        c.httpShouldSetCookies = false; c.httpCookieStorage = nil
        c.urlCache = nil; c.timeoutIntervalForRequest = 8; c.timeoutIntervalForResource = 8
        session = URLSession(configuration:c,delegate:PMNoRedirect(),delegateQueue:nil)
    }
    func fetch(_ original:URLRequest) async throws -> DeezerHTTPPayload {
        try Task.checkCancellation()
        guard count < 8, let u = original.url,u.scheme == "https",u.host == "api.deezer.com",
              u.path.hasPrefix("/track/") || u.path == "/search/track" else { throw Failure.limit }
        if count > 0 { try await Task.sleep(for:.seconds(1.2)) }
        count += 1
        var request = original
        request.setValue("Apollo metadata validation (com.cl0udly.Apollo)",forHTTPHeaderField:"User-Agent")
        request.httpShouldHandleCookies = false
        let (body,response) = try await session.bytes(for:request)
        guard let http = response as? HTTPURLResponse else { throw Failure.invalid }
        guard http.statusCode == 200 else { return .init(status:http.statusCode,mimeType:http.mimeType,body:Data()) }
        guard http.expectedContentLength <= 2_000_000 else { throw Failure.limit }
        var data = Data()
        for try await byte in body {
            guard data.count < 2_000_000 else { throw Failure.limit }
            data.append(byte)
        }
        return .init(status:http.statusCode,mimeType:http.mimeType,body:data)
    }
    var requests:Int { count }
}

@main struct PMDeezerCreditLab {
    enum Failure: Error { case invalid }
    static func check(_ condition:Bool) throws { if !condition { throw Failure.invalid } }
    static func detail(_ id:Int64,_ title:String,_ role:String = "Featured",_ code:String = "USAAA2600001") throws -> DeezerRecordingEvidence {
        let item:[String:Any] = ["id":id,"title":title,"duration":200,"isrc":code,
            "artist":["id":1,"name":"Band"],"album":["id":2,"title":"Release"],
            "contributors":[["id":3,"name":"Singer","role":role]]]
        let d = try DeezerDetailParser.parse(DeezerTrackDetail.self,data:JSONSerialization.data(withJSONObject:item),expectedID:id)
        return try DeezerRecordingEvidence(detail:d,expectedID:id)
    }
    static func claim(_ title:String,_ names:[String],_ code:String? = "USAAA2600001",_ time:Int? = 200) -> PMCreditClaim {
        .init(title:title,artists:names,duration:time,isrc:code,explicit:nil)
    }
    static func offline() throws {
        let a = claim("Track",["Band"]), b = claim("Track",["Singer"])
        let e = try detail(1,"Track")
        try check(PMDeezerCreditProof.supports(a,b,details:[e]))
        try check(!PMDeezerCreditProof.supports(a,b,details:[try detail(1,"Track","Writer")]))
        try check(!PMDeezerCreditProof.supports(a,claim("Track",["Other"]),details:[e]))
        try check(!PMDeezerCreditProof.supports(a,claim("Track",["Singer"],nil),details:[e]))
        try check(!PMDeezerCreditProof.supports(a,claim("Track",["Singer"],"USAAA2600002"),details:[e]))
        try check(!PMDeezerCreditProof.supports(a,claim("Track",["Singer"],"USAAA2600001",nil),details:[e]))
        try check(!PMDeezerCreditProof.supports(a,claim("Track",["Singer"],"USAAA2600001",210),details:[e]))
        let variant = claim("Track (Alternate Name)",["Band, Singer"])
        try check(!PMDeezerCreditProof.supports(a,variant,details:[e]))
        try check(PMDeezerCreditProof.supports(a,variant,details:[e,try detail(2,"Track (Alternate Name)")]))
        try check(!PMDeezerCreditProof.supports(a,variant,details:[e,try detail(2,"Track (Alternate Name)","Featured","USAAA2600002")]))
        try check(!PMDeezerCreditProof.supports(a,claim("Track (Live)",["Singer"]),details:[e,try detail(2,"Track (Live)")]))
        print("PM12_CREDIT_PROOF_PASS checks=11 playback=false")
    }
    static func live(_ corpus:[PMCreditPair]) async {
        let transport = PMCreditTransport()
        let catalogue = DeezerUnifiedCatalogue(exchange:{try await transport.fetch($0)})
        let groups = [("fania","USDBB0600773","El Rey De La Puntualidad","Hector Lavoe",405),
                      ("enemy","GBEWA1000963","My Enemy","Super8 & Tab",516)]
        for (group,code,title,artist,duration) in groups {
            let pairs = corpus.filter{$0.group == group && $0.provider == "addon" && ["R06","R07","R26","R27"].contains($0.id)}
            var details = [DeezerRecordingEvidence]()
            do {
                if case .track(let detail) = try await catalogue.exact(.isrc(code)) {
                    details.append(try DeezerRecordingEvidence(detail:detail,expectedID:detail.id))
                    print("PM12_EXACT group=\(group) validated=true performers=\(details[0].performers.count)")
                }
            } catch { print("PM12_EXACT group=\(group) unavailable_or_invalid") }
            do {
                let query = DeezerAdvancedQuery(artist:artist,track:title,minimumDuration:duration-5,maximumDuration:duration+5)
                let window = try DeezerPageWindow(offset:0,limit:10)
                if case .tracks(let page) = try await catalogue.advancedSearch(query,window:window) {
                    let labels = Set(pairs.flatMap{[$0.source.title,$0.candidate.title]}.map(PMDeezerCreditProof.key))
                    let matches = page.items.filter{row in
                        labels.contains(PMDeezerCreditProof.key(row.title)) &&
                            row.duration.map{abs($0-duration)<=5} == true &&
                            !details.contains{$0.catalogueID == "deezer:track:\(row.id)"}
                    }
                    print("PM12_SEARCH group=\(group) rows=\(page.items.count) scoped=\(matches.count) total=\(page.total ?? -1)")
                    // No top-1 guess. If more than two scoped rows, abstain.
                    if matches.count <= 2 {
                        for row in matches {
                            do {
                                if case .track(let d) = try await catalogue.detail(.track,id:row.id) {
                                    let e = try DeezerRecordingEvidence(detail:d,expectedID:row.id)
                                    if e.isrc == code { details.append(e) }
                                }
                            } catch { print("PM12_DETAIL group=\(group) unavailable_or_invalid") }
                        }
                    }
                }
            } catch { print("PM12_SEARCH group=\(group) unavailable_or_invalid") }
            for pair in pairs {
                print("PM12_PAIR id=\(pair.id) supported=\(PMDeezerCreditProof.supports(pair.source,pair.candidate,details:details)) details=\(details.count) playback=false")
            }
        }
        print("PM12_LIVE_FINISHED requests=\(await transport.requests)")
    }
    static func main() async throws {
        try offline()
        if CommandLine.arguments.count == 2 {
            let bytes = try Data(contentsOf:URL(fileURLWithPath:CommandLine.arguments[1]))
            await live(try JSONDecoder().decode([PMCreditPair].self,from:bytes))
        }
    }
}
