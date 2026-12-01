import CoreML
import CryptoKit
import Foundation
import Observation

/// `manifest.json` of the style-model release (written by
/// `tools/style-model/convert.py`).
struct RadioStyleManifest: Codable, Sendable {
    struct File: Codable, Sendable {
        /// Release asset name.
        let asset: String
        /// Path inside the `.mlpackage`.
        let path: String
        let sha256: String
        let bytes: Int
    }

    let version: Int
    let name: String
    let package: String
    let input: String
    let output: String
    /// Patches per prediction (1 when the model only takes one).
    let maxBatch: Int
    let patchFrames: Int
    let bands: Int
    let labels: [String]
    let files: [File]
    let license: String
    let licenseURL: String
    let attribution: String

    var totalBytes: Int { files.reduce(0) { $0 + $1.bytes } }
}

enum RadioStyleModelState: Equatable, Sendable {
    case notInstalled
    case downloading(Double)
    case ready(bytes: Int)
    case failed(String)
}

/// What the settings screen shows.
@MainActor
@Observable
final class RadioStyleModelStatus {
    static let shared = RadioStyleModelStatus()
    var state: RadioStyleModelState = .notInstalled
}

/// The audio style model: Essentia's Discogs-EffNet (MTG, Universitat
/// Pompeu Fabra, CC BY-NC-SA 4.0), converted to Core ML. It is never bundled:
/// it is downloaded from Apollo's `style-model-v1` prerelease only when the
/// user turns on "Song style from audio", checked against the manifest's
/// SHA-256, compiled on the device and kept in Application Support.
actor RadioStyleModel {
    static let shared = RadioStyleModel()

    static let releaseURL = URL(string: "https://github.com/Mosas123/Apollo/releases/download/style-model-v1/")
    private static let folderName = "RadioStyleModel"
    private static let compiledName = "DiscogsEffnet.mlmodelc"

    private var model: MLModel?
    private var manifest: RadioStyleManifest?
    private var installing = false

    // MARK: - State

    var isInstalled: Bool {
        loadManifest() != nil && FileManager.default.fileExists(atPath: compiledURL.path)
    }

    var labels: [String] { loadManifest()?.labels ?? [] }

    func refreshState() {
        if let manifest = loadManifest(), FileManager.default.fileExists(atPath: compiledURL.path) {
            publish(.ready(bytes: manifest.totalBytes))
        } else if !installing {
            publish(.notInstalled)
        }
    }

    // MARK: - Install

    /// Downloads, verifies and compiles the model. Safe to call again.
    func install() async {
        guard !installing else { return }
        guard !isInstalled else {
            refreshState()
            return
        }
        installing = true
        defer { installing = false }
        publish(.downloading(0))
        do {
            let manifest = try await downloadManifest()
            let compiled = try await downloadAndCompile(manifest)
            try store(compiled: compiled, manifest: manifest)
            publish(.ready(bytes: manifest.totalBytes))
            Log.player.info("RADIO_STYLE model installed bytes=\(manifest.totalBytes)")
        } catch {
            publish(.failed(Self.describe(error)))
            Log.player.error("RADIO_STYLE install failed: \(Self.describe(error))")
        }
    }

    func remove() {
        model = nil
        manifest = nil
        try? FileManager.default.removeItem(at: folderURL)
        publish(.notInstalled)
    }

    // MARK: - Prediction

    /// Average activation of every style over the patches, in label order.
    func predict(patches: [[Float]]) throws -> [Float] {
        let (loaded, manifest) = try loadModel()
        let frames = manifest.patchFrames
        let bands = manifest.bands
        let batch = max(1, manifest.maxBatch)
        var rows: [[Float]] = []
        var start = 0
        while start < patches.count {
            let chunk = Array(patches[start..<min(start + batch, patches.count)])
            start += chunk.count
            let input = try MLMultiArray(
                shape: [NSNumber(value: chunk.count), NSNumber(value: frames), NSNumber(value: bands)],
                dataType: .float32
            )
            let pointer = input.dataPointer.bindMemory(to: Float.self, capacity: chunk.count * frames * bands)
            for (index, patch) in chunk.enumerated() where patch.count == frames * bands {
                patch.withUnsafeBufferPointer { buffer in
                    if let base = buffer.baseAddress {
                        (pointer + index * frames * bands).update(from: base, count: buffer.count)
                    }
                }
            }
            let feature = MLFeatureValue(multiArray: input)
            let provider = try MLDictionaryFeatureProvider(dictionary: [manifest.input: feature])
            let result = try loaded.prediction(from: provider)
            guard let output = result.featureValue(for: manifest.output)?.multiArrayValue else {
                throw RadioStyleModelError.badOutput
            }
            let values = MLShapedArray<Float>(output).scalars
            let width = values.count / max(chunk.count, 1)
            for index in 0..<chunk.count {
                rows.append(Array(values[(index * width)..<((index + 1) * width)]))
            }
        }
        return RadioStylePolicy.average(rows)
    }

    // MARK: - Files

    private var folderURL: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent(Self.folderName, isDirectory: true)
    }

    private var compiledURL: URL { folderURL.appendingPathComponent(Self.compiledName, isDirectory: true) }
    private var manifestURL: URL { folderURL.appendingPathComponent("manifest.json") }

    private func loadManifest() -> RadioStyleManifest? {
        if let manifest { return manifest }
        guard let data = try? Data(contentsOf: manifestURL),
              let decoded = try? JSONDecoder().decode(RadioStyleManifest.self, from: data) else { return nil }
        manifest = decoded
        return decoded
    }

    private func loadModel() throws -> (MLModel, RadioStyleManifest) {
        guard let manifest = loadManifest() else { throw RadioStyleModelError.notInstalled }
        if let model { return (model, manifest) }
        let configuration = MLModelConfiguration()
        configuration.computeUnits = .all
        let loaded = try MLModel(contentsOf: compiledURL, configuration: configuration)
        model = loaded
        return (loaded, manifest)
    }

    private func downloadManifest() async throws -> RadioStyleManifest {
        guard let url = Self.releaseURL?.appendingPathComponent("manifest.json") else {
            throw RadioStyleModelError.badURL
        }
        let (data, response) = try await URLSession.shared.data(from: url)
        try Self.check(response)
        let decoded = try JSONDecoder().decode(RadioStyleManifest.self, from: data)
        guard decoded.version == 1, !decoded.files.isEmpty, !decoded.labels.isEmpty else {
            throw RadioStyleModelError.badManifest
        }
        return decoded
    }

    /// Rebuilds the `.mlpackage` from its files in a temporary folder and
    /// compiles it. Returns the compiled model's temporary URL.
    private func downloadAndCompile(_ manifest: RadioStyleManifest) async throws -> URL {
        let work = FileManager.default.temporaryDirectory
            .appendingPathComponent("RadioStyleModel-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let package = work.appendingPathComponent(manifest.package, isDirectory: true)
        let total = Double(max(manifest.totalBytes, 1))
        var done = 0
        for file in manifest.files {
            guard let url = Self.releaseURL?.appendingPathComponent(file.asset),
                  !file.path.contains(".."), !file.path.hasPrefix("/") else {
                throw RadioStyleModelError.badManifest
            }
            let (temporary, response) = try await URLSession.shared.download(from: url)
            try Self.check(response)
            let target = package.appendingPathComponent(file.path)
            try FileManager.default.createDirectory(
                at: target.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try FileManager.default.moveItem(at: temporary, to: target)
            let digest = SHA256.hash(data: try Data(contentsOf: target, options: .mappedIfSafe))
            let hex = digest.map { String(format: "%02x", $0) }.joined()
            guard hex == file.sha256.lowercased() else { throw RadioStyleModelError.checksum(file.path) }
            done += file.bytes
            publish(.downloading(Double(done) / total))
        }
        let compiled = try await MLModel.compileModel(at: package)
        // The compiled model lives in a temporary folder of its own: move it
        // out before `work` is removed.
        let kept = FileManager.default.temporaryDirectory
            .appendingPathComponent("RadioStyleModel-compiled-\(UUID().uuidString).mlmodelc", isDirectory: true)
        try FileManager.default.moveItem(at: compiled, to: kept)
        return kept
    }

    private func store(compiled: URL, manifest: RadioStyleManifest) throws {
        try? FileManager.default.removeItem(at: folderURL)
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: compiled, to: compiledURL)
        try JSONEncoder().encode(manifest).write(to: manifestURL, options: .atomic)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var folder = folderURL
        try? folder.setResourceValues(values)
        self.manifest = manifest
        model = nil
    }

    private func publish(_ state: RadioStyleModelState) {
        Task { @MainActor in RadioStyleModelStatus.shared.state = state }
    }

    private static func check(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else { return }
        guard (200..<300).contains(http.statusCode) else { throw RadioStyleModelError.http(http.statusCode) }
    }

    private static func describe(_ error: Error) -> String {
        if let error = error as? RadioStyleModelError { return error.description }
        return error.localizedDescription
    }
}

enum RadioStyleModelError: Error, CustomStringConvertible {
    case notInstalled
    case badURL
    case badManifest
    case badOutput
    case http(Int)
    case checksum(String)

    var description: String {
        switch self {
        case .notInstalled: return "model not downloaded"
        case .badURL: return "bad download address"
        case .badManifest: return "unexpected model manifest"
        case .badOutput: return "unexpected model output"
        case let .http(code): return "HTTP \(code)"
        case let .checksum(path): return "checksum mismatch (\(path))"
        }
    }
}
