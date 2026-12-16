import SwiftUI

enum NewUITab: Hashable {
    case home, search, library
}

struct NewUIRootView: View {
    let deezerSession: DeezerCatalogueScreenSession?

    @Environment(SettingsStore.self) private var settings
    @State private var tab: NewUITab = .home
    @State private var showPlayer = false
    @State private var nowPlaying = NowPlaying.shared

    var body: some View {
        TabView(selection: $tab) {
            Tab("Home", systemImage: "house.fill", value: NewUITab.home) {
                NewUIHomeView(deezerSession: deezerSession)
            }
            Tab("Search", systemImage: "magnifyingglass", value: NewUITab.search, role: .search) {
                NewUISearchView(deezerSession: deezerSession)
            }
            Tab("Library", systemImage: "music.note.list", value: NewUITab.library) {
                NewUILibraryView(deezerSession: deezerSession)
            }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
        .tabViewBottomAccessory(isEnabled: nowPlaying.isBarPresented) {
            NewUIMiniPlayer { showPlayer = true }
        }
        .tint(Mono.text)
        .background(Mono.black.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .fullScreenCover(isPresented: $showPlayer) {
            NewUIFullPlayerView()
        }
    }
}
