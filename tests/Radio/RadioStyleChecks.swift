import Foundation

/// The audio style model's pure parts: the mel front end (against the NumPy
/// port that CI checks against Essentia), resampling, and turning the
/// model's Discogs styles into the radio's genre votes.
@main
struct RadioStyleChecks {
    static func main() {
        bandEdgesMatchTheReference()
        filterBankIsNormalized()
        frontEndMatchesTheReference()
        framingAndPatches()
        resampling()
        confidentStyles()
        discogsLabelsBecomeGenres()
        print("RadioStyleChecks passed")
    }

    static func bandEdgesMatchTheReference() {
        let edges = RadioStyleFrontEnd.bandEdges()
        precondition(edges.count == RadioStyleFrontEnd.bands + 2)
        for (index, expected) in RadioStyleFixture.edges {
            precondition(abs(edges[index] - expected) < 1e-3, "band edge \(index): \(edges[index]) vs \(expected)")
        }
        precondition(abs(RadioStyleFrontEnd.melToHz(RadioStyleFrontEnd.hzToMel(3000)) - 3000) < 1e-6)
        precondition(abs(RadioStyleFrontEnd.hzToMel(500) - 7.5) < 1e-9, "linear below 1 kHz")
    }

    /// Every triangle is divided by its half width ("unit_tri").
    static func filterBankIsNormalized() {
        let bank = RadioStyleFrontEnd.filterBank
        let bins = RadioStyleFrontEnd.bins
        let bands = RadioStyleFrontEnd.bands
        precondition(bank.count == bins * bands)
        let edges = RadioStyleFrontEnd.bandEdges()
        let binWidth: Double = 8000 / Double(bins - 1)
        for band in [10, 48, 95] {
            var area: Double = 0
            for bin in 0..<bins {
                area += Double(bank[bin * bands + band]) * binWidth
            }
            let halfWidth = (edges[band + 2] - edges[band]) / 2
            // The sampled triangle's area times its height (1 / halfWidth)
            // comes close to 1 when the band spans several bins.
            precondition(abs(area - 1) < 0.15, "band \(band) area \(area), half width \(halfWidth)")
        }
    }

    static func frontEndMatchesTheReference() {
        let signal = RadioStyleFrontEnd.syntheticSignal()
        let mel = RadioStyleFrontEnd.melFrames(signal)
        let bands = RadioStyleFrontEnd.bands
        precondition(mel.count == RadioStyleFixture.frameCount * bands, "frames: \(mel.count / bands)")
        var worst: Float = 0
        for (frame, expected) in RadioStyleFixture.frames {
            precondition(expected.count == bands)
            for band in 0..<bands {
                worst = max(worst, abs(mel[frame * bands + band] - expected[band]))
            }
        }
        print("front end: max |Swift - reference| = \(worst)")
        precondition(worst < 2e-3, "the front end drifted from Essentia's")
        precondition(RadioStyleFrontEnd.patches(mel).count == RadioStyleFixture.patchCount)
    }

    static func framingAndPatches() {
        precondition(RadioStyleFrontEnd.frameCount(samples: 0) == 0)
        precondition(RadioStyleFrontEnd.frameCount(samples: 512) == 3, "centres at 0, 256 and 512")
        precondition(RadioStyleFrontEnd.frameCount(samples: 513) == 4)
        // A 30 s preview: 1876 frames, 29 patches.
        let frames = RadioStyleFrontEnd.frameCount(samples: 16000 * 30)
        precondition(frames == 1876)
        let mel = [Float](repeating: 0, count: frames * RadioStyleFrontEnd.bands)
        let patches = RadioStyleFrontEnd.patches(mel)
        precondition(patches.count == 29)
        precondition(patches.allSatisfy { $0.count == 128 * 96 })
        precondition(RadioStyleFrontEnd.patches([Float](repeating: 0, count: 127 * 96)).isEmpty, "too short: none")
        precondition(RadioStyleFrontEnd.melFrames([]).isEmpty)
    }

    static func resampling() {
        // Stereo 44.1 kHz with opposite channels mixes down to silence.
        let left: [Float] = (0..<44100).map { (index: Int) -> Float in Float(sin(Double(index) * 0.05)) }
        let right = left.map { -$0 }
        let silent = RadioStyleFrontEnd.monoSignal(channels: [left, right], sampleRate: 44100)
        precondition(silent.count == 16000)
        precondition(silent.allSatisfy { abs($0) < 1e-6 })

        // A ramp stays a ramp at the new rate.
        let ramp: [Float] = (0..<48000).map { (index: Int) -> Float in Float(index) }
        let resampled = RadioStyleFrontEnd.monoSignal(channels: [ramp], sampleRate: 48000)
        precondition(resampled.count == 16000)
        let early: Float = resampled[100]
        let late: Float = resampled[15999]
        precondition(abs(early - 300) < 1e-3, "sample 100 sits at input 300")
        precondition(abs(late - 47997) < 1e-2, "the last sample sits at input 47997")

        let native = RadioStyleFrontEnd.monoSignal(channels: [[1, 2, 3]], sampleRate: 16000)
        precondition(native == [1, 2, 3], "16 kHz mono passes through")
        precondition(RadioStyleFrontEnd.monoSignal(channels: [], sampleRate: 44100).isEmpty)
    }

    static func confidentStyles() {
        let labels = ["Latin---Salsa", "Latin---Reggaeton", "Latin---Son Montuno", "Pop---Ballad", "Rock---Punk"]
        let salsa: [Float] = [0.6, 0.1, 0.2, 0.05, 0.01]
        let picked = RadioStylePolicy.confident(salsa, labels: labels)
        precondition(picked.map(\.label) == ["Latin---Salsa", "Latin---Son Montuno"],
                     "reggaeton at 0.1 is under 30 % of salsa's 0.6")
        precondition(RadioStylePolicy.describe(picked) == "Salsa 0.60 · Son Montuno 0.20")

        let unsure: [Float] = [0.05, 0.04, 0.03, 0.02, 0.01]
        precondition(RadioStylePolicy.confident(unsure, labels: labels).isEmpty, "nothing reaches 0.08")
        precondition(RadioStylePolicy.describe([]) == "unsure")

        let even: [Float] = [0.3, 0.3, 0.3, 0.3, 0.3]
        precondition(RadioStylePolicy.confident(even, labels: labels).count == 3, "at most three styles")

        let rows: [[Float]] = [[0.2, 0.4], [0.4, 0]]
        let mean = RadioStylePolicy.average(rows)
        let first: Float = mean[0]
        let second: Float = mean[1]
        precondition(abs(first - 0.3) < 1e-6)
        precondition(abs(second - 0.2) < 1e-6)
        precondition(RadioStylePolicy.average([]).isEmpty)
    }

    /// Discogs styles map onto the shared vocabulary; unknown styles fall
    /// back to their parent genre.
    static func discogsLabelsBecomeGenres() {
        let expected: [String: String] = [
            "Latin---Salsa": "tropical",
            "Latin---Son Montuno": "tropical",
            "Latin---Son": "tropical",
            "Latin---Guaracha": "tropical",
            "Latin---Cumbia": "tropical",
            "Latin---Reggaeton": "latin-urban",
            "Latin---Ranchera": "regional-mexican",
            "Latin---Bolero": "latin-pop",
            "Latin---Bossanova": "brazilian",
            "Latin---Tango": "latin",
            "Reggae---Dancehall": "dancehall",
            "Reggae---Roots Reggae": "reggae",
            "Hip Hop---Trap": "hip-hop",
            "Hip Hop---RnB/Swing": "r&b",
            "Funk / Soul---Contemporary R&B": "r&b",
            "Electronic---House": "electronic",
            "Rock---Punk": "punk"
        ]
        for (label, family) in expected {
            let name = RadioStylePolicy.genreName(for: label)
            let found = RadioGenreFamilies.classify(name)?.id
            precondition(found == family, "\(label) → \(name) → \(found ?? "nil"), expected \(family)")
        }
        precondition(RadioStylePolicy.style(of: "Latin---Salsa") == "Salsa")
        precondition(RadioStylePolicy.parent(of: "Latin---Salsa") == "Latin")
        precondition(RadioStylePolicy.style(of: "Unknown") == "Unknown")

        let styles = [
            RadioStyleScore(label: "Latin---Salsa", score: 0.6),
            RadioStyleScore(label: "Latin---Son Montuno", score: 0.2)
        ]
        let votes = RadioStylePolicy.votes(styles)
        precondition(votes.count == 2 && votes.allSatisfy { $0.source == "audio" && $0.family == "tropical" })
        precondition(votes[0].weight > votes[1].weight, "the strongest style counts the most")
    }
}
