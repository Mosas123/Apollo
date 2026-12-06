import SwiftUI
import Nuke

/// Shows where storage goes and lets the user clear caches without touching
/// downloads. Apollo caches covers and metadata aggressively, so this makes it
/// visible and bounded.
struct StorageSettingsView: View {
    @State private var sizes = Breakdown()
    @State private var isClearing = false
    @State private var didLoad = false
    @State private var exportingLog = false
    @State private var exportFailed = false
    @State private var legacyWarning = false

    var body: some View {
        List {
            Section {
                row("Images", bytes: sizes.images)
                row("Metadata", bytes: sizes.metadata)
                row("HTTP cache", bytes: sizes.http)
                row("Logs", bytes: sizes.logs)
                row("Diagnostics", bytes: sizes.diagnostics)
                row("Downloads (not cache)", bytes: sizes.downloads)
            } footer: {
                Text("Downloads are your saved music and are never removed by clearing the cache.")
            }

            Section {
                Button("Share Current Log") {
                    Task { await shareLog(previous: false) }
                }
                Button("Share Previous Log") {
                    Task { await shareLog(previous: true) }
                }
            } header: {
                Text("Diagnostics")
            } footer: {
                Text("Share a sanitized copy, or choose Save to Files. Review the file before sending it.")
                if legacyWarning {
                    Text("Older diagnostics could not be migrated safely. A new recovery log may be available; older logs may remain unavailable.")
                        .foregroundStyle(.orange)
                }
            }
            .disabled(exportingLog)

            Section {
                Button(role: .destructive) {
                    Task { await clear() }
                } label: {
                    if isClearing {
                        ProgressView()
                    } else {
                        Text("Clear Cache")
                    }
                }
                .disabled(isClearing)
                Button("Recalculate") {
                    Task { await refresh() }
                }
            }
        }
        .alert("Unable to Export Log", isPresented: $exportFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("The log is unavailable or the export could not be created. No original file was shared.")
        }
        .navigationTitle("Storage")
        .navigationBarTitleDisplayMode(.inline)
        .miniPlayerTracksScroll()
        .task {
            guard !didLoad else { return }
            didLoad = true
            await refresh()
        }
    }

    private func row(_ title: String, bytes: Int64) -> some View {
        HStack {
            Text(LocalizedStringKey(title))
            Spacer()
            Text(Self.format(bytes))
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
    }

    @MainActor
    private func shareLog(previous: Bool) async {
        guard !exportingLog else { return }
        exportingLog = true
        defer { exportingLog = false }
        do {
            let snapshot = try await FileLog.shared.exportSnapshot(previous: previous)
            presentShareSheet(items: [snapshot], onCompletion: {
                FileLog.shared.releaseSnapshot(snapshot)
            })
        } catch {
            exportFailed = true
        }
        legacyWarning = await FileLog.shared.hasLegacyDiagnosticWarning()
    }

    private func clear() async {
        isClearing = true
        ImagePipeline.shared.configuration.dataCache?.removeAll()
        ImagePipeline.shared.configuration.imageCache?.removeAll()
        AsyncImageView.clearArtworkCache()
        URLCache.shared.removeAllCachedResponses()
        await MetadataCache.shared.clear()
        await AlbumCoverStore.shared.clear()
        Self.removeDirectory(Self.caches.appendingPathComponent("sync-debug"))
        Self.removeDirectory(Self.documents.appendingPathComponent("sync-debug"))
        await refresh()
        isClearing = false
    }

    private func refresh() async {
        sizes = await Task.detached(priority: .utility) { Self.computeSizes() }.value
        legacyWarning = await FileLog.shared.hasLegacyDiagnosticWarning()
    }

    // MARK: - Sizes

    private struct Breakdown {
        var images: Int64 = 0
        var metadata: Int64 = 0
        var http: Int64 = 0
        var logs: Int64 = 0
        var diagnostics: Int64 = 0
        var downloads: Int64 = 0
    }

    nonisolated private static var caches: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
    }

    nonisolated private static var documents: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
    }

    nonisolated private static func computeSizes() -> Breakdown {
        var result = Breakdown()
        result.images = directorySize(caches.appendingPathComponent("com.cl0udly.apollo.nuke"))
        result.metadata = fileSize(caches.appendingPathComponent("metadata-cache.json"))
            + fileSize(caches.appendingPathComponent("album-covers.json"))
        result.http = Int64(URLCache.shared.currentDiskUsage)
        if let current = FileLog.shared.fileURL {
            result.logs = directorySize(current.deletingLastPathComponent())
        }
        // Count residual legacy files without deleting or sharing them.
        result.logs += fileSize(documents.appendingPathComponent("log.txt"))
            + fileSize(documents.appendingPathComponent("log.previous.txt"))
        result.diagnostics = directorySize(documents.appendingPathComponent("sync-debug"))
        result.downloads = directorySize(documents.appendingPathComponent("Downloads"))
        return result
    }

    nonisolated private static func fileSize(_ url: URL) -> Int64 {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey])
        return Int64(values?.fileSize ?? 0)
    }

    nonisolated private static func directorySize(_ url: URL) -> Int64 {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in enumerator {
            let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            if values?.isRegularFile == true {
                total += Int64(values?.fileSize ?? 0)
            }
        }
        return total
    }

    nonisolated private static func removeDirectory(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
    }

    nonisolated private static func format(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useKB, .useMB, .useGB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }
}
