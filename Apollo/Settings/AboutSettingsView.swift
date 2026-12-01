//
//  AboutSettingsView.swift
//  Apollo
//
//  Created by 686udjie on 26/08/2026.
//

import SwiftUI

struct AboutSettingsView: View {
    @Environment(\.settingsStore) private var settings
    @State private var secretTaps = SecretTapCounter()

    var body: some View {
        List {
            Section {
                if let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String {
                    HStack {
                        Text("Version")
                        Spacer()
                        Text(version)
                            .foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        // Seven quick taps flip the hidden developer mode.
                        if secretTaps.tap(at: Date()) {
                            settings.developerMode.toggle()
                        }
                    }
                    .sensoryFeedback(.success, trigger: settings.developerMode)
                }
            } footer: {
                if settings.developerMode {
                    Text("Developer mode is on")
                }
            }
        }
        .navigationTitle("About")
        .navigationBarTitleDisplayMode(.inline)
        .miniPlayerTracksScroll()
    }
}
