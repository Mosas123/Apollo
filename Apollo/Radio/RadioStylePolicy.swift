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

    /// The strongest style of each part of the preview. `rows` are the
    /// patches' activations, in time order.
    static func parts(_ rows: [[Float]], labels: [String], count: Int = 3) -> [String] {
        guard !rows.isEmpty, count > 0 else { return [] }
        var names: [String] = []
        for part in 0..<count {
            let lower = part * rows.count / count
            let upper = (part + 1) * rows.count / count
            guard lower < upper else { continue }
            let mean = average(Array(rows[lower..<upper]))
            if let best = ranked(mean, labels: labels).first {
                names.append(style(of: best.label))
            }
        }
        return names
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
        return RadioStyleHearing(
            styles: confident(mean, labels: labels),
            top: Array(ranked(mean, labels: labels).prefix(5)),
            parts: parts(rows, labels: labels),
            source: source,
            moods: moods(moodRows, names: moodNames)
        )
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
        if !hearing.source.isEmpty {
            text += " · from: " + hearing.source
        }
        return text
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

    /// Votes for the genre chain, strongest style first.
    static func votes(_ styles: [RadioStyleScore]) -> [RadioGenreVote] {
        RadioGenreFamilies.votes(from: styles.map { genreName(for: $0.label) }, source: .audio)
    }

    /// "Salsa 0.62 · Son Montuno 0.18".
    static func describe(_ styles: [RadioStyleScore]) -> String {
        guard !styles.isEmpty else { return "unsure" }
        return styles
            .map { "\(style(of: $0.label)) \(String(format: "%.2f", Double($0.score)))" }
            .joined(separator: " · ")
    }
}
