import Foundation

/// One genre vocabulary shared by every source. Apple says "Hip-Hop/Rap",
/// Deezer "Rap/Hip Hop", MusicBrainz "hip hop": all three become `hip-hop`,
/// so sources can vote and songs from different sources compare.
///
/// Families sit in groups. A group's generic family ("latin", "rock") is
/// what a coarse source knows; its specific families ("tropical",
/// "latin-urban") are what a precise one knows.
struct RadioGenreFamily: Hashable, Sendable {
    let id: String
    let group: String

    /// The group's own family ("rock", "latin").
    var isGeneric: Bool { id == group }

    /// A family that only says "somewhere in this group" ("Latin Music",
    /// "Asian Music"): any precise answer beats it.
    var isCoarse: Bool { isGeneric && RadioGenreFamilies.umbrellaGroups.contains(group) }
}

/// One source's opinion about a song's genre.
struct RadioGenreVote: Codable, Hashable, Sendable {
    let family: String
    let weight: Double
    let source: String
    /// The finer name inside the family ("bachata" in tropical), from the
    /// sources that name one reliably: the recording's tags, the heard
    /// style, the artist's tags. Optional so cached votes still decode.
    var subgenre: String?
}

/// Where a genre vote comes from, most precise first.
enum RadioGenreSource: String, Codable, CaseIterable, Sendable {
    /// Apple's per-track genre (often the album's in practice).
    case apple
    /// MusicBrainz genres and tags of the recording itself: what the
    /// community says this one song is.
    case recording
    /// The styles an on-device model hears in the song's audio (Essentia's
    /// Discogs-EffNet on a 30 s preview): what the song sounds like.
    case audio
    /// Deezer's album genres.
    case deezer
    /// MusicBrainz artist genres and tags.
    case musicbrainz

    /// How much one answer counts in the vote: per-song beats per-album
    /// beats per-artist, and hearing the song beats reading about it.
    var weight: Double {
        switch self {
        case .audio: return 1.5
        case .recording: return 1.2
        case .apple: return 1.0
        case .deezer: return 0.8
        case .musicbrainz: return 0.6
        }
    }

    /// Sources that describe the song itself, not its album or artist.
    /// Apple's track genre is left out: in practice it is the album's.
    var isPerSong: Bool { self == .recording || self == .audio }

    /// Sources whose names are fine enough for a subgenre: the song's own
    /// tags and sound, and the artist's tags.
    var namesSubgenres: Bool { self == .recording || self == .audio || self == .musicbrainz }
}

enum RadioGenreFamilies {
    private struct Entry {
        let id: String
        let group: String
        let phrases: [String]
    }

    /// Groups whose members still sit well together (rock and metal, hip-hop
    /// and R&B). In the other groups each member is its own world: salsa is
    /// not reggaeton, K-pop is not J-pop.
    static let blendingGroups: Set<String> = ["rock", "urban", "reggae", "electronic"]

    /// Groups whose own name is only an umbrella, never a genre of its own.
    static let umbrellaGroups: Set<String> = ["latin", "asian", "world", "urban"]

    /// Checked in order, so compound names come before the words inside them
    /// ("latin pop" before "latin" and "pop", "ska punk" before "ska").
    /// Phrases match whole words, so "reggae" never matches "reggaeton" and
    /// "dance" never matches "dancehall".
    private static let table: [Entry] = [
        Entry(id: "children", group: "children", phrases: [
            "children", "kids", "infantil", "infantiles", "infantis", "enfants", "lullaby", "lullabies"
        ]),
        Entry(id: "christian", group: "christian", phrases: [
            "christian", "gospel", "worship", "ccm", "cristiana", "cristiano", "cristianos",
            "crista", "chretienne", "religiosa", "religious"
        ]),
        Entry(id: "soundtrack", group: "soundtrack", phrases: [
            "soundtrack", "soundtracks", "film", "films", "movie", "movies", "games", "video game",
            "anime", "musicals", "broadway", "banda sonora", "bso", "score"
        ]),
        Entry(id: "jazz", group: "jazz", phrases: ["latin jazz"]),
        Entry(id: "punk", group: "rock", phrases: ["ska punk"]),
        Entry(id: "electronic", group: "electronic", phrases: ["tropical house", "afro house", "latin house"]),
        Entry(id: "pop", group: "pop", phrases: ["dance pop", "pop dance"]),
        Entry(id: "alternative", group: "rock", phrases: ["latin alternative", "rock alternativo"]),
        Entry(id: "latin-urban", group: "latin", phrases: [
            "urbano latino", "latin urban", "latin trap", "trap latino", "latin rap", "rap latino",
            "latin hip hop", "trap en espanol", "rap en espanol", "reggaeton", "regueton", "dembow", "perreo",
            "neoperreo", "urbano"
        ]),
        Entry(id: "tropical", group: "latin", phrases: [
            "tropical", "salsa", "bachata", "merengue", "cumbia", "vallenato", "son cubano", "timba", "tropicale",
            // Discogs styles (the audio model's vocabulary).
            "son montuno", "guaracha", "guaguanco", "mambo", "cha cha", "boogaloo", "pachanga", "charanga",
            "descarga", "afro cuban", "rumba", "cubano", "porro", "compas", "guajira"
        ]),
        Entry(id: "regional-mexican", group: "latin", phrases: [
            "regional mexicano", "musica mexicana", "mexicano", "mexicana", "mexican", "banda", "norteno",
            "corridos", "corrido", "mariachi", "ranchera", "grupero", "tejano", "duranguense", "sierreno"
        ]),
        Entry(id: "latin-pop", group: "latin", phrases: [
            "latin pop", "pop latino", "pop en espanol", "baladas", "balada", "boleros", "bolero"
        ]),
        Entry(id: "latin", group: "latin", phrases: [
            "latin", "latino", "latina", "latinos", "musica latina", "raices"
        ]),
        Entry(id: "brazilian", group: "brazilian", phrases: [
            "brazilian", "brasileira", "brasileiro", "mpb", "sertanejo", "samba", "bossa nova", "bossa",
            "pagode", "forro", "axe", "funk carioca", "funk brasileiro", "baile funk", "brega", "piseiro",
            "baiao", "batucada", "bossanova", "funk brasileno"
        ]),
        Entry(id: "african", group: "african", phrases: [
            "african", "afrique", "africaine", "afrobeats", "afrobeat", "afropop", "afro", "amapiano",
            "highlife", "bongo flava", "soukous", "kizomba"
        ]),
        Entry(id: "reggae", group: "reggae", phrases: [
            "reggae", "roots reggae", "ska", "rocksteady", "dub", "lovers rock"
        ]),
        Entry(id: "dancehall", group: "reggae", phrases: ["dancehall", "ragga", "soca", "calypso"]),
        Entry(id: "kpop", group: "asian", phrases: ["k pop", "kpop", "korean"]),
        Entry(id: "jpop", group: "asian", phrases: ["j pop", "jpop", "j rock", "japanese", "city pop", "enka"]),
        Entry(id: "asian", group: "asian", phrases: [
            "asian", "c pop", "mandopop", "cantopop", "chinese", "thai"
        ]),
        Entry(id: "indian", group: "world", phrases: ["indian", "bollywood", "filmi", "punjabi", "bhangra"]),
        Entry(id: "world", group: "world", phrases: [
            "world", "worldwide", "celtic", "flamenco", "arabic", "middle eastern", "turkish", "greek",
            "klezmer", "polka"
        ]),
        Entry(id: "electronic", group: "electronic", phrases: [
            "electronic", "electronica", "electro", "edm", "house", "techno", "trance", "drum and bass",
            "drum n bass", "dnb", "dubstep", "uk garage", "breakbeat", "hardstyle", "ambient", "downtempo",
            "chillout", "trip hop", "idm", "synthwave", "disco", "eurodance", "jungle", "future bass", "lofi",
            "lo fi", "alternative dance", "liquid funk", "brostep", "retrowave", "darksynth", "moombahton", "psytrance",
            "dance"
        ]),
        Entry(id: "r&b", group: "urban", phrases: [
            // The Discogs style Rhythm & Blues loses its ampersand to tokens.
            "r b", "rnb", "rhythm and blues", "rhythm blues", "soul", "neo soul", "funk", "motown", "new jack swing", "quiet storm"
        ]),
        Entry(id: "hip-hop", group: "urban", phrases: [
            "hip hop", "hiphop", "rap", "trap", "drill", "grime", "boom bap", "phonk"
        ]),
        Entry(id: "urban", group: "urban", phrases: ["urban", "urban contemporary"]),
        Entry(id: "metal", group: "rock", phrases: [
            "metal", "heavy metal", "metalcore", "deathcore", "thrash", "doom", "grindcore", "djent"
        ]),
        Entry(id: "punk", group: "rock", phrases: ["punk", "pop punk", "hardcore", "post hardcore", "emo"]),
        Entry(id: "alternative", group: "rock", phrases: [
            "alternative", "alternativo", "alternativa", "indie", "grunge", "shoegaze", "britpop", "new wave"
        ]),
        Entry(id: "rock", group: "rock", phrases: [
            "rock", "rock and roll", "rock n roll", "rockabilly", "prog", "psychedelic", "surf"
        ]),
        Entry(id: "country", group: "country", phrases: ["country", "bluegrass", "honky tonk"]),
        Entry(id: "folk", group: "folk", phrases: [
            "folk", "singer songwriter", "cantautor", "americana", "acoustic", "folklore", "folclore", "chanson",
            "nueva cancion"
        ]),
        Entry(id: "jazz", group: "jazz", phrases: ["jazz", "swing", "bebop", "big band"]),
        Entry(id: "blues", group: "blues", phrases: ["blues"]),
        Entry(id: "classical", group: "classical", phrases: [
            "classical", "classique", "clasica", "neoclassical", "opera", "orchestral", "baroque", "symphony"
        ]),
        Entry(id: "easy-listening", group: "easy-listening", phrases: [
            "easy listening", "new age", "lounge", "relaxation", "meditation"
        ]),
        Entry(id: "pop", group: "pop", phrases: [
            "pop", "dance pop", "electropop", "synthpop", "synth pop", "teen pop", "europop",
            "adult contemporary", "variete", "schlager"
        ])
    ]

    private static let tokenizedTable: [(family: RadioGenreFamily, phrases: [[String]])] = table.map { entry in
        let family = RadioGenreFamily(id: entry.id, group: entry.group)
        return (family: family, phrases: entry.phrases.map { RadioGenreFamilies.tokens($0) })
    }

    /// Every family, by id. Stored genres are ids, so this is the fast path.
    static let byID: [String: RadioGenreFamily] = {
        var families: [String: RadioGenreFamily] = [:]
        for entry in table where families[entry.id] == nil {
            families[entry.id] = RadioGenreFamily(id: entry.id, group: entry.group)
        }
        return families
    }()

    /// The family a source's genre name belongs to, or nil when the name says
    /// nothing about the music ("Music", "Holiday", "Comedy").
    static func classify(_ name: String?) -> RadioGenreFamily? {
        guard let name else { return nil }
        if let known = byID[name] { return known }
        let words = tokens(name)
        guard !words.isEmpty else { return nil }
        if let known = byID[words.joined(separator: "-")] { return known }
        for entry in tokenizedTable where entry.phrases.contains(where: { containsPhrase(words, $0) }) {
            return entry.family
        }
        return nil
    }

    /// Votes from one source's list of genres or tags: the first counts the
    /// most, the rest less and less. Unknown names are skipped.
    static func votes(from names: [String], source: RadioGenreSource, limit: Int = 5) -> [RadioGenreVote] {
        var result: [RadioGenreVote] = []
        for name in names {
            guard result.count < limit, let family = classify(name) else { continue }
            let weight = source.weight / Double(result.count + 1)
            var vote = RadioGenreVote(family: family.id, weight: weight, source: source.rawValue)
            // Apple's and Deezer's names are the album's ("Salsa y Tropical"
            // for a bachata album): no subgenre from them.
            if source.namesSubgenres {
                vote.subgenre = RadioSubgenres.subgenre(of: name)
            }
            result.append(vote)
        }
        return result
    }

    /// The sources' verdict: the group with the most weight, then its most
    /// voted family. An umbrella answer ("Latin Music") only stands when no
    /// source was more precise. Ties go to the earliest vote.
    static func resolve(_ votes: [RadioGenreVote]) -> RadioGenreFamily? {
        var groups: [String] = []
        var groupWeight: [String: Double] = [:]
        var families: [String] = []
        var familyWeight: [String: Double] = [:]
        for vote in votes {
            guard let family = classify(vote.family), vote.weight > 0 else { continue }
            if groupWeight[family.group] == nil { groups.append(family.group) }
            groupWeight[family.group, default: 0] += vote.weight
            if familyWeight[family.id] == nil { families.append(family.id) }
            familyWeight[family.id, default: 0] += vote.weight
        }
        guard let group = best(groups, by: groupWeight) else { return nil }
        let members = families.compactMap { byID[$0] }.filter { $0.group == group }
        let precise = members.filter { !$0.isCoarse }.map(\.id)
        if let id = best(precise, by: familyWeight) { return byID[id] }
        return members.first
    }

    /// Families of different groups that sound alike: Latin trap is trap,
    /// reggaeton grew out of dancehall, Latin pop is pop. An audio model
    /// trained on one often names the other (it hears Bad Bunny as trap).
    private static let neighbourPairs: [Set<String>] = [
        ["latin-urban", "hip-hop"],
        ["latin-urban", "dancehall"],
        ["latin-urban", "r&b"],
        ["latin-pop", "pop"]
    ]

    /// Two different families of different groups that still sound alike.
    static func areNeighbours(_ lhs: RadioGenreFamily, _ rhs: RadioGenreFamily) -> Bool {
        let pair: Set<String> = [lhs.id, rhs.id]
        return lhs.id != rhs.id && neighbourPairs.contains(pair)
    }

    /// What was heard clashes with what the station assumed (latin-urban →
    /// tropical): both precise, different groups or siblings that don't
    /// blend, and not neighbours. A hearing that only refines (latin →
    /// tropical) or names a neighbour (latin-urban → hip-hop) doesn't.
    /// How many of the seed artist's other songs need a precise genre
    /// before they can tell whether the seed sounds like its artist.
    static let artistSongsToJudge = 3

    /// When MusicBrainz knows nothing about the artist, the artist's own
    /// songs stand in: the seed doesn't sound like its artist when at least
    /// two thirds of them with a precise genre are a jump away (a salsa
    /// song among reggaeton). An artist who mixes genres is not judged
    /// against. Nil when too few are known to tell.
    static func soundsUnlikeArtist(_ seed: String?, artistSongs: [String?]) -> Bool? {
        guard let seed = classify(seed), !seed.isCoarse else { return nil }
        let known = artistSongs.compactMap { classify($0) }.filter { !$0.isCoarse }
        guard known.count >= artistSongsToJudge else { return nil }
        let far = known.filter { distance(seed, $0) >= 2 }.count
        return far * 3 >= known.count * 2
    }

    /// How many of the pool's songs by a song's artists need a precise
    /// genre before they stand in for a song with none of its own.
    static let artistSongsToInfer = 2

    /// What a song with no precise genre of its own most likely is, from
    /// the families of the pool's other songs by any of its artists, guests
    /// included, each song once (Don Omar's two reggaetons say his "Danza
    /// Kuduro" is one too): a family of at least two of them and two thirds
    /// of them all. Nil when they mix genres or too few are known.
    static func fromArtistSongs(_ families: [String]) -> String? {
        var counts: [String: Int] = [:]
        for family in families {
            counts[family, default: 0] += 1
        }
        let ranked = counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
        guard let top = ranked.first, top.value >= artistSongsToInfer,
              top.value * 3 >= families.count * 2 else { return nil }
        return top.key
    }

    static func contradicts(_ assumed: String?, _ heard: String?) -> Bool {
        guard let assumed = classify(assumed ?? ""), let heard = classify(heard ?? ""),
              !assumed.isGeneric, !heard.isGeneric else { return false }
        return distance(assumed, heard) >= 2
    }

    /// Genres one step apart for a smooth transition between two songs in a
    /// row, beyond neighbours and blending siblings: tropical pop and
    /// romantic salsa sit next to Latin pop, Latin pop next to romantic
    /// reggaeton. Only for transitions: they never change a verdict.
    private static let bridgePairs: [Set<String>] = [
        ["tropical", "latin-pop"],
        ["latin-pop", "latin-urban"],
        ["tropical", "regional-mexican"],
        ["latin-pop", "regional-mexican"],
        ["pop", "r&b"],
        ["pop", "electronic"],
        ["pop", "rock"],
        ["pop", "alternative"],
        ["pop", "kpop"],
        ["pop", "jpop"],
        ["pop", "country"],
        ["country", "folk"],
        ["country", "rock"],
        ["folk", "alternative"],
        ["rock", "blues"],
        ["jazz", "blues"],
        ["r&b", "jazz"],
        ["african", "dancehall"],
        ["african", "r&b"]
    ]

    /// Steps between two genres for songs in a row: 0 the same, 1 close
    /// (blending siblings like rock and metal, a coarse answer, neighbours
    /// or bridges), 2 a jump (salsa to reggaeton, salsa to rock).
    static func distance(_ lhs: RadioGenreFamily, _ rhs: RadioGenreFamily) -> Int {
        guard let related = relation(lhs, rhs) else { return 1 }
        if related { return 0 }
        let pair: Set<String> = [lhs.id, rhs.id]
        if areNeighbours(lhs, rhs) || bridgePairs.contains(pair) { return 1 }
        return 2
    }

    /// `distance` from one song's genre to the next's; 0 when either is
    /// unknown (unknown never blocks).
    static func step(from previous: String?, to next: String?) -> Int {
        guard let previous = classify(previous), let next = classify(next) else { return 0 }
        return distance(previous, next)
    }

    /// Station genres whose bridges only smooth transitions: a tropical or
    /// regional-Mexican station is its tradition, and Latin pop next to it
    /// is another station (build 1062's Rechazame radio queued Maluma's
    /// "Según Quién"). Reggaeton and pop stations keep their bridges:
    /// pop-reggaeton crossovers are filed as either.
    static let strictStationFamilies: Set<String> = ["tropical", "regional-mexican"]

    /// How far a song's genre is from the station's, for keeping it in the
    /// station: `distance`, except that a strict station's bridges are a
    /// jump. 0 when either is unknown (unknown never blocks).
    static func stationStep(from target: String?, to genre: String?) -> Int {
        guard let target = classify(target), let genre = classify(genre) else { return 0 }
        let steps = distance(target, genre)
        let pair: Set<String> = [target.id, genre.id]
        if steps == 1, strictStationFamilies.contains(target.id), bridgePairs.contains(pair) {
            return 2
        }
        return steps
    }

    /// The neighbour of `family` inside `group`: hip-hop's in `latin` is
    /// latin-urban (a Latin album that sounds like trap is Latin trap).
    static func neighbour(of family: RadioGenreFamily, inGroup group: String) -> RadioGenreFamily? {
        for pair in neighbourPairs where pair.contains(family.id) {
            for id in pair where id != family.id {
                if let other = byID[id], other.group == group { return other }
            }
        }
        return nil
    }

    /// Whether two genres fit together: true when they are the same family,
    /// nil when one is too coarse to tell or both blend (rock and metal),
    /// false when they clash.
    static func relation(_ lhs: RadioGenreFamily, _ rhs: RadioGenreFamily) -> Bool? {
        if lhs.id == rhs.id { return true }
        guard lhs.group == rhs.group else { return false }
        if lhs.isGeneric || rhs.isGeneric || blendingGroups.contains(lhs.group) { return nil }
        return false
    }

    // MARK: - Helpers

    private static func best(_ keys: [String], by weight: [String: Double]) -> String? {
        var winner: String?
        var top = -Double.infinity
        for key in keys {
            let value = weight[key] ?? 0
            if value > top + 1e-9 {
                winner = key
                top = value
            }
        }
        return winner
    }

    static func tokens(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .lowercased()
            .split { !($0.isLetter || $0.isNumber) }
            .map(String.init)
    }

    private static func containsPhrase(_ words: [String], _ phrase: [String]) -> Bool {
        guard !phrase.isEmpty, phrase.count <= words.count else { return false }
        for start in 0...(words.count - phrase.count) where Array(words[start..<(start + phrase.count)]) == phrase {
            return true
        }
        return false
    }
}

/// What the sources have said about one song so far, kept on disk so a
/// later, richer lookup only asks the sources not yet asked.
struct RadioGenreReading: Codable, Equatable, Sendable {
    var votes: [RadioGenreVote] = []
    var tried: [String] = []
    /// Why a source gave no answer ("not found", "no tags", "HTTP 403"),
    /// for diagnostics. Optional so readings cached before it still decode.
    var notes: [String: String]?

    var family: RadioGenreFamily? { RadioGenreFamilies.resolve(votes) }

    /// What the song itself is, from per-song sources only.
    var songFamily: RadioGenreFamily? {
        RadioGenreFamilies.resolve(votes.filter { RadioGenreSource(rawValue: $0.source)?.isPerSong == true })
    }

    /// What its artist usually is (MusicBrainz artist genres and tags).
    var artistFamily: RadioGenreFamily? {
        RadioGenreFamilies.resolve(votes.filter { $0.source == RadioGenreSource.musicbrainz.rawValue })
    }

    /// What its album and artist say: every source but the per-song ones.
    var contextFamily: RadioGenreFamily? {
        RadioGenreFamilies.resolve(votes.filter { RadioGenreSource(rawValue: $0.source)?.isPerSong != true })
    }

    /// The song doesn't sound like its artist: a salsa song by a reggaeton
    /// artist. Its artist's neighbours are then the wrong company. Careful on
    /// purpose: only a genre jump counts (a neighbour such as trap for a
    /// reggaeton artist, or a bridge such as Latin pop for a bachata artist,
    /// is no surprise), and when any precise per-song answer still fits the
    /// artist (the model also hears some reggaeton), the song is not an
    /// outlier.
    var isOutlierForArtist: Bool {
        guard let heard = songFamily, let artist = artistFamily else { return false }
        // The song is what the verdict says: when the catalogues overrule
        // the model, or a vague hearing leaves it to every source.
        let song = verdict ?? heard
        guard RadioGenreFamilies.distance(song, artist) >= 2 else { return false }
        let perSong = votes
            .filter { RadioGenreSource(rawValue: $0.source)?.isPerSong == true }
            .compactMap { RadioGenreFamilies.classify($0.family) }
        return !perSong.contains { family in
            !family.isGeneric && Self.fits(family, artist)
        }
    }

    /// Same family, siblings that blend, neighbours or bridges: one step at
    /// most.
    private static func fits(_ family: RadioGenreFamily, _ artist: RadioGenreFamily) -> Bool {
        RadioGenreFamilies.distance(family, artist) <= 1
    }

    /// The song's subgenre inside its verdict family: what the song itself
    /// is (its recording's tags, then its sound), else what its artist
    /// plays when that fits the family (Prince Royce's "bachata" for a
    /// tropical song, never Bad Bunny's "reggaeton" for his salsa song).
    var subgenre: String? {
        guard let family = verdict, !family.isGeneric else { return nil }
        func named(by source: RadioGenreSource) -> String? {
            // The hearing names a subgenre only when it heard the song's
            // family: "African · Soukous · Son" is no son for a bachata.
            if source == .audio, answer(of: .audio)?.id != family.id { return nil }
            return votes
                .filter { $0.source == source.rawValue && RadioSubgenres.family(of: $0.subgenre) == family.id }
                .max { $0.weight < $1.weight }?.subgenre
        }
        if let tagged = named(by: .recording) { return tagged }
        return RadioSubgenres.choose(named: nil, heard: named(by: .audio), artist: named(by: .musicbrainz))
    }

    /// What the audio model heard agrees with the verdict (same family, or
    /// siblings that blend): the station's genre then comes from hearing the
    /// song, not only from catalogues.
    var hearingAgrees: Bool {
        guard let heard = answer(of: .audio), let verdict else { return false }
        return RadioGenreFamilies.distance(heard, verdict) == 0
    }

    /// The song's genre: what the song itself is when a per-song source
    /// knows it precisely (an album or artist must not outvote the song),
    /// otherwise every source's vote. When the song only sounds like a
    /// neighbour of what its album and artist say (trap on a reggaeton
    /// album), they are the more precise answer; when they only give an
    /// umbrella ("Latin Music"), the song's neighbour under it is. When only
    /// the audio model heard the song and Apple and Deezer each name the same
    /// precise genre, they win (see `overruledHearing`).
    var verdict: RadioGenreFamily? {
        guard let song = songFamily, !song.isGeneric else { return family }
        guard let context = contextFamily else { return song }
        if RadioGenreFamilies.areNeighbours(song, context) { return context }
        // Only an umbrella known ("Latin Music"): the song's neighbour in it.
        if context.isGeneric, let local = RadioGenreFamilies.neighbour(of: song, inGroup: context.group) {
            return local
        }
        if let catalogues = overruledHearing { return catalogues }
        return song
    }

    /// The genre Apple and Deezer agree on when it clashes with what only the
    /// audio model heard. A model mistake (it learned country from older
    /// records and hears today's country as pop rock) is likelier than both
    /// catalogues filing the album wrong. Not when the recording's own tags
    /// answered, nor when a catalogue is missing or only an umbrella
    /// ("Latin Music", as for BAILE INoLVIDABLE): then the hearing decides.
    /// Also Apple's genre when the model is only one step off and the
    /// artist's MusicBrainz tags agree with Apple (bachata heard as bolero
    /// and Latin pop: the model has no strong bachata style). A jump away
    /// from both is still the hearing's call (a salsa song by a reggaeton
    /// artist).
    var overruledHearing: RadioGenreFamily? { overrule?.family }

    /// The overruling genre and the source that agreed with Apple.
    private var overrule: (family: RadioGenreFamily, partner: RadioGenreSource)? {
        let perSong = votes.filter { RadioGenreSource(rawValue: $0.source)?.isPerSong == true }
        guard !perSong.isEmpty, perSong.allSatisfy({ $0.source == RadioGenreSource.audio.rawValue }),
              let heard = songFamily, !heard.isGeneric,
              let apple = answer(of: .apple), !apple.isCoarse else { return nil }
        if let deezer = answer(of: .deezer), deezer.id == apple.id,
           RadioGenreFamilies.relation(heard, apple) == false,
           !RadioGenreFamilies.areNeighbours(heard, apple) {
            return (family: apple, partner: .deezer)
        }
        if RadioGenreFamilies.distance(heard, apple) == 1, let artist = artistFamily,
           RadioGenreFamilies.distance(artist, apple) == 0 {
            return (family: apple, partner: .musicbrainz)
        }
        return nil
    }

    /// One source's own answer.
    func answer(of source: RadioGenreSource) -> RadioGenreFamily? {
        RadioGenreFamilies.resolve(votes.filter { $0.source == source.rawValue })
    }

    /// Every source asked, with its answer: "apple latin-urban · recording
    /// tropical · deezer no answer · musicbrainz latin-urban".
    var summary: String {
        let order = RadioGenreSource.allCases.map(\.rawValue)
        // Sources that failed for now (not asked yet, but with a note) show
        // too, so a missing answer is never silent.
        let failed = (notes ?? [:]).keys.filter { !tried.contains($0) && order.contains($0) }
        let listed = (tried + failed).sorted { (order.firstIndex(of: $0) ?? 0) < (order.firstIndex(of: $1) ?? 0) }
        guard !listed.isEmpty else { return "not asked yet" }
        let overruled = overrule
        return listed.map { source in
            if !tried.contains(source) {
                return "\(source) \(notes?[source] ?? "failed") (will retry)"
            }
            let answer = RadioGenreFamilies.resolve(votes.filter { $0.source == source })?.id
                ?? notes?[source] ?? "no answer"
            if source == RadioGenreSource.audio.rawValue, let overruled {
                let agreed = "apple and \(overruled.partner.rawValue) agree on \(overruled.family.id)"
                return "\(source) \(answer) (overruled: \(agreed))"
            }
            return "\(source) \(answer)"
        }.joined(separator: " · ")
    }

    /// Sources whose votes count in the verdict, in order of first vote.
    var sources: [String] {
        var seen: [String] = []
        for vote in votes where !seen.contains(vote.source) {
            seen.append(vote.source)
        }
        return seen
    }

    /// Nothing known yet, or only an umbrella answer ("Latin Music").
    var needsMore: Bool { family?.isCoarse ?? true }

    func hasTried(_ source: RadioGenreSource) -> Bool { tried.contains(source.rawValue) }

    /// A source that failed for now (offline, rate limit): not marked as
    /// asked, so the next lookup asks again, but the report says why.
    mutating func noteFailure(_ note: String?, for source: RadioGenreSource) {
        guard !hasTried(source) else { return }
        var known = notes ?? [:]
        known[source.rawValue] = note ?? "failed"
        notes = known
    }

    /// `note`: why the source had no answer, kept only while it has none.
    mutating func add(_ newVotes: [RadioGenreVote], from source: RadioGenreSource, note: String? = nil) {
        votes.removeAll { $0.source == source.rawValue }
        votes.append(contentsOf: newVotes)
        if !hasTried(source) { tried.append(source.rawValue) }
        var known = notes ?? [:]
        known[source.rawValue] = newVotes.isEmpty ? note : nil
        notes = known.isEmpty ? nil : known
    }
}

/// Which sources a lookup may ask over the network. Cached answers are
/// always read.
struct RadioGenreLookup: Equatable, Sendable {
    var apple: Bool
    var deezer: Bool
    var musicBrainz: Bool
    /// Ask Apple, Deezer and the per-song sources (recording, audio)
    /// together, then always the MusicBrainz artist too (to compare song and
    /// artist). For seeds, whose genre steers the whole station.
    var thorough: Bool
    /// MusicBrainz genres of the recording itself (two requests at one per
    /// second, so only for seeds).
    var recording = false
    /// The on-device audio model on a 30 s preview (about 0.5 MB, so only for
    /// seeds, and only when the user turned it on).
    var audio = false

    static let cacheOnly = RadioGenreLookup(apple: false, deezer: false, musicBrainz: false, thorough: false)
    /// Deezer only: cheap, for every song of a measurement run.
    static let light = RadioGenreLookup(apple: false, deezer: true, musicBrainz: false, thorough: false)
    /// Deezer, then Apple when Deezer is unsure. Apple is rate limited.
    static let standard = RadioGenreLookup(apple: true, deezer: true, musicBrainz: false, thorough: false)
    /// Apple and Deezer for a song about to play, even when its artist's
    /// tags already gave its reading a genre: the song's own catalogue entry
    /// beats its artist's tags (Manuel Turizo's "La Bachata").
    static let upcoming = RadioGenreLookup(apple: true, deezer: true, musicBrainz: false, thorough: true)
    /// Apple, Deezer, the recording and the audio together, then the artist.
    static let seed = RadioGenreLookup(
        apple: true, deezer: true, musicBrainz: true, thorough: true, recording: true, audio: true
    )

    func allows(_ source: RadioGenreSource) -> Bool {
        switch source {
        case .apple: return apple
        case .recording: return recording
        case .audio: return audio
        case .deezer: return deezer
        case .musicbrainz: return musicBrainz
        }
    }

    /// The sources to ask, in rounds. A normal lookup runs each round only
    /// while the answer is still missing or an umbrella: Deezer first
    /// (cheap), then Apple (rate limited), then MusicBrainz (one request per
    /// second and the slowest). A thorough lookup asks Apple, Deezer and the per-song
    /// sources together, then always the artist.
    func rounds(for reading: RadioGenreReading) -> [[RadioGenreSource]] {
        let untried = RadioGenreSource.allCases.filter { allows($0) && !reading.hasTried($0) }
        let deezer = untried.filter { $0 == .deezer }
        let apple = untried.filter { $0 == .apple }
        let perSong = untried.filter(\.isPerSong)
        let musicBrainz = untried.filter { $0 == .musicbrainz }
        let rounds = thorough ? [apple + deezer + perSong, musicBrainz] : [deezer, apple, perSong, musicBrainz]
        return rounds.filter { !$0.isEmpty }
    }
}
