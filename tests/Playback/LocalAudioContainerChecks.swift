import Foundation

@main
struct LocalAudioContainerChecks {
    static func main() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        func ascii(_ s: String) -> [UInt8] { Array(s.utf8) }
        func fixture(_ name: String, _ bytes: [UInt8]) throws -> URL {
            let url = dir.appendingPathComponent(name)
            try Data(bytes).write(to: url)
            return url
        }
        var ogg = ascii("OggS") + [UInt8](repeating: 0, count: 23)
        ogg[26] = 1
        ogg += [8] + ascii("OpusHead")
        let mp4: [UInt8] = [0,0,0,24] + ascii("ftypM4A ") + [0,0,0,0] + ascii("isommp42")
        let flac = ascii("fLaC") + [0,0,0,34] + [UInt8](repeating: 0, count: 34)
        let webm: [UInt8] = [0x1a,0x45,0xdf,0xa3,0x87,0x42,0x82,0x84] + ascii("webm")
        let mkv: [UInt8] = [0x1a,0x45,0xdf,0xa3,0x8b,0x42,0x82,0x88] + ascii("matroska")
        let mp3: [UInt8] = [0xff,0xfb,0x90,0x64,0,0,0,0]
        let aac: [UInt8] = [0xff,0xf1,0x50,0x80,0x01,0x1f,0xfc,0]
        let examples: [(LocalAudioContainer, [UInt8])] = [
            (.ogg,ogg), (.mp4,mp4), (.webm,webm), (.matroska,mkv), (.flac,flac),
            (.wav,ascii("RIFF") + [0,0,0,0] + ascii("WAVE")),
            (.aiff,ascii("FORM") + [0,0,0,0] + ascii("AIFF")),
            (.caf,ascii("caff") + [0,1,0,0]), (.mp3,mp3), (.aac,aac),
            (.ape,ascii("MAC ") + [0,0,0,0]), (.tta,ascii("TTA1") + [0,0,0,0]),
            (.wv,ascii("wvpk") + [0,0,0,0]), (.mpc,ascii("MPCK") + [0,0,0,0]),
            (.wma,[0x30,0x26,0xb2,0x75,0x8e,0x66,0xcf,0x11,0xa6,0xd9,0,0xaa,0,0x62,0xce,0x6c]),
            (.ac3,[0x0b,0x77,0,0,0,0x40,0,0]), (.eac3,[0x0b,0x77,0,0,0,0x80,0,0])
        ]
        for (container, bytes) in examples {
            let wrong = try fixture("wrong-\(container.rawValue).part", bytes)
            precondition(LocalAudioContainer.inspect(wrong) == container, "\(container)")
            let canonical = dir.appendingPathComponent("canonical-\(container.rawValue).\(container.fileExtension)")
            try fm.moveItem(at: wrong, to: canonical)
            let mime = try LocalAudioFilePolicy.verifiedMIME(for: canonical, declared: "audio/mp4")
            precondition(mime == container.mimeType)
        }
        // Exact regression: Ogg Opus payload carrying an MP4 name and MIME.
        let mislabeled = try fixture("repro.m4a", ogg)
        precondition(LocalAudioContainer.inspect(mislabeled) == .ogg)
        do {
            _ = try LocalAudioFilePolicy.verifiedMIME(for: mislabeled, declared: "audio/mp4")
            preconditionFailure("mislabeled file reached decoder")
        } catch LocalAudioIntegrityError.mismatchedExtension {}
        let repaired = dir.appendingPathComponent("repro.ogg")
        try fm.moveItem(at: mislabeled, to: repaired)
        let repairedMIME = try LocalAudioFilePolicy.verifiedMIME(for: repaired, declared: "audio/mp4")
        precondition(repairedMIME == "audio/ogg")
        let alias = try fixture("voice.opus", ogg)
        let aliasMIME = try LocalAudioFilePolicy.verifiedMIME(for: alias, declared: "audio/webm")
        precondition(aliasMIME == "audio/ogg")
        let id3 = ascii("ID3") + [4,0,0,0,0,0,4] + [0,0,0,0]
        let tagged = try fixture("tagged.mp3", id3 + mp3)
        precondition(LocalAudioContainer.inspect(tagged) == .mp3)
        let id3Flac = try fixture("tagged.flac", id3 + flac)
        precondition(LocalAudioContainer.inspect(id3Flac) == .flac)
        let bad: [[UInt8]] = [
            ascii("<html>not audio</html>"), ascii("{\"error\":\"expired\"}"),
            ascii("#EXTM3U\n#EXT-X-ENDLIST"), ascii("OggS") + [0,0,0,0],
            Array(ogg.dropLast()), id3, [0,0,0,2] + ascii("ftypM4A "),
            [0x1a,0x45,0xdf,0xa3,0,0,0,0], ascii("RIFF") + [0,0,0,0] + ascii("AVI "),
            [0xff,0xf1,0x50,0x80,0,0,0,0], [UInt8](repeating: 0, count: 20_000)
        ]
        for (i, bytes) in bad.enumerated() {
            let url = try fixture("invalid-\(i).m4a", bytes)
            precondition(LocalAudioContainer.inspect(url) == nil, "invalid \(i)")
            do {
                _ = try LocalAudioFilePolicy.verifiedMIME(for: url, declared: "audio/mp4")
                preconditionFailure("invalid payload accepted")
            } catch LocalAudioIntegrityError.unrecognizedContainer {}
        }
        let remote = URL(string: "https://example.invalid/track.m4a")!
        let remoteMIME = try LocalAudioFilePolicy.verifiedMIME(for: remote, declared: "audio/mp4")
        precondition(remoteMIME == "audio/mp4")
        let remoteNil = try LocalAudioFilePolicy.verifiedMIME(for: remote, declared: nil)
        precondition(remoteNil == nil)
        if CommandLine.arguments.count > 1 {
            let real = URL(fileURLWithPath: CommandLine.arguments[1])
            let realFormats: [LocalAudioContainer] = [.ogg, .mp4, .webm, .flac, .mp3, .aac, .wav, .aiff, .caf, .ac3, .eac3]
            for container in realFormats {
                let file = real.appendingPathComponent("real.\(container.fileExtension)")
                precondition(LocalAudioContainer.inspect(file) == container, "real \(container)")
            }
            print("REAL_AUDIO_CONTAINER_PASS formats=11")
        }
        print("LOCAL_AUDIO_CONTAINER_PASS headers=\(examples.count) invalid=\(bad.count) mislabeledOgg=true remoteUnchanged=true")
    }
}
