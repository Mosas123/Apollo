import SwiftUI

struct PlaylistImportView: View {
    @State private var isPickingFile = false
    @State private var isImporting = false
    @State private var summary: PlaylistImportSummary?
    @State private var errorMessage: String?

    var body: some View {
        List {
            Section {
                Text("Choose a playlist CSV with song title and artist columns. Album, duration and ISRC help identify recordings in Deezer. The file is read on your device; track metadata is queried against the catalogue.")
                    .font(.footnote)
            } header: {
                Text("From another platform")
            } footer: {
                Text("Export your playlist as CSV from any service. External track IDs and audio URLs are ignored.")
            }

            Section {
                Button {
                    isPickingFile = true
                } label: {
                    Label(isImporting ? "Importing…" : "Choose CSV file", systemImage: "doc.badge.plus")
                }
                .disabled(isImporting)
            }

            if let summary {
                Section("Imported") {
                    LabeledContent("Playlist", value: summary.playlistName)
                    LabeledContent("Songs", value: "\(summary.imported)")
                    if summary.skipped > 0 {
                        LabeledContent("Skipped", value: "\(summary.skipped)")
                    }
                    NavigationLink("Open playlist") {
                        PlaylistDetailView(playlistId: summary.playlistID)
                    }
                }
            }

            if let errorMessage {
                Section {
                    Text(errorMessage)
                        .foregroundStyle(.red)
                }
            }
        }
        .navigationTitle("Import playlist")
        .navigationBarTitleDisplayMode(.inline)
        .documentImporter(
            isPresented: $isPickingFile,
            allowsMultipleSelection: false
        ) { urls in
            handlePickedURLs(urls)
        }
        .miniPlayerTracksScroll()
    }

    private func handlePickedURLs(_ urls: [URL]) {
        guard let url = urls.first else { return }
        let ext = url.pathExtension.lowercased()
        guard ext == "csv" || ext == "txt" || ext == "tsv" || ext.isEmpty else {
            errorMessage = ext == "zip"
                ? "Choose a single playlist CSV file. Unzip the archive first."
                : "Choose a CSV playlist file (.csv or .txt)."
            return
        }
        isImporting = true
        errorMessage = nil
        summary = nil
        Task {
            do {
                let imported = try await PlaylistImportService().importFile(at: url)
                await MainActor.run {
                    summary = imported
                    isImporting = false
                }
            } catch {
                await MainActor.run {
                    errorMessage = error.localizedDescription
                    isImporting = false
                }
            }
        }
    }
}
