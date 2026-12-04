import Foundation

/// Where an energy value came from.
enum RadioEnergySource: String, Codable, Sendable {
    /// On-device audio analysis of a downloaded file (iOS 27+).
    case analysis
    /// Deezer's per-track tempo and gain.
    case deezer
    /// MusicBrainz tags of the artist; only a rough guess.
    case tags
    /// Danceability and moods the audio model heard in the song.
    case audio
    /// The song's 30 s Deezer preview, heard by the audio model (moods) and
    /// measured (tempo, hits, loudness, brightness).
    case preview

    /// Values on the sound scale (moods and measures). The tempo scale
    /// (Deezer, tags, tempo analysis) reads a 95 BPM reggaeton as calm, so
    /// the two are never mixed in one station.
    var isSound: Bool { self == .audio || self == .preview }
}

/// The energy of one song: 0 = calm, 1 = intense.
struct RadioEnergyReading: Codable, Equatable, Sendable {
    let value: Double
    let bpm: Double?
    let source: RadioEnergySource
    /// How a heard value was made ("moods 0.62 · sound 117 BPM · …"), for
    /// the report. Optional: readings cached before it still decode.
    var detail: String?
}

/// Whether the station knows the energy it should keep.
enum RadioEnergyStatus: Sendable {
    /// Sources are still being asked.
    case measuring
    /// The seed, or its closest measured neighbours, has a known energy.
    case ready
    /// Nothing knew it so far; later measurements can still find it.
    case unavailable
}

/// Pure energy rules: how a reading is computed, the target the listener
/// asked for, and how far two consecutive songs may jump.
enum RadioEnergyPolicy {
    /// "Same energy" keeps songs within this distance of the target.
    static let tolerance = 0.15
    /// How far "Calmer" / "More energy" move the target.
    static let shiftStep = 0.25
    /// Fluency: the largest energy jump between two songs in a row.
    static let maxJump = 0.25
    /// Score lost per unit of distance beyond the tolerance.
    static let penaltyWeight = 0.8

    /// Tempo detectors often report half or double the real tempo; fold the
    /// value into a common 70–180 BPM octave so songs compare fairly.
    static func foldedBPM(_ bpm: Double) -> Double? {
        guard bpm.isFinite, bpm > 0 else { return nil }
        var value = bpm
        while value < 70 { value *= 2 }
        while value > 180 { value /= 2 }
        return value
    }

    /// Energy from tempo, refined by loudness when known. `gain` follows the
    /// ReplayGain convention: louder masters get a more negative gain.
    static func fromTempo(bpm: Double, gain: Double?) -> Double? {
        guard let folded = foldedBPM(bpm) else { return nil }
        let tempo = clamp((folded - 70) / 110)
        guard let gain, gain.isFinite, gain != 0 else { return tempo }
        let loudness = clamp((-gain - 4) / 10)
        return clamp(0.7 * tempo + 0.3 * loudness)
    }

    static let energeticTags = [
        "dance", "edm", "house", "techno", "trance", "drum and bass", "dubstep", "electro",
        "party", "reggaeton", "dembow", "trap", "hardcore", "metal", "punk", "hard rock", "upbeat"
    ]
    static let calmTags = [
        "ambient", "acoustic", "ballad", "bolero", "chill", "lo-fi", "lofi", "piano", "classical",
        "folk", "singer-songwriter", "sad", "slow", "soft", "downtempo", "jazz", "bossa nova"
    ]

    /// A rough guess from genre tags; nil when the tags do not lean either way.
    static func fromTags(_ tags: [String]) -> Double? {
        var energetic = 0
        var calm = 0
        for tag in tags.map({ $0.lowercased() }) {
            if energeticTags.contains(where: { tag.contains($0) }) { energetic += 1 }
            if calmTags.contains(where: { tag.contains($0) }) { calm += 1 }
        }
        if energetic > calm { return 0.75 }
        if calm > energetic { return 0.3 }
        return nil
    }

    /// The fewest measured neighbours that may stand in for an unmeasured seed.
    static let minimumNeighbours = 3

    /// When no source knows the seed, its closest measured neighbours (anchor
    /// and near songs) stand in: their median, so one odd song can't drag it.
    /// Nil with too few measurements.
    static func neighbourEstimate(_ values: [Double]) -> Double? {
        let known = values.filter(\.isFinite).sorted()
        guard known.count >= minimumNeighbours else { return nil }
        let middle = known.count / 2
        if known.count % 2 == 1 { return clamp(known[middle]) }
        return clamp((known[middle - 1] + known[middle]) / 2)
    }

    static func offset(for shift: RadioEnergyShift) -> Double {
        switch shift {
        case .calmer: return -shiftStep
        case .same: return 0
        case .more: return shiftStep
        }
    }

    static func target(seed: Double, shift: RadioEnergyShift) -> Double {
        clamp(seed + offset(for: shift))
    }

    /// Score lost by a candidate far from the target. Unknown energy is
    /// neutral: it is never punished for missing data.
    static func penalty(energy: Double?, target: Double?, tolerance limit: Double = tolerance) -> Double {
        guard let energy, let target else { return 0 }
        return max(abs(energy - target) - limit, 0) * penaltyWeight
    }

    /// The widest the tolerance for songs of the station's own genre may
    /// get, and how it gets there.
    static let genreToleranceCeiling = 0.35
    static let genreToleranceStep = 0.04
    /// Widen while more than this share of the genre's songs is outside…
    static let genreOutsideShare = 0.45
    /// …or fewer than this many are inside.
    static let genreInsideMinimum = 8
    /// Below this many measured songs of the genre, nothing to go by.
    static let genreToleranceSample = 4

    /// The tolerance for songs of the station's own genre. A seed whose
    /// energy is extreme for its genre (a bachata the model hears at 0.83)
    /// would otherwise push most of its genre out while songs of another
    /// genre at that energy fit: it widens 0.04 at a time, up to 0.35, while
    /// more than 45 % of the genre's measured songs fall outside or fewer
    /// than 8 are inside. Other genres keep the normal tolerance.
    static func genreTolerance(energies: [Double], target: Double?) -> Double {
        guard let target, energies.count >= genreToleranceSample else { return tolerance }
        var limit = tolerance
        while limit < genreToleranceCeiling - 0.000_001 {
            let outside = energies.filter { abs($0 - target) > limit + 0.000_001 }.count
            let inside = energies.count - outside
            let tooMany = Double(outside) > Double(energies.count) * genreOutsideShare
            guard tooMany || (inside < genreInsideMinimum && outside > 0) else { break }
            limit = min(limit + genreToleranceStep, genreToleranceCeiling)
        }
        return limit
    }

    /// How far a queued song's measured energy may be from the target
    /// before it leaves the queue: twice the tolerance, the station genre's
    /// widened tolerance when larger, and for the station's own subgenre the
    /// widest genre tolerance. A bachata station keeps its slower bachatas:
    /// build 1062 dropped "Por un Segundo" and "Dile al Amor" (0.50–0.52
    /// against 0.82) while it let Latin pop in.
    static func queueDropLimit(genreLimit: Double, inSubgenre: Bool) -> Double {
        let floor = inSubgenre ? genreToleranceCeiling : tolerance * 2
        return max(genreLimit, floor)
    }

    /// Fluency between two songs in a row. Unknown energy always passes.
    static func allowsJump(from previous: Double?, to next: Double?, limit: Double = maxJump) -> Bool {
        guard let previous, let next else { return true }
        return abs(next - previous) <= limit + 0.000_001
    }

    static func clamp(_ value: Double) -> Double {
        min(max(value, 0), 1)
    }
}
