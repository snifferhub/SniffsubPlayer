import ComposeApp
import SwiftUI

@MainActor
struct ContentView: View {
    private struct PlayerPresentation: Identifiable {
        let id = UUID()
        let candidate: ComposeApp.MediaCandidate
    }

    @StateObject private var adBlockManager: AdBlockManager
    @StateObject private var browser: AppleBrowserModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var showingSettings = false
    @State private var selectedCandidate: PlayerPresentation?

    init() {
        let manager = AdBlockManager()
        _adBlockManager = StateObject(wrappedValue: manager)
        _browser = StateObject(wrappedValue: AppleBrowserModel(adBlockManager: manager))
    }

    var body: some View {
        AppleBrowserScreen(model: browser, onOpenSettings: { showingSettings = true }) { candidate in
            browser.host.dismissCandidates()
            browser.host.stopSniffing()
            selectedCandidate = PlayerPresentation(candidate: candidate)
        }
        .sheet(isPresented: $showingSettings) {
            AppleSettingsScreen(
                model: browser,
                adBlockManager: adBlockManager,
                onDone: { showingSettings = false }
            ) { bookmark in
                browser.host.loadAddress(address: bookmark.url)
                showingSettings = false
            }
        }
        .fullScreenCover(item: $selectedCandidate) { presentation in
            PlayerView(candidate: presentation.candidate)
        }
        .onAppear {
            updateBrowserActivity()
        }
        .onChange(of: showingSettings) { _ in updateBrowserActivity() }
        .onChange(of: scenePhase) { _ in updateBrowserActivity() }
        .onChange(of: selectedCandidate?.id) { _ in updateBrowserActivity() }
        .onReceive(adBlockManager.$ruleRevision) { revision in
            browser.host.setFilterRevision(value: Int64(revision))
        }
        .task { await adBlockManager.refreshIfNeeded() }
        .alert("操作失败", isPresented: Binding(
            get: { browser.errorMessage != nil },
            set: { if !$0 { browser.errorMessage = nil } }
        )) {
            Button("确定", role: .cancel) { browser.errorMessage = nil }
        } message: {
            Text(browser.errorMessage ?? "")
        }
    }

    private func updateBrowserActivity() {
        browser.host.setActive(value: scenePhase == .active && !showingSettings && selectedCandidate == nil)
        if showingSettings { browser.host.dismissCandidates() }
    }
}
