import Foundation
import CryptoKit

/// Filename allowlist shared by the file importer and the on-disk download
/// reconciliation. This is an audio-only feature, not arbitrary file access.
enum LocalAudioFilePolicy {
    static let supportedExtensions: Set<String> = [
        "m4a", "m4b", "mp3", "aac", "flac", "wav", "aif", "aiff",
        "caf", "ogg", "oga", "opus", "webm", "weba", "ape", "tta",
        "wv", "wma", "mpc", "mp4", "mka", "ac3", "eac3", "ec3"
    ]

    static func supports(_ url: URL) -> Bool {
        url.isFileURL
            && supportedExtensions.contains(url.pathExtension.lowercased())
    }

    static func mimeHint(for url: URL) -> String? {
        switch url.pathExtension.lowercased() {
        case "mp3": return "audio/mpeg"
        case "m4a", "m4b", "mp4": return "audio/mp4"
        case "flac": return "audio/flac"
        case "wav": return "audio/wav"
        case "aac": return "audio/aac"
        case "ogg", "oga": return "audio/ogg"
        case "opus": return "audio/opus"
        case "webm", "weba": return "audio/webm"
        default: return nil
        }
    }

    static func isValidAudioSize(_ bytes: Int) -> Bool {
        // Keep the original download integrity threshold; never register a
        // zero-length or truncated external file as an offline song.
        bytes >= 8_192
    }

    static func videoId(from fileName: String) -> String? {
        let stem = (fileName as NSString).deletingPathExtension
        guard let range = stem.range(
            of: #"\[([A-Za-z0-9_:-]{6,})\]$"#,
            options: .regularExpression
        ) else { return nil }
        let token = String(stem[range].dropFirst().dropLast())
        if token.hasPrefix("rsshash_") { return nil }
        if token.hasPrefix("b64_") {
            return decodeToken(String(token.dropFirst(4)))
        }
        return token
    }

    static func storedFilename(
        title: String,
        videoId: String,
        fileExtension: String
    ) -> String {
        var safeTitle = safeComponent(title.isEmpty ? "audio" : title)
        let ext = fileExtension.lowercased()
        var token = encodedToken(videoId)
        if videoId.hasPrefix("podcast:"), token.utf8.count > 150 {
            token = podcastToken(videoId)
        }
        while !safeTitle.isEmpty && "\(safeTitle) [\(token)].\(ext)".utf8.count > 240 {
            safeTitle.removeLast()
        }
        return "\(safeTitle.isEmpty ? "audio" : safeTitle) [\(token)].\(ext)"
    }

    static func matchesStoredFilename(_ name: String, videoId: String) -> Bool {
        if self.videoId(from:name) == videoId { return true }
        guard videoId.hasPrefix("podcast:") else { return false }
        return (name as NSString).deletingPathExtension.hasSuffix("[\(podcastToken(videoId))]")
    }

    static func isHashedPodcastFilename(_ name: String) -> Bool {
        (name as NSString).deletingPathExtension.range(of:#"\[rsshash_[a-f0-9]{64}\]$"#,
            options:.regularExpression) != nil
    }

    private static func podcastToken(_ id: String) -> String {
        "rsshash_" + SHA256.hash(data:Data(id.utf8)).map { String(format:"%02x",$0) }.joined()
    }

    private static func encodedToken(_ value: String) -> String {
        let data = Data(value.utf8).base64EncodedString()
        let token = data
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return "b64_\(token)"
    }

    private static func decodeToken(_ token: String) -> String? {
        var value = token
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        while value.count % 4 != 0 { value.append("=") }
        guard let data = Data(base64Encoded: value),
              let decoded = String(data: data, encoding: .utf8) else { return nil }
        return decoded
    }

    private static func safeComponent(_ value: String) -> String {
        let invalid = CharacterSet(charactersIn: "/\\:?%*|\"<>")
        let cleaned = value
            .components(separatedBy: invalid)
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return String(cleaned.prefix(120)).isEmpty ? "audio" : String(cleaned.prefix(120))
    }
}


/// Container evidence only, never codec/quality/Atmos evidence. Provider and
/// filename hints are not trusted for a complete local file.
enum LocalAudioContainer: String, Sendable {
    case mp4, ogg, webm, matroska, flac, wav, aiff, caf, mp3, aac
    case ape, tta, wv, wma, mpc, ac3, eac3

    var fileExtension: String {
        switch self {
        case .mp4: return "m4a"
        case .matroska: return "mka"
        default: return rawValue
        }
    }

    var mimeType: String {
        switch self {
        case .mp4: return "audio/mp4"
        case .mp3: return "audio/mpeg"
        case .matroska: return "audio/x-matroska"
        case .aiff: return "audio/aiff"
        case .caf: return "audio/x-caf"
        case .ape: return "audio/x-ape"
        case .tta: return "audio/x-tta"
        case .wv: return "audio/wavpack"
        case .wma: return "audio/x-ms-wma"
        case .mpc: return "audio/x-musepack"
        default: return "audio/\(rawValue)"
        }
    }

    func matchesExtension(_ ext: String) -> Bool {
        switch self {
        case .mp4: return ["m4a", "m4b", "mp4"].contains(ext.lowercased())
        case .ogg: return ["ogg", "oga", "opus"].contains(ext.lowercased())
        case .webm: return ["webm", "weba"].contains(ext.lowercased())
        case .aiff: return ["aif", "aiff"].contains(ext.lowercased())
        case .eac3: return ["eac3", "ec3"].contains(ext.lowercased())
        default: return ext.lowercased() == fileExtension
        }
    }

    static func inspect(_ url: URL) -> Self? {
        guard url.isFileURL,
              let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey]),
              info.isRegularFile == true, info.isSymbolicLink != true, let size = info.fileSize, size >= 8,
              let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 65_536) else { return nil }
        let bytes = [UInt8](data)
        if bytes.starts(with: [73, 68, 51]) {
            // ID3 can precede different formats; skip its bounded synchsafe
            // length rather than treating a tag as proof of MP3.
            guard bytes.count >= 10, (2...4).contains(bytes[3]),
                  bytes[6...9].allSatisfy({ $0 < 128 }) else { return nil }
            let tagSize = bytes[6...9].reduce(0) { ($0 << 7) | Int($1) }
            let offset = 10 + tagSize + (bytes[3] == 4 && bytes[5] & 0x10 != 0 ? 10 : 0)
            guard offset <= 16_777_216, offset < size else { return nil }
            do {
                try handle.seek(toOffset: UInt64(offset))
                guard let payload = try handle.read(upToCount: 65_536) else { return nil }
                return identify([UInt8](payload), fileSize: size - offset)
            } catch { return nil }
        }
        return identify(bytes, fileSize: size)
    }

    private static func identify(_ b: [UInt8], fileSize: Int) -> Self? {
        func has(_ value: String, at offset: Int = 0) -> Bool {
            let signature = Array(value.utf8)
            return offset >= 0 && offset + signature.count <= b.count
                && b[offset..<(offset + signature.count)].elementsEqual(signature)
        }
        guard b.count >= 8 else { return nil }
        if has("OggS") {
            guard b.count >= 27, b[4] == 0 else { return nil }
            let count = Int(b[26])
            guard count > 0, b.count >= 27 + count else { return nil }
            let body = b[27..<(27 + count)].reduce(0) { $0 + Int($1) }
            guard body > 0, 27 + count + body <= fileSize else { return nil }
            return .ogg
        }
        if has("fLaC"), b.count >= 42, b[4] & 0x7f == 0,
           b[5] == 0, b[6] == 0, b[7] == 34 { return .flac }
        if b.count >= 12 {
            if (has("RIFF") || has("RF64") || has("BW64")) && has("WAVE", at: 8) { return .wav }
            if has("FORM") && (has("AIFF", at: 8) || has("AIFC", at: 8)) { return .aiff }
            // Scan only valid top-level box headers; never search arbitrary
            // payload for the letters ftyp. Covers ordinary leading free/wide.
            var pos = 0
            while pos + 12 <= b.count {
                let boxSize = b[pos..<(pos + 4)].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
                if has("ftyp", at: pos + 4), boxSize >= 16, boxSize <= UInt64(fileSize - pos) { return .mp4 }
                guard has("free", at: pos + 4) || has("wide", at: pos + 4) || has("skip", at: pos + 4),
                      boxSize >= 8, boxSize <= UInt64(b.count - pos) else { break }
                pos += Int(boxSize)
            }
        }
        if b.starts(with: [0x1a, 0x45, 0xdf, 0xa3]) {
            // The EBML DocType differentiates WebM from Matroska.
            let limit = min(b.count, 4096)
            if limit > 7 {
                for i in 4..<(limit - 3) where b[i] == 0x42 && b[i+1] == 0x82 {
                    if b[i+2] == 0x84 && has("webm", at: i+3) { return .webm }
                    if b[i+2] == 0x88 && has("matroska", at: i+3) { return .matroska }
                }
            }
            return nil
        }
        if has("caff"), b[4] == 0, b[5] == 1 { return .caf }
        if has("MAC ") { return .ape }
        if has("TTA1") { return .tta }
        if has("wvpk") { return .wv }
        if has("MPCK") || has("MP+") { return .mpc }
        if b.starts(with: [0x30,0x26,0xb2,0x75,0x8e,0x66,0xcf,0x11,0xa6,0xd9,0,0xaa,0,0x62,0xce,0x6c]) { return .wma }
        if b[0] == 0x0b, b[1] == 0x77 {
            let bsid = b[5] >> 3
            if bsid <= 10 && b[4] >> 6 != 3 && b[4] & 0x3f <= 37 { return .ac3 }
            if (11...16).contains(bsid) { return .eac3 }
        }
        if b[0] == 0xff, b[1] & 0xf6 == 0xf0, (b[2] >> 2) & 0xf < 13 {
            let frame = (Int(b[3] & 3) << 11) | (Int(b[4]) << 3) | Int(b[5] >> 5)
            let header = b[1] & 1 == 1 ? 7 : 9
            if frame >= header && frame <= fileSize { return .aac }
        }
        if b[0] == 0xff, b[1] & 0xe0 == 0xe0, (b[1] >> 3) & 3 != 1,
           (b[1] >> 1) & 3 != 0, b[2] >> 4 != 0, b[2] >> 4 != 15,
           (b[2] >> 2) & 3 != 3 { return .mp3 }
        return nil
    }
}

enum LocalAudioIntegrityError: Error, LocalizedError {
    case unrecognizedContainer
    case mismatchedExtension
    var errorDescription: String? {
        switch self {
        case .unrecognizedContainer: return "Unrecognized local audio container."
        case .mismatchedExtension: return "Local audio filename does not match its container."
        }
    }
}

extension LocalAudioFilePolicy {
    /// Last gate before decoder selection; remote URLs are intentionally unchanged.
    static func verifiedMIME(for url: URL, declared: String?) throws -> String? {
        guard url.isFileURL else { return declared }
        guard let container = LocalAudioContainer.inspect(url) else { throw LocalAudioIntegrityError.unrecognizedContainer }
        guard container.matchesExtension(url.pathExtension) else { throw LocalAudioIntegrityError.mismatchedExtension }
        return container.mimeType
    }
}
