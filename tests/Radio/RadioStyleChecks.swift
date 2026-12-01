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
        streamingResampling()
        confidentStyles()
        hearingByThirds()
        moodsBecomeEnergy()
        energyFromTheHeardPart()
        stylePlaylists()
        fillStyles()
        soundMeasures()
        discogsLabelsBecomeGenres()
        closeCalls()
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

    /// ApoloEngine hands its audio over buffer by buffer: resampling the
    /// pieces must give the same samples as resampling the whole song.
    static func streamingResampling() {
        let frames = 44100
        let left: [Float] = (0..<frames).map { (index: Int) -> Float in Float(sin(Double(index) * 0.031)) }
        let right: [Float] = (0..<frames).map { (index: Int) -> Float in Float(cos(Double(index) * 0.007)) }
        let whole = RadioStyleFrontEnd.monoSignal(channels: [left, right], sampleRate: 44100)

        var interleaved = [Float](repeating: 0, count: frames * 2)
        for index in 0..<frames {
            interleaved[index * 2] = left[index]
            interleaved[index * 2 + 1] = right[index]
        }
        var resampler = RadioStreamResampler(sourceRate: 44100)
        var output = [Float](repeating: 0, count: whole.count + 8)
        var written = 0
        var start = 0
        for size in [1000, 4096, 333, 1, 20_000] where start < frames {
            let end = min(start + size, frames)
            interleaved.withUnsafeBufferPointer { all in
                let piece = UnsafeBufferPointer(rebasing: all[(start * 2)..<(end * 2)])
                output.withUnsafeMutableBufferPointer { out in
                    guard let base = out.baseAddress else { return }
                    written += resampler.append(piece, channels: 2, into: base + written, capacity: out.count - written)
                }
            }
            start = end
        }
        if start < frames {
            interleaved.withUnsafeBufferPointer { all in
                let piece = UnsafeBufferPointer(rebasing: all[(start * 2)..<(frames * 2)])
                output.withUnsafeMutableBufferPointer { out in
                    guard let base = out.baseAddress else { return }
                    written += resampler.append(piece, channels: 2, into: base + written, capacity: out.count - written)
                }
            }
        }
        precondition(written == whole.count || written == whole.count - 1, "written \(written) of \(whole.count)")
        var worst: Float = 0
        for index in 0..<written {
            worst = max(worst, abs(output[index] - whole[index]))
        }
        precondition(worst < 1e-6, "pieces drift from the whole: \(worst)")

        // A full buffer stops cleanly.
        var limited = RadioStreamResampler(sourceRate: 48000)
        let mono = [Float](repeating: 0.5, count: 4800)
        var small = [Float](repeating: 0, count: 100)
        let filled = mono.withUnsafeBufferPointer { input in
            small.withUnsafeMutableBufferPointer { out -> Int in
                guard let base = out.baseAddress else { return 0 }
                return limited.append(input, channels: 1, into: base, capacity: 100)
            }
        }
        precondition(filled == 100 && small.allSatisfy { $0 == 0.5 })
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

    /// The report shows the top 5 and the strongest style in each third, so
    /// a preview that starts with an intro can be told from a wrong guess.
    static func hearingByThirds() {
        let labels = ["Hip Hop---Cloud Rap", "Latin---Salsa", "Hip Hop---Trap"]
        let intro: [Float] = [0.7, 0.1, 0.3]
        let salsa: [Float] = [0.1, 0.8, 0.1]
        let rows = [intro, intro, salsa, salsa, salsa, salsa]
        precondition(RadioStylePolicy.parts(rows, labels: labels) == ["Cloud Rap", "Salsa", "Salsa"])
        precondition(RadioStylePolicy.parts([intro], labels: labels) == ["Cloud Rap"], "one patch, one part")
        precondition(RadioStylePolicy.parts([], labels: labels).isEmpty)

        let source = "BAILE INoLVIDABLE — Bad Bunny, Deezer 1"
        let hearing = RadioStylePolicy.hearing(rows: rows, labels: labels, source: source)
        precondition(hearing.styles.first?.label == "Latin---Salsa", "salsa wins on average")
        precondition(hearing.top.count == 3)
        let details = RadioStylePolicy.details(hearing)
        precondition(details.hasPrefix("top 5: Salsa 0.57"), details)
        precondition(details.hasSuffix("by third: Cloud Rap / Salsa / Salsa · from: " + source), details)
    }

    /// The mood heads' probabilities, averaged over the patches, set the
    /// seed's energy when nothing measured it.
    static func moodsBecomeEnergy() {
        let names = ["danceability", "aggressive", "happy", "party", "relaxed", "sad"]
        let salsaRows: [[Float]] = [[0.9, 0.1, 0.6, 0.7, 0.2, 0.1], [0.9, 0.1, 0.6, 0.7, 0.2, 0.1]]
        guard let salsa = RadioStylePolicy.moods(salsaRows, names: names),
              let lively = RadioStylePolicy.energy(fromMoods: salsa) else {
            preconditionFailure("moods")
        }
        precondition(abs(lively - 0.78) < 0.01, "salsa energy \(lively)")
        let ballad: [String: Double] = [
            "danceability": 0.2, "aggressive": 0.05, "happy": 0.2, "party": 0.1, "relaxed": 0.8, "sad": 0.6
        ]
        guard let calm = RadioStylePolicy.energy(fromMoods: ballad) else { preconditionFailure("ballad") }
        precondition(abs(calm - 0.14) < 0.01, "ballad energy \(calm)")
        precondition(RadioStylePolicy.energy(fromMoods: ["danceability": 0.9]) == nil, "all five are needed")
        precondition(RadioStylePolicy.moods(salsaRows, names: ["danceability"]) == nil, "names must match columns")
        precondition(RadioStylePolicy.moods([], names: names) == nil)
        precondition(RadioStylePolicy.describeMoods(["party": 0.7, "sad": 0.1]) == "party 0.70 · sad 0.10")

        let hearing = RadioStylePolicy.hearing(
            rows: [[0.6, 0.1]],
            labels: ["Latin---Salsa", "Hip Hop---Trap"],
            source: "test",
            moodRows: salsaRows,
            moodNames: names
        )
        precondition(hearing.moods?["party"].map { abs($0 - 0.7) < 1e-6 } == true)
        let details = RadioStylePolicy.details(hearing)
        precondition(details.contains("moods: danceability 0.90 · party 0.70") && details.contains("→ energy 0.78"),
                     details)

        let legacy = Data(#"{"styles":[],"top":[],"parts":[],"source":"x"}"#.utf8)
        precondition((try? JSONDecoder().decode(RadioStyleHearing.self, from: legacy))?.moods == nil,
                     "hearings cached before moods still decode")
    }

    /// When the song changes style, the energy comes from the parts that
    /// sound like the station's genre (QA, Dec 1: BAILE INoLVIDABLE's salsa
    /// came after a calm trap intro, and the whole averaged to 0.52).
    static func energyFromTheHeardPart() {
        let labels = ["Hip Hop---Cloud Rap", "Latin---Salsa"]
        let names = ["danceability", "aggressive", "happy", "party", "relaxed", "sad"]
        let intro: [Float] = [0.8, 0.1]
        let salsa: [Float] = [0.1, 0.8]
        let calm: [Float] = [0.3, 0.05, 0.3, 0.2, 0.8, 0.5]
        let lively: [Float] = [0.9, 0.1, 0.6, 0.7, 0.2, 0.1]
        let hearing = RadioStylePolicy.hearing(
            rows: [intro, intro, salsa],
            labels: labels,
            source: "test",
            moodRows: [calm, calm, lively],
            moodNames: names
        )
        precondition(hearing.parts == ["Cloud Rap", "Cloud Rap", "Salsa"], "\(hearing.parts)")
        precondition(hearing.partMoods?.count == 3)
        guard let salsaPart = RadioStylePolicy.energyMoods(of: hearing, family: "tropical"),
              let partEnergy = RadioStylePolicy.energy(fromMoods: salsaPart.moods),
              let whole = RadioStylePolicy.energyMoods(of: hearing, family: "country"),
              let wholeEnergy = RadioStylePolicy.energy(fromMoods: whole.moods) else {
            preconditionFailure("energy moods")
        }
        precondition(salsaPart.part == "Salsa")
        precondition(abs(partEnergy - 0.78) < 0.01, "salsa part \(partEnergy)")
        precondition(whole.part == nil && wholeEnergy < partEnergy, "no part of that genre: the whole song")
        precondition(RadioStylePolicy.energyMoods(of: hearing, family: "hip-hop")?.part == "Cloud Rap")
        precondition(RadioStylePolicy.energyMoods(of: hearing, family: nil)?.part == nil)

        var legacy = hearing
        legacy.partMoods = nil
        precondition(RadioStylePolicy.energyMoods(of: legacy, family: "tropical")?.part == nil,
                     "hearings cached before parts use the whole")
        let noMoods = RadioStylePolicy.hearing(rows: [intro, salsa], labels: labels, source: "test")
        precondition(noMoods.partMoods == nil && RadioStylePolicy.energyMoods(of: noMoods, family: "tropical") == nil)
        precondition(RadioStylePolicy.partRanges(2) == [0..<1, 1..<2], "two patches, two parts")
        precondition(RadioStylePolicy.partRanges(0).isEmpty)
    }

    /// Which style a seed's company is looked for as: a heard style of the
    /// station's genre, or the genre itself.
    static func fillStyles() {
        let heardSalsa = RadioStyleHearing(
            styles: [RadioStyleScore(label: "Latin---Salsa", score: 0.26),
                     RadioStyleScore(label: "Latin---Cumbia", score: 0.23)],
            top: [],
            parts: [],
            source: ""
        )
        precondition(RadioStylePolicy.fillStyle(for: heardSalsa, family: "tropical") == "Salsa")
        // QA, Dec 1: "I Had Some Help" is country, heard as pop rock; the
        // catalogues overruled the model, so the company is country.
        let heardRock = RadioStyleHearing(
            styles: [RadioStyleScore(label: "Rock---Alternative Rock", score: 0.38),
                     RadioStyleScore(label: "Rock---Pop Rock", score: 0.33)],
            top: [],
            parts: [],
            source: ""
        )
        precondition(RadioStylePolicy.fillStyle(for: heardRock, family: "country") == "country")
        precondition(RadioStylePolicy.fillStyle(for: heardRock, family: "latin-urban") == "reggaeton")
        precondition(RadioStylePolicy.fillStyle(for: heardRock, family: "latin") == nil, "an umbrella is no style")
        precondition(RadioStylePolicy.fillStyle(for: heardRock, family: "alternative") == "Alternative Rock")
        let unsure = RadioStyleHearing(
            styles: [],
            top: [RadioStyleScore(label: "Latin---Salsa", score: 0.05)],
            parts: [],
            source: ""
        )
        precondition(RadioStylePolicy.fillStyle(for: unsure, family: "tropical") == "Salsa",
                     "an unsure style of the genre still names it")
    }

    /// A click every `period` samples: a decaying 3 kHz burst on silence.
    static func clickTrack(bpm: Double, seconds: Int) -> [Float] {
        let rate = RadioStyleFrontEnd.sampleRate
        var signal = [Float](repeating: 0, count: rate * seconds)
        let period = 60 * Double(rate) / bpm
        var start: Double = 0
        while Int(start) + 400 < signal.count {
            for offset in 0..<400 {
                let time = Double(offset) / Double(rate)
                let value = 0.8 * exp(-Double(offset) / 80) * sin(2 * Double.pi * 3000 * time)
                signal[Int(start) + offset] = Float(value)
            }
            start += period
        }
        return signal
    }

    /// Tempo, hits per second, loudness and brightness, measured on the
    /// same mel frames as the model (no model needed).
    static func soundMeasures() {
        for bpm in [90.0, 120, 128] {
            let mel = RadioStyleFrontEnd.melFrames(clickTrack(bpm: bpm, seconds: 20))
            let envelope = RadioSoundPolicy.onsetEnvelope(mel)
            guard let found = RadioSoundPolicy.tempo(envelope) else { preconditionFailure("no beat at \(bpm)") }
            precondition(abs(found - bpm) < 3, "tempo \(found) for \(bpm)")
            let hits = RadioSoundPolicy.onsetRate(envelope)
            precondition(abs(hits - bpm / 60) < 0.5, "hits \(hits) for \(bpm)")
        }
        let silence = [Float](repeating: 0, count: RadioStyleFrontEnd.sampleRate * 10)
        let quietMel = RadioStyleFrontEnd.melFrames(silence)
        precondition(RadioSoundPolicy.tempo(RadioSoundPolicy.onsetEnvelope(quietMel)) == nil, "no beat in silence")
        precondition(RadioSoundPolicy.loudness(silence) == -90)
        precondition(RadioSoundPolicy.tempo([]) == nil && RadioSoundPolicy.onsetRate([]) == 0)

        let rate = Double(RadioStyleFrontEnd.sampleRate)
        func tone(_ hertz: Double, amplitude: Double = 0.5) -> [Float] {
            (0..<(RadioStyleFrontEnd.sampleRate * 5)).map { index in
                Float(amplitude * sin(2 * Double.pi * hertz * Double(index) / rate))
            }
        }
        let low = tone(220)
        let level = RadioSoundPolicy.loudness(low)
        precondition(abs(level + 9.03) < 0.1, "a 0.5 sine is about -9 dB, got \(level)")
        let dark = RadioSoundPolicy.brightness(RadioStyleFrontEnd.melFrames(low))
        let bright = RadioSoundPolicy.brightness(RadioStyleFrontEnd.melFrames(tone(5000)))
        precondition(dark < 0.01 && bright > 0.9, "brightness \(dark) / \(bright)")
        precondition(RadioSoundPolicy.brightBand > 40 && RadioSoundPolicy.brightBand < 70)

        let lively = RadioSoundPolicy.energy(bpm: 128, onsetRate: 6, loudness: -8, brightness: 0.25)
        let calm = RadioSoundPolicy.energy(bpm: nil, onsetRate: 0.5, loudness: -26, brightness: 0.004)
        precondition(lively > 0.9 && calm < 0.05, "energy \(lively) / \(calm)")
        precondition(RadioSoundPolicy.combined(moods: 0.8, sound: 0.5).map { abs($0 - 0.71) < 1e-9 } == true)
        precondition(RadioSoundPolicy.combined(moods: nil, sound: 0.4) == 0.4)
        precondition(RadioSoundPolicy.combined(moods: 0.6, sound: nil) == 0.6)
        precondition(RadioSoundPolicy.combined(moods: nil, sound: nil) == nil)
        precondition(RadioSoundPolicy.folded(45) == 90 && RadioSoundPolicy.folded(240) == 120)

        guard let reading = RadioSoundPolicy.reading(
            mel: RadioStyleFrontEnd.melFrames(clickTrack(bpm: 120, seconds: 20)),
            signal: clickTrack(bpm: 120, seconds: 20)
        ) else { preconditionFailure("reading") }
        precondition(reading.bpm.map { abs($0 - 120) < 3 } == true)
        precondition(abs(reading.onsetRate - 2) < 0.5 && reading.loudness < -20, RadioSoundPolicy.describe(reading))
        precondition(RadioSoundPolicy.reading(mel: [], signal: []) == nil, "too short")

        // The hearing carries the measures; the song's energy blends them
        // with the moods, and the report shows them.
        var hearing = RadioStylePolicy.hearing(
            rows: [[0.6, 0.1]],
            labels: ["Latin---Salsa", "Hip Hop---Trap"],
            source: "test",
            moodRows: [[0.9, 0.1, 0.6, 0.7, 0.2, 0.1]],
            moodNames: ["danceability", "aggressive", "happy", "party", "relaxed", "sad"]
        )
        hearing.sound = RadioSoundReading(bpm: 96, onsetRate: 4, loudness: -10, brightness: 0.1, energy: 0.5)
        guard let song = RadioStylePolicy.songEnergy(of: hearing, family: nil) else { preconditionFailure("song") }
        precondition(abs(song.value - (0.7 * 0.78 + 0.3 * 0.5)) < 0.01, "song energy \(song.value)")
        let details = RadioStylePolicy.details(hearing)
        let expected = "sound: 96 BPM · 4.0 hits/s · -10 dB · bright 0.10 → 0.50 · from: test"
        precondition(details.contains(expected), details)
        var soundOnly = hearing
        soundOnly.moods = nil
        precondition(RadioStylePolicy.songEnergy(of: soundOnly, family: nil)?.value == 0.5)
        let legacy = Data(#"{"styles":[],"top":[],"parts":[],"source":"x"}"#.utf8)
        precondition((try? JSONDecoder().decode(RadioStyleHearing.self, from: legacy))?.sound == nil,
                     "hearings cached before the measures still decode")
    }

    /// The Deezer playlist that stands for a style.
    static func stylePlaylists() {
        let playlists = [
            RadioStylePlaylist(id: 1, title: "Salsa para bailar", owner: "maria", tracks: 300),
            RadioStylePlaylist(id: 2, title: "Salsa Classics", owner: "Deezer Latin Editor", tracks: 60),
            RadioStylePlaylist(id: 3, title: "Tiny salsa", owner: "Deezer", tracks: 12),
            RadioStylePlaylist(id: 4, title: "Fiesta", owner: "Deezer Party Editor", tracks: 80)
        ]
        precondition(RadioStylePolicy.bestPlaylist(playlists, style: "Salsa")?.id == 2, "editorial and named first")
        let community = playlists.filter { $0.id == 1 || $0.id == 3 }
        precondition(RadioStylePolicy.bestPlaylist(community, style: "salsa")?.id == 1, "at least 20 songs")
        let accents = [RadioStylePlaylist(id: 5, title: "Lo mejor del Guaguancó", owner: "x", tracks: 40),
                       RadioStylePlaylist(id: 6, title: "Rumba", owner: "x", tracks: 90)]
        precondition(RadioStylePolicy.bestPlaylist(accents, style: "Guaguanco")?.id == 5, "accents don't matter")
        precondition(RadioStylePolicy.bestPlaylist([], style: "Salsa") == nil)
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
        precondition(votes[0].subgenre == "salsa" && votes[1].subgenre == "son", "heard styles name subgenres")
    }

    /// QA, Dec 1 (Dile al Amor): a hearing torn between two families that
    /// clash doesn't vote; the catalogues decide.
    static func closeCalls() {
        let dile = [
            RadioStyleScore(label: "Latin---Bolero", score: 0.65),
            RadioStyleScore(label: "Latin---Reggaeton", score: 0.63),
            RadioStyleScore(label: "Funk / Soul---Rhythm & Blues", score: 0.5)
        ]
        precondition(RadioStylePolicy.votes(dile).isEmpty, "Bolero against Reggaeton: the catalogues decide")
        precondition(RadioStylePolicy.note(dile) == "unsure: Bolero 0.65 vs Reggaeton 0.63")
        let baile = [
            RadioStyleScore(label: "Latin---Salsa", score: 0.22),
            RadioStyleScore(label: "Latin---Cumbia", score: 0.19),
            RadioStyleScore(label: "Latin---Descarga", score: 0.13)
        ]
        precondition(!RadioStylePolicy.votes(baile).isEmpty, "one family: salsa and cumbia")
        precondition(RadioStylePolicy.note(baile) == RadioStylePolicy.describe(baile))
        let rock = [
            RadioStyleScore(label: "Rock---Alternative Rock", score: 0.5),
            RadioStyleScore(label: "Rock---Pop Rock", score: 0.45)
        ]
        precondition(!RadioStylePolicy.votes(rock).isEmpty, "siblings that blend are no rivals")
        let clear = [
            RadioStyleScore(label: "Latin---Bolero", score: 0.65),
            RadioStyleScore(label: "Latin---Reggaeton", score: 0.5)
        ]
        precondition(!RadioStylePolicy.votes(clear).isEmpty, "0.15 apart: the hearing stands")
        precondition(RadioStylePolicy.closeCall([]) == nil)
    }
}
