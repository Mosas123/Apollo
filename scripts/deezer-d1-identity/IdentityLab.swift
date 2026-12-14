import Foundation

enum IdentityLabError: Error { case assertion(String) }
func check(_ condition: Bool, _ message: String) throws {
    guard condition else { throw IdentityLabError.assertion(message) }
}
func test(_ name: String, _ body: () throws -> Void) throws {
    try body()
    print("PASS \(name)")
}
@main struct IdentityLab {
    static func main() {
        do {
            try test("legacy Spotify kinds round trip unchanged") {
                for kind in ApolloCatalogueKind.allCases {
                    let key = "spotify:\(kind.rawValue):AbC123"
                    let id = ApolloQualifiedCatalogueID(storageKey: key)
                    try check(id?.storageKey == key && id?.provider == .spotify && id?.kind == kind, "legacy identity")
                }
            }
            try test("Deezer music kinds and Int64 round trip") {
                for kind in ApolloCatalogueKind.allCases where kind.isMusic {
                    let key = "deezer:\(kind.rawValue):3457399831"
                    let id = ApolloQualifiedCatalogueID(storageKey: key)
                    try check(id?.storageKey == key && id?.provider == .deezer && id?.rawID == "3457399831", "Deezer identity")
                }
                try check(ApolloQualifiedCatalogueID(storageKey: "deezer:track:\(Int64.max)") != nil, "max ID")
            }
            try test("source and entity namespaces do not collide") {
                let keys = ["deezer:track:42","deezer:album:42","spotify:track:42"]
                let ids = keys.compactMap(ApolloQualifiedCatalogueID.init(storageKey:))
                try check(ids.count == 3 && Set(ids).count == 3, "distinct keys")
            }
            try test("invalid Deezer numeric values rejected without repair") {
                for raw in ["0","-1","+1","01","9223372036854775808","1.0","abc","４２"] {
                    let key = "deezer:track:\(raw)"
                    try check(ApolloIdentityRoute.classify(key) == .unsupported(key), "accepted \(key)")
                }
            }
            try test("unsupported Deezer nonmusic kinds retained") {
                for kind in ApolloCatalogueKind.allCases where !kind.isMusic {
                    let key = "deezer:\(kind.rawValue):42"
                    try check(ApolloIdentityRoute.classify(key) == .unsupported(key), "unsupported kind")
                }
            }
            try test("malformed qualified keys never fall through") {
                for key in ["spotify:track:","spotify:track:abc:def","spotify:unknown:42","deezer::42","deezer:42","spotify:track:a/b","deezer:track:42\n"," spotify:track:abc","unknown:track:42","youtube:abc"] {
                    try check(ApolloIdentityRoute.classify(key) == .unsupported(key), "malformed \(key)")
                }
            }
            try test("existing external playback storage keys preserved") {
                for source in ["audius","qobuz","pencari","jiosaavn","addon","podcast","jamendo"] {
                    let key = "\(source):abc:def"
                    guard case .externalPlayback(let id) = ApolloIdentityRoute.classify(key) else {
                        throw IdentityLabError.assertion("external \(key)")
                    }
                    try check(id.storageKey == key, "round trip")
                }
            }
            try test("unqualified legacy IDs not automatically classified as YouTube") {
                try check(ApolloIdentityRoute.classify("dQw4w9WgXc") == .unqualified("dQw4w9WgXc"), "legacy")
                try check(ApolloIdentityRoute.classify("42") == .unqualified("42"), "numeric ambiguous")
                try check(ApolloIdentityRoute.classify(nil) == .missing && ApolloIdentityRoute.classify("") == .missing, "missing")
            }
            try test("kind checked before detail routing") {
                let route = ApolloIdentityRoute.classify("deezer:album:42")
                try check(route.catalogueID(expected: .album)?.rawID == "42", "album")
                try check(route.catalogueID(expected: .track) == nil, "wrong kind")
                try check(!route.requiresCatalogueResolution, "album not track")
            }
            try test("catalogue track requires separate audio resolution") {
                for key in ["deezer:track:42","spotify:track:abc"] {
                    try check(ApolloIdentityRoute.classify(key).requiresCatalogueResolution, "resolve")
                }
                try check(!ApolloIdentityRoute.classify("addon:abc").requiresCatalogueResolution, "external")
                try check(!ApolloIdentityRoute.classify("spotify:episode:abc").requiresCatalogueResolution, "nonmusic separate")
            }
            print("D1.10 PASS: 10/10 cases")
        } catch {
            print("D1.10 FAIL: \(error)")
            exit(1)
        }
    }
}
