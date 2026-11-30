import SwiftUI
import UIKit

/// Settings → Player → Radio → Brain diagnostics (developer mode only): what
/// the brain has concluded about the listener, the evidence behind each
/// conclusion and why. The report stays in English so anyone can read it
/// when it is shared.
struct BrainDiagnosticsView: View {
    @State private var diagnostics = BrainDiagnostics.empty
    @State private var copied = false

    var body: some View {
        List {
            Section {
                Button {
                    UIPasteboard.general.string = diagnostics.report
                    copied = true
                } label: {
                    if copied {
                        Label("Copied", systemImage: "checkmark")
                    } else {
                        Label("Copy report", systemImage: "doc.on.doc")
                    }
                }
            } footer: {
                Text("What Apollo has learned on this iPhone. Conclusions need several sessions and fade if your listening changes.")
            }

            ForEach(diagnostics.sections, id: \.title) { section in
                Section {
                    ForEach(Array(section.lines.enumerated()), id: \.offset) { _, line in
                        Text(verbatim: line)
                            .font(.footnote.monospaced())
                            .textSelection(.enabled)
                    }
                } header: {
                    Text(verbatim: section.title)
                }
            }
        }
        .navigationTitle("Brain diagnostics")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .refreshable { await load() }
        .onChange(of: copied) { _, isCopied in
            guard isCopied else { return }
            Task {
                try? await Task.sleep(for: .seconds(2))
                copied = false
            }
        }
    }

    private func load() async {
        let model = await BrainModelStore.shared.model(refresh: true)
        diagnostics = BrainDiagnostics(model, blocks: BrainBlockStore.shared.blocks)
    }
}
