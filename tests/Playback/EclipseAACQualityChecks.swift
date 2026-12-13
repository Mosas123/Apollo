import Foundation

enum MusicQualityMode: Sendable { case auto, off, high, cd, lossless }

@main
struct EclipseAACQualityChecks {
    static func main() {
        let rows: [(String, String, Bool, Bool, Int?, Int?, Bool)] = [
            ("High", "audio/aac", false, false, nil, nil, true),
            ("High", "audio/mp4", false, false, 16, 44100, true),
            ("High", "audio/aac", true, false, nil, nil, false),
            ("High", "audio/aac", false, true, nil, nil, false),
            ("High", "audio/aac", false, false, 24, 44100, false),
            ("High", "audio/aac", false, false, 16, 96000, false),
            ("High", "audio/eac3", false, false, nil, nil, false),
            ("High", "audio/ec-3", false, false, nil, nil, false),
            ("Atmos", "audio/mp4", false, false, nil, nil, false),
            ("Lossless", "audio/flac", false, false, 16, 44100, false),
            ("Standard", "audio/aac", false, false, nil, nil, false),
            ("High", "audio/aac", false, false, 16, 48000, true)
        ]
        for (tier, mime, encrypted, hires, bits, rate, expected) in rows {
            let stream = AddonStream(kind: .url(URL(string: "https://example.invalid/audio")!),
                                     mimeType: mime, bitrate: 320000, qualityTier: tier,
                                     isEncrypted: encrypted, sampleRateHz: rate, bitDepth: bits, isHiRes: hires)
            precondition(AddonStreamQualityPolicy.acceptsHighFallback(stream) == expected)
        }
        print("ECLIPSE_AAC_QUALITY_PASS cases=\(rows.count)")
    }
}
