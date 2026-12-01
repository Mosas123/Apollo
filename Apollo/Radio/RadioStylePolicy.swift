import Foundation

/// One Discogs style the audio model hears in a song ("Latin---Salsa"), with
/// its activation from 0 to 1, averaged over the song's patches.
struct RadioStyleScore: Codable, Equatable, Sendable {
    let label: String
    let score: Float
}

/// What the model heard in one preview: the votes, and what the report
/// shows to judge them.
struct RadioStyleHearing: Codable, Equatable, Sendable {
    /// The styles it is confident about (these vote).
    var styles: [RadioStyleScore]
    /// The five strongest styles, confident or not.
    var top: [RadioStyleScore]
    /// The strongest style in each third of the preview, in time order.
    var parts: [String]
    /// What was heard ("Deezer preview of BAILE INoLVIDABLE — Bad Bunny
    /// (3117395011)", "the song as it played, 95 s").
    var source: String
    /// Danceability and moods (0 to 1) by name, when the model has them.
    /// Optional: hearings cached before the mood heads still decode.
    var moods: [String: Double]?
    /// The moods of each part in `parts`, same order; nil when unknown.
    var partMoods: [[String: Double]]?
    /// Tempo, hits per second, loudness and brightness of the same audio.
    var sound: RadioSoundReading?
    /// The strongest styles (up to 12), confident or not: the song's sound
    /// profile, to tell subgenres apart between songs in a row.
    var profile: [RadioStyleScore]?
}

/// A playlist that might stand for a style (from Deezer's search).
struct RadioStylePlaylist: Equatable, Sendable {
    let id: Int
    let title: String
    let owner: String
    let tracks: Int
}

/// From the model's 400 activations to the few styles it is sure about, and
/// from Discogs style names to the radio's genre vocabulary. Pure.
enum RadioStylePolicy {
    /// Below this, the model isn't sure of anything: no answer.
    static let minimumTop: Float = 0.08
    /// Other styles count only when they reach this share of the top one.
    static let relativeFloor: Float = 0.3
    static let maximumStyles = 3
    /// A seed that doesn't sound like its artist gets songs of its heard
    /// style when the pool has fewer than this many of its genre.
    static let fillBelow = 10

    /// Discogs style names too short or ambiguous for the shared vocabulary.
    private static let aliases: [String: String] = ["Son": "son cubano"]

    /// What to search Deezer for when a genre's own name isn't a good query.
    private static let searchNames: [String: String] = [
        "latin-urban": "reggaeton",
        "regional-mexican": "regional mexicano",
        "kpop": "k-pop",
        "jpop": "j-pop"
    ]

    /// The mean of every style over the patches.
    static func average(_ rows: [[Float]]) -> [Float] {
        guard let width = rows.first?.count, width > 0 else { return [] }
        var sums = [Float](repeating: 0, count: width)
        for row in rows where row.count == width {
            for index in 0..<width {
                sums[index] += row[index]
            }
        }
        let count = Float(rows.filter { $0.count == width }.count)
        return sums.map { $0 / max(count, 1) }
    }

    /// Every style, strongest first.
    static func ranked(_ scores: [Float], labels: [String]) -> [RadioStyleScore] {
        var styles: [RadioStyleScore] = []
        for (label, score) in zip(labels, scores) {
            styles.append(RadioStyleScore(label: label, score: score))
        }
        return styles.sorted(by: ranksBefore)
    }

    /// The styles the model is confident about, strongest first: the top one
    /// when it reaches `minimumTop`, and up to two more that reach 30 % of it.
    static func confident(_ scores: [Float], labels: [String]) -> [RadioStyleScore] {
        let ordered = ranked(scores, labels: labels)
        guard let top = ordered.first, top.score >= minimumTop else { return [] }
        let threshold: Float = max(minimumTop, top.score * relativeFloor)
        let strong = ordered.filter { (style: RadioStyleScore) -> Bool in style.score >= threshold }
        return Array(strong.prefix(maximumStyles))
    }

    /// Higher score first; ties by label, so the order is stable.
    private static func ranksBefore(_ lhs: RadioStyleScore, _ rhs: RadioStyleScore) -> Bool {
        if lhs.score != rhs.score { return lhs.score > rhs.score }
        return lhs.label < rhs.label
    }

    /// The patches of each part, in time order; empty parts are skipped
    /// (one patch makes one part).
    static func partRanges(_ total: Int, count: Int = 3) -> [Range<Int>] {
        guard total > 0, count > 0 else { return [] }
        var ranges: [Range<Int>] = []
        for part in 0..<count {
            let lower = part * total / count
            let upper = (part + 1) * total / count
            if lower < upper { ranges.append(lower..<upper) }
        }
        return ranges
    }

    /// The strongest style of each part of the preview. `rows` are the
    /// patches' activations, in time order.
    static func parts(_ rows: [[Float]], labels: [String], count: Int = 3) -> [String] {
        var names: [String] = []
        for range in partRanges(rows.count, count: count) {
            let mean = average(Array(rows[range]))
            if let best = ranked(mean, labels: labels).first {
                names.append(style(of: best.label))
            }
        }
        return names
    }

    /// The moods of each part, as `parts` splits the patches.
    static func partMoods(_ rows: [[Float]], names: [String], count: Int = 3) -> [[String: Double]]? {
        var result: [[String: Double]] = []
        for range in partRanges(rows.count, count: count) {
            guard let partMood = moods(Array(rows[range]), names: names) else { return nil }
            result.append(partMood)
        }
        return result.isEmpty ? nil : result
    }

    /// Everything the report needs from one preview's patches. `moodRows`
    /// are the patches' mood probabilities, in `moodNames` order.
    static func hearing(
        rows: [[Float]],
        labels: [String],
        source: String,
        moodRows: [[Float]] = [],
        moodNames: [String] = []
    ) -> RadioStyleHearing {
        let mean = average(rows)
        let thirds = parts(rows, labels: labels)
        // Mood rows come from the same patches; only then do the parts line up.
        let thirdMoods = moodRows.count == rows.count ? partMoods(moodRows, names: moodNames) : nil
        let ordered = ranked(mean, labels: labels)
        return RadioStyleHearing(
            styles: confident(mean, labels: labels),
            top: Array(ordered.prefix(5)),
            parts: thirds,
            source: source,
            moods: moods(moodRows, names: moodNames),
            partMoods: thirdMoods?.count == thirds.count ? thirdMoods : nil,
            profile: Array(ordered.prefix(profileSize))
        )
    }

    static let profileSize = 12

    /// The song's sound profile by style label, for `RadioSoundMatch`; the
    /// top 5 for hearings cached before the profile.
    static func soundProfile(of hearing: RadioStyleHearing) -> [String: Double]? {
        let styles = hearing.profile ?? hearing.top
        guard !styles.isEmpty else { return nil }
        var result: [String: Double] = [:]
        for style in styles {
            result[style.label] = Double(style.score)
        }
        return result
    }

    /// The mean probability of each mood over the patches; nil when there
    /// are none or the names don't match the columns.
    static func moods(_ rows: [[Float]], names: [String]) -> [String: Double]? {
        let mean = average(rows)
        guard !names.isEmpty, mean.count == names.count else { return nil }
        var result: [String: Double] = [:]
        for (name, value) in zip(names, mean) {
            result[name] = Double(value)
        }
        return result
    }

    /// Energy (0 calm, 1 intense, the radio's scale) from what the model
    /// heard: danceability, party and aggression lift it, relaxed and sad
    /// lower it. Nil when any of those five is missing. A salsa (danceable
    /// 0.9, party 0.7) lands near 0.78, a ballad (relaxed 0.8, sad 0.6) near
    /// 0.14. A first guess, to tune with real reports.
    static func energy(fromMoods moods: [String: Double]) -> Double? {
        guard let danceable = moods["danceability"], let party = moods["party"],
              let aggressive = moods["aggressive"], let relaxed = moods["relaxed"],
              let sad = moods["sad"] else { return nil }
        let lift = 0.4 * danceable + 0.35 * party + 0.25 * aggressive
        let calm = 0.6 * relaxed + 0.4 * sad
        return min(max(0.5 + 0.6 * (lift - calm), 0), 1)
    }

    /// The moods that set the seed's energy: those of the parts that sound
    /// like the station's genre when only some do (BAILE INoLVIDABLE's salsa
    /// after a trap intro), otherwise the whole hearing's. `part` names the
    /// style of the parts used, nil for the whole.
    static func energyMoods(
        of hearing: RadioStyleHearing,
        family: String?
    ) -> (moods: [String: Double], part: String?)? {
        guard let whole = hearing.moods else { return nil }
        guard let family, let thirds = hearing.partMoods, thirds.count == hearing.parts.count else {
            return (moods: whole, part: nil)
        }
        var chosen: [[String: Double]] = []
        var names: [String] = []
        for (name, values) in zip(hearing.parts, thirds) where familyID(ofStyle: name) == family {
            chosen.append(values)
            if !names.contains(name) { names.append(name) }
        }
        guard !chosen.isEmpty, chosen.count < thirds.count else { return (moods: whole, part: nil) }
        return (moods: meanMoods(chosen), part: names.joined(separator: " / "))
    }

    private static func meanMoods(_ list: [[String: Double]]) -> [String: Double] {
        var sums: [String: Double] = [:]
        for entry in list {
            for (name, value) in entry {
                sums[name, default: 0] += value
            }
        }
        return sums.mapValues { $0 / Double(max(list.count, 1)) }
    }

    /// The genre of a style name as the report shows it ("Salsa").
    private static func familyID(ofStyle name: String) -> String? {
        RadioGenreFamilies.classify(aliases[name] ?? name)?.id
    }

    /// The style to look for when a seed needs company of its genre: the
    /// strongest heard style of that genre, or the genre itself when the
    /// model heard none of it (the catalogues said country, the model pop
    /// rock: look for "country"). Nil for an umbrella ("latin").
    static func fillStyle(for hearing: RadioStyleHearing, family: String) -> String? {
        for heard in hearing.styles + hearing.top
        where RadioGenreFamilies.classify(genreName(for: heard.label))?.id == family {
            return style(of: heard.label)
        }
        guard let known = RadioGenreFamilies.byID[family], !known.isCoarse else { return nil }
        return searchNames[family] ?? family.replacingOccurrences(of: "-", with: " ")
    }

    /// "danceability 0.82 · party 0.61 · happy 0.40 · relaxed 0.12 · sad
    /// 0.10 · aggressive 0.05", strongest first.
    static func describeMoods(_ moods: [String: Double]) -> String {
        moods.sorted { lhs, rhs in lhs.value == rhs.value ? lhs.key < rhs.key : lhs.value > rhs.value }
            .map { "\($0.key) \(String(format: "%.2f", $0.value))" }
            .joined(separator: " · ")
    }

    /// "top 5: Cloud Rap 0.42 · Trap 0.35 · … · by third: Cloud Rap / Trap /
    /// Salsa · from: Deezer preview of BAILE INoLVIDABLE — Bad Bunny (…)".
    static func details(_ hearing: RadioStyleHearing) -> String {
        var text = "top 5: \(describe(hearing.top))"
        if !hearing.parts.isEmpty {
            text += " · by third: " + hearing.parts.joined(separator: " / ")
        }
        if let moods = hearing.moods, !moods.isEmpty {
            text += " · moods: " + describeMoods(moods)
            if let heardEnergy = energy(fromMoods: moods) {
                text += " → energy " + String(format: "%.2f", heardEnergy)
            }
        }
        if let sound = hearing.sound {
            text += " · sound: " + RadioSoundPolicy.describe(sound)
        }
        if !hearing.source.isEmpty {
            text += " · from: " + hearing.source
        }
        return text
    }

    /// A song's energy from what was heard: the moods (of the parts that
    /// sound like `family`, when only some do) and the sound measures.
    /// `part` names the parts used, nil for the whole.
    static func songEnergy(of hearing: RadioStyleHearing, family: String?) -> (value: Double, part: String?)? {
        let chosen = energyMoods(of: hearing, family: family)
        let moodEnergy = chosen.flatMap { energy(fromMoods: $0.moods) }
        guard let value = RadioSoundPolicy.combined(moods: moodEnergy, sound: hearing.sound?.energy) else {
            return nil
        }
        return (value: value, part: moodEnergy == nil ? nil : chosen?.part)
    }

    /// Which playlist stands for a style: editorial ones first (their owner
    /// is Deezer), then the ones whose title names the style, then the
    /// largest; at least 20 songs. Ties keep the search's order.
    static func bestPlaylist(_ playlists: [RadioStylePlaylist], style: String) -> RadioStylePlaylist? {
        let wanted = fold(style)
        func rank(_ playlist: RadioStylePlaylist) -> Int {
            let editorial = fold(playlist.owner).contains("deezer") ? 1 : 0
            let named = fold(playlist.title).contains(wanted) ? 1 : 0
            return editorial * 1_000_000 + named * 100_000 + min(playlist.tracks, 99_999)
        }
        return playlists.filter { $0.tracks >= 20 }.max { lhs, rhs in rank(lhs) < rank(rhs) }
    }

    private static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    /// "Latin---Salsa" → "Salsa".
    static func style(of label: String) -> String {
        guard let range = label.range(of: "---") else { return label }
        return String(label[range.upperBound...])
    }

    /// "Latin---Salsa" → "Latin".
    static func parent(of label: String) -> String {
        guard let range = label.range(of: "---") else { return label }
        return String(label[..<range.lowerBound])
    }

    /// The name the genre vocabulary understands: the style, or its parent
    /// genre when the style is unknown there ("Latin---Tango" → "Latin").
    static func genreName(for label: String) -> String {
        let styleName = style(of: label)
        let name = aliases[styleName] ?? styleName
        return RadioGenreFamilies.classify(name) == nil ? parent(of: label) : name
    }

    /// How close a style of a clashing family may come to the strongest one
    /// before the hearing is a close call.
    static let closeCallMargin: Float = 0.08

    /// The strongest style and the strongest one of a family that clashes
    /// with it, when they are within `closeCallMargin` (Dile al Amor: Bolero
    /// 0.65, Reggaeton 0.63). Styles of one family (salsa, cumbia) or of
    /// siblings that blend (alternative and pop rock) are no rivals.
    static func closeCall(_ styles: [RadioStyleScore]) -> (top: RadioStyleScore, rival: RadioStyleScore)? {
        let ordered = styles.sorted(by: ranksBefore)
        guard let top = ordered.first,
              let topFamily = RadioGenreFamilies.classify(genreName(for: top.label)) else { return nil }
        for style in ordered.dropFirst() {
            guard top.score - style.score <= closeCallMargin + 0.000_001 else { break }
            guard let family = RadioGenreFamilies.classify(genreName(for: style.label)) else { continue }
            if RadioGenreFamilies.relation(topFamily, family) == false {
                return (top: top, rival: style)
            }
        }
        return nil
    }

    /// Votes for the genre chain, strongest style first. None for a close
    /// call: the model can't tell, so the catalogues decide.
    static func votes(_ styles: [RadioStyleScore]) -> [RadioGenreVote] {
        guard closeCall(styles) == nil else { return [] }
        return RadioGenreFamilies.votes(from: styles.map { genreName(for: $0.label) }, source: .audio)
    }

    /// The audio answer's note in the report: what it heard, or why it
    /// doesn't vote ("unsure: Bolero 0.65 vs Reggaeton 0.63").
    static func note(_ styles: [RadioStyleScore]) -> String {
        guard let call = closeCall(styles) else { return describe(styles) }
        let top = "\(style(of: call.top.label)) \(String(format: "%.2f", Double(call.top.score)))"
        let rival = "\(style(of: call.rival.label)) \(String(format: "%.2f", Double(call.rival.score)))"
        return "unsure: \(top) vs \(rival)"
    }

    /// "Salsa 0.62 · Son Montuno 0.18".
    static func describe(_ styles: [RadioStyleScore]) -> String {
        guard !styles.isEmpty else { return "unsure" }
        return styles
            .map { "\(style(of: $0.label)) \(String(format: "%.2f", Double($0.score)))" }
            .joined(separator: " · ")
    }
}
