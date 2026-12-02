import Foundation

/// A finer genre inside a family: bachata and salsa inside tropical,
/// reggaeton and dembow inside Latin urban. Salsa after bachata is the same
/// family, but not the same station; keeping the subgenre is what makes a
/// bachata station sound like one.
///
/// Only families whose members sound clearly apart, and whose names
/// sources use consistently, have subgenres. Latin pop's "balada" and
/// "bolero", or rock's many styles, are left to the family and the heard
/// sound profile.
enum RadioSubgenres {
    private struct Entry {
        let id: String
        let family: String
        let phrases: [String]
    }

    /// Checked in order, so compound names come before the words inside
    /// them ("latin trap" before "trap", "deep house" before "house").
    /// Phrases match whole words, as for families.
    private static let table: [Entry] = [
        // Tropical
        Entry(id: "bachata", family: "tropical", phrases: ["bachata"]),
        Entry(id: "merengue", family: "tropical", phrases: ["merengue"]),
        Entry(id: "salsa", family: "tropical", phrases: ["salsa", "descarga", "boogaloo", "timba", "guaguanco"]),
        Entry(id: "son", family: "tropical", phrases: [
            "son cubano", "son montuno", "guaracha", "guajira", "mambo", "cha cha", "pachanga", "charanga",
            "rumba", "cubano", "afro cuban"
        ]),
        Entry(id: "cumbia", family: "tropical", phrases: ["cumbia", "porro"]),
        Entry(id: "vallenato", family: "tropical", phrases: ["vallenato"]),
        // Latin urban
        Entry(id: "dembow", family: "latin-urban", phrases: ["dembow"]),
        Entry(id: "latin-trap", family: "latin-urban", phrases: [
            "latin trap", "trap latino", "trap en espanol", "latin rap", "rap latino", "rap en espanol",
            "latin hip hop"
        ]),
        Entry(id: "reggaeton", family: "latin-urban", phrases: ["reggaeton", "regueton", "perreo", "neoperreo"]),
        // Regional Mexican
        Entry(id: "corridos", family: "regional-mexican", phrases: ["corridos", "corrido"]),
        Entry(id: "banda", family: "regional-mexican", phrases: ["banda", "duranguense"]),
        Entry(id: "norteno", family: "regional-mexican", phrases: ["norteno", "tejano", "grupero"]),
        Entry(id: "mariachi", family: "regional-mexican", phrases: ["mariachi", "ranchera"]),
        Entry(id: "sierreno", family: "regional-mexican", phrases: ["sierreno"]),
        // Brazilian
        Entry(id: "bossa-nova", family: "brazilian", phrases: ["bossa nova", "bossanova", "bossa"]),
        Entry(id: "funk-carioca", family: "brazilian", phrases: [
            "funk carioca", "funk brasileiro", "funk brasileno", "baile funk"
        ]),
        Entry(id: "sertanejo", family: "brazilian", phrases: ["sertanejo"]),
        Entry(id: "samba", family: "brazilian", phrases: ["samba", "pagode", "batucada"]),
        Entry(id: "forro", family: "brazilian", phrases: ["forro", "baiao", "piseiro"]),
        Entry(id: "mpb", family: "brazilian", phrases: ["mpb"]),
        // Hip-hop
        Entry(id: "drill", family: "hip-hop", phrases: ["drill"]),
        Entry(id: "boom-bap", family: "hip-hop", phrases: ["boom bap", "jazzy hip hop"]),
        Entry(id: "trap", family: "hip-hop", phrases: ["trap", "cloud rap", "phonk"]),
        // Reggae
        Entry(id: "ska", family: "reggae", phrases: ["ska", "rocksteady"]),
        Entry(id: "dub", family: "reggae", phrases: ["dub"]),
        Entry(id: "roots-reggae", family: "reggae", phrases: ["roots reggae", "lovers rock"]),
        // Electronic
        Entry(id: "house", family: "electronic", phrases: [
            "deep house", "tech house", "progressive house", "electro house", "tropical house", "afro house",
            "latin house", "house"
        ]),
        Entry(id: "techno", family: "electronic", phrases: ["techno"]),
        Entry(id: "trance", family: "electronic", phrases: ["trance", "psytrance"]),
        Entry(id: "drum-and-bass", family: "electronic", phrases: [
            "drum and bass", "drum n bass", "dnb", "jungle", "liquid funk"
        ]),
        Entry(id: "dubstep", family: "electronic", phrases: ["dubstep", "brostep"]),
        Entry(id: "ambient", family: "electronic", phrases: ["ambient", "downtempo", "chillout"]),
        Entry(id: "disco", family: "electronic", phrases: ["nu disco", "disco"]),
        Entry(id: "synthwave", family: "electronic", phrases: ["synthwave", "retrowave", "darksynth"])
    ]

    /// Subgenres the audio model has no style for (its 400 Discogs styles
    /// have no bachata, dembow, Latin trap, corridos, banda, sierreño, Brazilian
    /// funk, sertanejo or drill). The sound can neither confirm nor deny
    /// them, so an artist's tag naming one beats what the sound suggests
    /// (a bachata heard as "Son" is still a bachata).
    static let unheard: Set<String> = [
        "bachata", "dembow", "latin-trap", "corridos", "banda", "sierreno", "funk-carioca", "sertanejo", "drill"
    ]

    /// A song's subgenre from what its sources named, what its sound points
    /// to and what its artist's tags fit: named first; then the artist's
    /// when the model can't hear it; then the sound; then the artist's.
    static func choose(named: String?, heard: String?, artist: String?) -> String? {
        if let named { return named }
        if let artist, unheard.contains(artist) { return artist }
        return heard ?? artist
    }

    private static let tokenizedTable: [(entry: Entry, phrases: [[String]])] = table.map { entry in
        (entry: entry, phrases: entry.phrases.map { RadioGenreFamilies.tokens($0) })
    }

    private static let familyByID: [String: String] = {
        var families: [String: String] = [:]
        for entry in table where families[entry.id] == nil {
            families[entry.id] = entry.family
        }
        return families
    }()

    /// The family a subgenre belongs to ("bachata" → "tropical").
    static func family(of subgenre: String?) -> String? {
        subgenre.flatMap { familyByID[$0] }
    }

    /// The subgenre a genre or tag name names, when it also classifies into
    /// that subgenre's family ("Latin Trap" → latin-trap; "trap" → trap, a
    /// hip-hop subgenre, never Latin urban's).
    static func subgenre(of name: String?) -> String? {
        guard let name else { return nil }
        if familyByID[name] != nil { return name }
        let words = RadioGenreFamilies.tokens(name)
        guard !words.isEmpty,
              let family = RadioGenreFamilies.classify(name)?.id else { return nil }
        for item in tokenizedTable where item.entry.family == family {
            if item.phrases.contains(where: { contains(words, $0) }) {
                return item.entry.id
            }
        }
        return nil
    }

    /// Every subgenre a list of tags names, first mention first, no repeats.
    static func subgenres(in names: [String]) -> [String] {
        var seen: [String] = []
        for name in names {
            guard let found = subgenre(of: name), !seen.contains(found) else { continue }
            seen.append(found)
        }
        return seen
    }

    /// The weakest heard style that may name a song's subgenre.
    static let minimumScore = 0.08

    /// The subgenre a heard song's sound profile points to inside `family`:
    /// its strongest Discogs style that names a subgenre of that family, if
    /// that style scored at least `minimumScore` ("Latin---Salsa" 0.4 →
    /// salsa). Only when the strongest style of all is of that family: a
    /// bachata heard as "African 0.21 · Son 0.08" is no son. Nil for a family
    /// without subgenres, or when no style fits (the model has no bachata
    /// style).
    static func subgenre(fromSound profile: [String: Double]?, family: String?) -> String? {
        guard let profile, let family else { return nil }
        let ordered = profile.sorted { $0.value > $1.value || ($0.value == $1.value && $0.key < $1.key) }
        guard let top = ordered.first,
              RadioGenreFamilies.classify(styleName(top.key))?.id == family else { return nil }
        for (label, score) in ordered where score >= minimumScore {
            if let found = subgenre(of: styleName(label)), familyByID[found] == family {
                return found
            }
        }
        return nil
    }

    /// "Latin---Salsa" → "Salsa"; Discogs' "Son" is Cuban son (the word
    /// alone is too common to classify).
    private static func styleName(_ label: String) -> String {
        let style = label.components(separatedBy: "---").last ?? label
        return style == "Son" ? "son cubano" : style
    }

    /// The first of an artist's subgenres that fits the song's family (Prince
    /// Royce's "bachata" for a tropical song; Bad Bunny's "reggaeton" never
    /// for his salsa song). When the song's family is unknown or only an
    /// umbrella, the artist's first subgenre of that umbrella's group, or
    /// any, stands in.
    static func fromArtist(_ subgenres: [String], songFamily: String?) -> String? {
        let family = RadioGenreFamilies.classify(songFamily)
        if let family, !family.isCoarse {
            return subgenres.first { familyByID[$0] == family.id }
        }
        if let group = family?.group {
            return subgenres.first { RadioGenreFamilies.classify(familyByID[$0])?.group == group }
        }
        return subgenres.first
    }

    private static func contains(_ words: [String], _ phrase: [String]) -> Bool {
        guard !phrase.isEmpty, phrase.count <= words.count else { return false }
        for start in 0...(words.count - phrase.count) where Array(words[start..<(start + phrase.count)]) == phrase {
            return true
        }
        return false
    }
}
