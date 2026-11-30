import SwiftUI
import UIKit

/// Settings → Player → Radio → Radio diagnostics: what the radio is doing,
/// in plain numbers, with a report to copy into a bug report. The report
/// stays in English so anyone can read it when it is shared.
struct RadioDiagnosticsView: View {
    @State private var diagnostics = RadioDiagnostics.empty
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
                Text("Shows the radio playing now, or the last one. Copy the report to attach it to a bug report.")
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
        .navigationTitle("Radio diagnostics")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            // Live while open: cheap, local numbers only.
            while !Task.isCancelled {
                diagnostics = RadioSession.shared.diagnostics()
                try? await Task.sleep(for: .seconds(2))
            }
        }
        .onChange(of: copied) { _, isCopied in
            guard isCopied else { return }
            Task {
                try? await Task.sleep(for: .seconds(2))
                copied = false
            }
        }
    }
}
