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
}

/// From the model's 400 activations to the few styles it is sure about, and
/// from Discogs style names to the radio's genre vocabulary. Pure.
enum RadioStylePolicy {
    /// Below this, the model isn't sure of anything: no answer.
    static let minimumTop: Float = 0.08
    /// Other styles count only when they reach this share of the top one.
    static let relativeFloor: Float = 0.3
    static let maximumStyles = 3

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

    /// Everything the report needs from one preview's patches.
    static func hearing(rows: [[Float]], labels: [String], source: String) -> RadioStyleHearing {
        let mean = average(rows)
        return RadioStyleHearing(
            styles: confident(mean, labels: labels),
            top: Array(ranked(mean, labels: labels).prefix(5)),
            parts: parts(rows, labels: labels),
            source: source
        )
    }

    /// "top 5: Cloud Rap 0.42 · Trap 0.35 · … · by third: Cloud Rap / Trap /
    /// Salsa · from: Deezer preview of BAILE INoLVIDABLE — Bad Bunny (…)".
    static func details(_ hearing: RadioStyleHearing) -> String {
        var text = "top 5: \(describe(hearing.top))"
        if !hearing.parts.isEmpty {
            text += " · by third: " + hearing.parts.joined(separator: " / ")
        }
        if !hearing.source.isEmpty {
            text += " · from: " + hearing.source
        }
        return text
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
