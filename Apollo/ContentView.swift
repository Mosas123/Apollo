//
//  ContentView.swift
//  Apollo
//
//  Created by 686udjie on 28/06/2026.
//

import Combine
import SwiftUI
import UIKit

struct ContentView: View {
    @Environment(SettingsStore.self) private var settings
    @Environment(\.colorScheme) private var colorScheme
    @State private var nowPlaying = NowPlaying.shared
    @State private var selectedTab = SettingsStore.shared.defaultTab
    @State private var sheet = PlayerSheetState.shared
    @State private var scrollState = MiniPlayerScrollState()
    @State private var sheetTransitionGeneration = 0
    @State private var collapseFallbackTask: Task<Void, Never>?
    @ObservedObject private var downloadManager = DownloadManager.shared
    @Namespace private var playerArtworkNamespace
    private let deezerSession: DeezerCatalogueScreenSession?

    init(deezerSession: DeezerCatalogueScreenSession? = nil) {
        self.deezerSession = deezerSession
    }

    var body: some View {
        ZStack {
            // Full-bleed app background behind everything (covers the status
            // bar / Dynamic Island and the home indicator area).
            backgroundLayer

            tabContent
                .allowsHitTesting(!sheet.isExpanded || sheet.isCollapsing)
                .accessibilityHidden(sheet.isExpanded && !sheet.isCollapsing)

            if sheet.isExpanded {
                let dismissProgress = min(1, max(0, sheet.dragOffset / 300))
                Color.black
                    .opacity(sheet.isCollapsing ? 0 : 0.35 * (1 - dismissProgress))
                    .ignoresSafeArea(.container, edges: .all)
                    .allowsHitTesting(false)

                FullPlayerView(artworkNamespace: playerArtworkNamespace, usesDarkArtwork: colorScheme == .dark, onCollapse: collapsePlayer)
                    .allowsHitTesting(!sheet.isCollapsing)
                    .accessibilityHidden(sheet.isCollapsing)
                    .ignoresSafeArea(.container, edges: .all)
                    .transition(.move(edge: .bottom))
            }
        }
        .background {
            Color(.systemBackground)
                .ignoresSafeArea(.container, edges: .all)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // The full player is a sibling of the tabs, not a child of Library.
        .environment(\.deezerDetails,deezerSession?.details)
        .environment(scrollState)
        .onAppear {
            if selectedTab == 1 && !settings.showRadioTab { selectedTab = 0 }
            if selectedTab == 4 && !settings.showExploreTab { selectedTab = 0 }
            AppRouter.shared.selectedTabIndex = selectedTab
        }
        .onChange(of: settings.showRadioTab) { _, shown in
            if !shown, selectedTab == 1 { selectedTab = 0 }
        }
        .onChange(of: settings.showExploreTab) { _, shown in
            if !shown, selectedTab == 4 { selectedTab = 0 }
        }
        .onChange(of: selectedTab) { _, newValue in
            AppRouter.shared.selectedTabIndex = newValue
        }
        .onReceive(AppRouter.shared.$activeRoute) { route in
            // A detail page was opened from an overlay: collapse the player so
            // the pushed page is visible underneath.
            if route != nil, sheet.isExpanded {
                collapsePlayer()
            }
        }
        .onReceive(AppRouter.shared.$playerExpandToken.dropFirst()) { _ in
            expandPlayer(dismissKeyboard: false)
        }
        .alert(
            "Download lossless file?",
            isPresented: Binding(
                get: { downloadManager.largeDownloadRequest != nil },
                set: { presented in
                    if !presented { downloadManager.cancelLargeDownload() }
                }
            )
        ) {
            Button("Download") { downloadManager.confirmLargeDownload() }
            Button("Cancel", role: .cancel) { downloadManager.cancelLargeDownload() }
        } message: {
            if let request = downloadManager.largeDownloadRequest {
                Text("\(request.artist) — \(request.title)\n\(request.quality ?? "FLAC") · ~\(request.megabytes) MB")
            }
        }
        .task {
            // Load installed add-ons early: FLAC/CD/Atmos settings depend on it.
            _ = MusicAddonsStore.shared
            await PlaybackManager.shared.startQueueObserver()
            await MusicAddonsStore.shared.refreshAll()
        }
        .simultaneousGesture(backSwipeGesture)
    }

    private var tabSelection: Binding<Int> {
        Binding(
            get: { selectedTab },
            set: { newValue in
                if newValue == 3 && selectedTab == 3 {
                    AppRouter.shared.triggerSearchReselect()
                }
                selectedTab = newValue
            }
        )
    }

    private var tabContent: some View {
        TabView(selection: tabSelection) {
            Tab("Home", systemImage: "house.fill", value: 0) {
                HomeScreenView(deezerDiscovery:deezerSession.map { DeezerProgressiveDiscovery(client:$0.client) })
            }

            if settings.showRadioTab {
                Tab("Radio", systemImage: "dot.radiowaves.left.and.right", value: 1) {
                    RadioView()
                }
            }

            Tab("Library", systemImage: "music.note.square.stack", value: 2) {
                LibraryView()
            }

            if settings.showExploreTab {
                Tab("Explore", systemImage: "flame", value: 4) {
                    ExploreView(deezerDiscovery:deezerSession.map { DeezerProgressiveDiscovery(client:$0.client) })
                }
            }

            Tab("Search", systemImage: "magnifyingglass", value: 3, role: .search) {
                SearchView(deezerScreen:deezerSession?.screen)
            }
        }
        .background {
            SearchTabReselectObserver(isSearchSelected: selectedTab == 3) {
                AppRouter.shared.triggerSearchReselect()
            }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
        .tabViewBottomAccessory(isEnabled: nowPlaying.isBarPresented) {
            MiniPlayerBarView(artworkNamespace: playerArtworkNamespace, onExpand: {
                expandPlayer(dismissKeyboard: true)
            })
        }
        .background {
            backgroundLayer
        }
    }

    private func expandPlayer(dismissKeyboard: Bool) {
        if dismissKeyboard {
            // Dismiss the keyboard before expanding the player so the reveal is visible on the first tap.
            UIApplication.shared.sendAction(
                #selector(UIResponder.resignFirstResponder),
                to: nil,
                from: nil,
                for: nil
            )
        }
        sheetTransitionGeneration += 1
        collapseFallbackTask?.cancel()
        collapseFallbackTask = nil
        sheet.isCollapsing = false
        sheet.dragOffset = 0
        sheet.hasExpandedArtwork = true
        withAnimation(.smooth(duration: 0.3)) {
            sheet.isExpanded = true
        }
    }

    private func collapsePlayer() {
        guard sheet.isExpanded, !sheet.isCollapsing else { return }
        sheetTransitionGeneration += 1
        let generation = sheetTransitionGeneration
        collapseFallbackTask?.cancel()
        collapseFallbackTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled else { return }
            finishCollapse(generation: generation)
        }
        withAnimation(.spring(duration: 0.38, bounce: 0.06), completionCriteria: .logicallyComplete) {
            sheet.isCollapsing = true
            // FullPlayerView contracts to the measured accessory frame.
            sheet.dragOffset = 0
        } completion: {
            finishCollapse(generation: generation)
        }
    }

    private func finishCollapse(generation: Int) {
        guard sheetTransitionGeneration == generation else { return }
        collapseFallbackTask?.cancel()
        collapseFallbackTask = nil
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            sheet.isExpanded = false
            sheet.dragOffset = 0
            sheet.isCollapsing = false
        }
    }

    private var backSwipeGesture: some Gesture {
        DragGesture(minimumDistance: 20)
            .onEnded { value in
                let isHorizontal = abs(value.translation.width) > abs(value.translation.height)
                guard !sheet.isExpanded,
                      value.startLocation.x <= 28,
                      isHorizontal,
                      value.translation.width > 80 else { return }

                let router = AppRouter.shared
                let depth = router.activePathDepth
                guard depth > 0 else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    guard !sheet.isExpanded, router.activePathDepth == depth else { return }
                    router.popActiveRoute()
                }
            }
    }

    @ViewBuilder
    private var backgroundLayer: some View {
        if sheet.isExpanded || sheet.dragOffset > 0 {
            Color(.systemBackground)
                .ignoresSafeArea(.container)
        } else if settings.playerBackgroundStyle == .solid {
            Color.black.ignoresSafeArea(.container)
        } else if let accent = nowPlaying.accentColor {
            accent
                .opacity(0.06)
                .ignoresSafeArea(.container)
                .animation(.easeInOut(duration: 0.8), value: nowPlaying.accentColor)
        }
    }
}

#Preview {
    ContentView()
}

/// Detects taps on the detached search tab button when Search is already active,
/// since SwiftUI's `TabView(selection:)` does not invoke its setter on re-selection.
private struct SearchTabReselectObserver: UIViewControllerRepresentable {
    let isSearchSelected: Bool
    let onSearchReselect: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(isSearchSelected: isSearchSelected, onSearchReselect: onSearchReselect)
    }

    func makeUIViewController(context: Context) -> ObserverViewController {
        let controller = ObserverViewController()
        controller.coordinator = context.coordinator
        return controller
    }

    func updateUIViewController(_ uiViewController: ObserverViewController, context: Context) {
        context.coordinator.isSearchSelected = isSearchSelected
        context.coordinator.onSearchReselect = onSearchReselect
        uiViewController.attachIfNeeded()
    }

    final class ObserverViewController: UIViewController {
        weak var coordinator: Coordinator?

        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            attachIfNeeded()
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            attachIfNeeded()
        }

        func attachIfNeeded() {
            guard let coordinator else { return }
            DispatchQueue.main.async { [weak self, weak coordinator] in
                guard let self, let coordinator,
                      let tabBar = self.findTabBarController()?.tabBar,
                      coordinator.observedTabBar !== tabBar else { return }
                coordinator.attach(to: tabBar)
            }
        }

        private func findTabBarController() -> UITabBarController? {
            var current: UIViewController? = self
            while let candidate = current {
                if let tabBarController = candidate as? UITabBarController {
                    return tabBarController
                }
                current = candidate.parent
            }
            return findTabBarController(in: view.window?.rootViewController)
        }

        private func findTabBarController(in root: UIViewController?) -> UITabBarController? {
            guard let root else { return nil }
            if let tabBarController = root as? UITabBarController {
                return tabBarController
            }
            for child in root.children {
                if let found = findTabBarController(in: child) {
                    return found
                }
            }
            return nil
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var isSearchSelected: Bool
        var onSearchReselect: () -> Void
        weak var observedTabBar: UITabBar?
        private weak var tapGesture: UITapGestureRecognizer?

        init(isSearchSelected: Bool, onSearchReselect: @escaping () -> Void) {
            self.isSearchSelected = isSearchSelected
            self.onSearchReselect = onSearchReselect
        }

        func attach(to tabBar: UITabBar) {
            if let oldTabBar = observedTabBar, let oldGesture = tapGesture {
                oldTabBar.removeGestureRecognizer(oldGesture)
            }
            let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
            tap.cancelsTouchesInView = false
            tap.delaysTouchesBegan = false
            tap.delaysTouchesEnded = false
            tap.delegate = self
            tabBar.addGestureRecognizer(tap)
            observedTabBar = tabBar
            tapGesture = tap
        }

        @objc private func handleTap(_ recognizer: UITapGestureRecognizer) {
            guard recognizer.state == .ended, isSearchSelected else { return }
            onSearchReselect()
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard isSearchSelected, let tabBar = observedTabBar else { return false }
            let point = touch.location(in: tabBar)
            return isSearchButtonHit(point, in: tabBar)
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            true
        }

        private func isSearchButtonHit(_ point: CGPoint, in tabBar: UITabBar) -> Bool {
            let auxiliaryViews = tabBar.subviews.filter {
                !$0.isHidden && $0.alpha > 0.01 &&
                String(describing: type(of: $0)).contains("Auxiliary")
            }
            if !auxiliaryViews.isEmpty {
                return auxiliaryViews.contains { $0.frame.contains(point) }
            }

            // Fallback if UIKit renames the auxiliary container: match a compact trailing control.
            guard let hitView = tabBar.hitTest(point, with: nil),
                  let control = sequence(first: hitView, next: { $0.superview }).first(where: { $0 is UIControl }) else {
                return false
            }
            let frameInTabBar = control.convert(control.bounds, to: tabBar)
            let isRTL = tabBar.effectiveUserInterfaceLayoutDirection == .rightToLeft
            let isOnSearchEdge = isRTL
                ? frameInTabBar.maxX <= tabBar.bounds.width * 0.3
                : frameInTabBar.minX >= tabBar.bounds.width * 0.7
            return isOnSearchEdge && frameInTabBar.width <= 80
        }
    }
}
