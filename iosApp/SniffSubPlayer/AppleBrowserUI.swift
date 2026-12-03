import ComposeApp
import SwiftUI
import WebKit

/// Observes shared Kotlin state; all Apple controls and navigation are rendered by SwiftUI.
@MainActor
final class AppleBrowserModel: ObservableObject {
    let host: IosBrowserHost
    @Published private(set) var state: BrowserUiState
    @Published private(set) var tabs: BrowserTabsState
    @Published private(set) var preferences: AppPreferences
    @Published var errorMessage: String?
    private weak var adBlockManager: AdBlockManager?
    private let callbacks = BrowserCallbacks()

    init(adBlockManager: AdBlockManager) {
        let host = IosBrowserHost()
        self.host = host
        state = host.currentState()
        tabs = host.currentTabs()
        preferences = host.currentPreferences()
        self.adBlockManager = adBlockManager
        callbacks.owner = self
        host.start(callbacks: callbacks)
    }

    deinit { host.close() }

    var currentURL: String { state.currentPageUrl.isEmpty ? state.address : state.currentPageUrl }
    var isBookmarked: Bool { preferences.bookmarks.contains { $0.url == currentURL } }

    @MainActor
    private final class BrowserCallbacks: NSObject, @preconcurrency IosBrowserCallbacks {
        weak var owner: AppleBrowserModel?

        func stateChanged(state: BrowserUiState, tabs: BrowserTabsState, preferences: AppPreferences) {
            owner?.state = state
            owner?.tabs = tabs
            owner?.preferences = preferences
        }

        func reportError(message: String) { owner?.errorMessage = message }

        func configureWebView(view: WKWebView, onReady: @escaping () -> Void) {
            if #available(iOS 26.0, *) {
                view.scrollView.bottomEdgeEffect.isHidden = true
            }
            guard let manager = owner?.adBlockManager else { onReady(); return }
            manager.applyRules(to: view.configuration.userContentController, completion: onReady)
        }
    }
}

private struct NativeBrowserView: UIViewControllerRepresentable {
    let host: IosBrowserHost

    func makeUIViewController(context: Context) -> UIViewController { host.createViewController() }
    func updateUIViewController(_ controller: UIViewController, context: Context) {}
    // The model retains the workspace across tab switches and modal presentations.
}

struct AppleBrowserScreen: View {
    @ObservedObject var model: AppleBrowserModel
    let onOpenSettings: () -> Void
    let onOpenCandidate: (ComposeApp.MediaCandidate) -> Void
    @State private var address = ""
    @State private var sheet: BrowserSheet?
    @State private var pendingCandidate: ComposeApp.MediaCandidate?
    @FocusState private var addressFocused: Bool

    private enum BrowserSheet: String, Identifiable {
        case tabs, bookmarks
        var id: String { rawValue }
    }

    private var hlsCandidates: [ComposeApp.MediaCandidate] {
        model.state.candidates.filter { $0.kind == .hls }
    }

    private var otherCandidates: [ComposeApp.MediaCandidate] {
        model.state.candidates.filter { $0.kind != .hls }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                NativeBrowserView(host: model.host)
                if model.currentURL.isEmpty { startPage }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(uiColor: .systemBackground))
            .toolbar(.hidden, for: .navigationBar)
            .safeAreaInset(edge: .bottom, spacing: 0) { browserDock }
            .overlay(alignment: .top) {
                if let message = model.state.transientMessage {
                    Text(message)
                        .font(.callout)
                        .padding(.horizontal, 16).padding(.vertical, 10)
                        .background(.regularMaterial, in: Capsule())
                        .padding(.top, 12)
                        .allowsHitTesting(false)
                        .task(id: model.state.transientMessageRevision) {
                            do { try await Task.sleep(nanoseconds: 2_000_000_000) }
                            catch { return }
                            model.host.clearMessage()
                        }
                }
            }
            .onAppear { if !addressFocused { address = model.currentURL } }
            .onDisappear { addressFocused = false }
            .onChange(of: model.currentURL) { value in
                if !addressFocused { address = value }
            }
            .onChange(of: addressFocused) { focused in
                if !focused { address = model.currentURL }
            }
            .sheet(item: $sheet) { destination in
                switch destination {
                case .tabs: tabList
                case .bookmarks:
                    AppleBookmarksScreen(model: model, isModal: true) { bookmark in
                        sheet = nil
                        model.host.loadAddress(address: bookmark.url)
                    }
                }
            }
            .sheet(isPresented: Binding(
                get: { model.state.candidateSheetVisible },
                set: { if !$0 { model.host.dismissCandidates() } }
            ), onDismiss: {
                if let candidate = pendingCandidate {
                    pendingCandidate = nil
                    onOpenCandidate(candidate)
                }
            }) {
                candidatePresentation
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            }
        }
    }

    private var browserDock: some View {
        Group {
            if #available(iOS 26.0, *) {
                GlassEffectContainer(spacing: 6) { dockControls }
            } else {
                dockControls
            }
        }
        .font(.system(size: 17, weight: .medium))
        .buttonStyle(.plain)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: 820)
        .frame(maxWidth: .infinity)
        .background {
            LinearGradient(
                colors: [Color(uiColor: .systemBackground).opacity(0), Color(uiColor: .systemBackground).opacity(0.94)],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea(edges: .bottom)
        }
    }

    private var dockControls: some View {
        HStack(spacing: 8) {
            if !addressFocused {
                Button {
                    model.host.goBack()
                } label: {
                    Image(systemName: "chevron.backward")
                        .frame(width: 44, height: 50)
                }
                .disabled(!model.state.canGoBack)
                .accessibilityLabel("后退")
                .modifier(BrowserChrome())
            }

            addressBar
                .frame(maxWidth: .infinity)
                .layoutPriority(1)

            if addressFocused {
                Button {
                    addressFocused = false
                } label: {
                    Image(systemName: "checkmark")
                        .frame(width: 44, height: 50)
                }
                .accessibilityLabel("结束编辑")
                .modifier(BrowserChrome())
            } else {
                browserMenu
                    .modifier(BrowserChrome())
                Button(action: findVideo) {
                    ZStack(alignment: .topTrailing) {
                        Image(systemName: "play.fill")
                            .font(.system(size: 19, weight: .semibold))
                            .frame(width: 50, height: 50)
                        if !hlsCandidates.isEmpty {
                            Text("\(hlsCandidates.count)")
                                .font(.system(size: 10, weight: .bold, design: .rounded))
                                .padding(4)
                                .background(.white, in: Circle())
                                .foregroundStyle(Color.accentColor)
                                .offset(x: 3, y: -3)
                        }
                    }
                    .foregroundStyle(.white)
                    .background(Color.accentColor, in: Circle())
                }
                .disabled(model.state.loading)
                .opacity(model.state.loading ? 0.45 : 1)
                .accessibilityLabel(model.currentURL.isEmpty ? "打开视频链接" : "查找网页视频")
                .accessibilityValue("\(hlsCandidates.count) 个 m3u8 视频")
            }
        }
    }

    private var addressBar: some View {
        HStack(spacing: 0) {
            if addressFocused {
                TextField("搜索或输入网址", text: $address)
                    .keyboardType(.webSearch)
                    .textContentType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.go)
                    .focused($addressFocused)
                    .onSubmit(submitAddress)
                    .accessibilityLabel("网址、m3u8 链接或搜索关键词")
                    .padding(.leading, 16)
                Button { address = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                        .frame(width: 44, height: 50)
                }
                .accessibilityLabel("清空地址")
            } else {
                Button(action: focusAddress) {
                    Text(model.currentURL.isEmpty ? "网址或 m3u8" : AddressNormalizerKt.addressDisplayText(url: model.currentURL))
                        .font(.subheadline)
                        .foregroundStyle(model.currentURL.isEmpty ? .secondary : .primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: .infinity, minHeight: 50)
                        .padding(.leading, 12)
                        .padding(.trailing, model.currentURL.isEmpty ? 12 : 0)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("编辑网址")
                .accessibilityValue(model.currentURL)
                if !model.currentURL.isEmpty {
                    Button {
                        if model.state.loading { model.host.stopLoading() }
                        else { model.host.reload() }
                    } label: {
                        Image(systemName: model.state.loading ? "xmark" : "arrow.clockwise")
                            .font(.system(size: 14, weight: .medium))
                            .frame(width: 44, height: 50)
                    }
                    .accessibilityLabel(model.state.loading ? "停止加载" : "重新加载")
                }
            }
        }
        .modifier(BrowserChrome())
        .overlay(alignment: .bottom) {
            if model.state.loading {
                GeometryReader { geometry in
                    Capsule()
                        .fill(Color.accentColor)
                        .frame(width: geometry.size.width * model.state.progress, height: 2)
                }
                .frame(height: 2)
                .padding(.horizontal, 20)
                .accessibilityLabel("网页加载进度")
                .accessibilityValue("\(Int(model.state.progress * 100))%")
            }
        }
    }

    private var browserMenu: some View {
        Menu {
            Button { model.host.goForward() } label: {
                Label("前进", systemImage: "chevron.forward")
            }
            .disabled(!model.state.canGoForward)
            Button { sheet = .tabs } label: {
                Label("标签页（\(model.tabs.tabs.count)）", systemImage: "square.on.square")
            }
            Button { model.host.addTab() } label: {
                Label("新建标签页", systemImage: "plus")
            }
            .disabled(model.tabs.tabs.count >= 12)
            Divider()
            Button { model.host.toggleBookmark() } label: {
                Label(model.isBookmarked ? "取消收藏" : "收藏网页",
                      systemImage: model.isBookmarked ? "bookmark.slash" : "bookmark")
            }
            .disabled(model.currentURL.isEmpty)
            Button { sheet = .bookmarks } label: { Label("收藏夹", systemImage: "book") }
            if let url = URL(string: model.currentURL), !model.currentURL.isEmpty {
                ShareLink(item: url) { Label("分享网页", systemImage: "square.and.arrow.up") }
            }
            Divider()
            Button(action: onOpenSettings) { Label("设置", systemImage: "gearshape") }
        } label: {
            Image(systemName: "ellipsis")
                .frame(width: 44, height: 50)
        }
        .accessibilityLabel("网页工具与设置")
    }

    private var startPage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 32) {
                Text("播放器")
                    .font(.system(.largeTitle, design: .rounded, weight: .bold))
                    .padding(.top, 24)

                Button(action: focusAddress) {
                    VStack(alignment: .leading, spacing: 40) {
                        Image(systemName: "play.fill")
                            .font(.system(size: 28, weight: .semibold))
                            .frame(width: 72, height: 72)
                            .background(.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 24))
                        HStack {
                            Text("打开视频链接")
                                .font(.title2.bold())
                            Spacer()
                            Image(systemName: "arrow.up.right")
                                .font(.title3.weight(.semibold))
                        }
                    }
                    .foregroundStyle(.white)
                    .padding(28)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background {
                        RoundedRectangle(cornerRadius: 30, style: .continuous)
                            .fill(LinearGradient(
                                colors: [Color(red: 0.12, green: 0.23, blue: 0.37), Color(red: 0.08, green: 0.12, blue: 0.22)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ))
                    }
                }
                .buttonStyle(.plain)

                if !model.preferences.bookmarks.isEmpty {
                    VStack(alignment: .leading, spacing: 20) {
                        HStack {
                            Text("收藏夹").font(.title2.bold())
                            Spacer()
                            Button { sheet = .bookmarks } label: {
                                Image(systemName: "chevron.right")
                                    .frame(width: 44, height: 44)
                            }
                            .accessibilityLabel("管理收藏夹")
                        }
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 84, maximum: 120))], alignment: .leading, spacing: 24) {
                            ForEach(model.preferences.bookmarks, id: \.id) { bookmark in
                                Button { model.host.loadAddress(address: bookmark.url) } label: {
                                    VStack(spacing: 10) {
                                        Text(String((URL(string: bookmark.url)?.host ?? bookmark.title).prefix(1)).uppercased())
                                            .font(.system(.title, design: .rounded, weight: .semibold))
                                            .foregroundStyle(Color.accentColor)
                                            .frame(width: 60, height: 60)
                                            .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 18))
                                        Text(bookmark.title)
                                            .font(.caption)
                                            .lineLimit(2)
                                            .frame(height: 34, alignment: .top)
                                    }
                                    .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.plain)
                                .contextMenu {
                                    Button(role: .destructive) { model.host.removeBookmark(id: bookmark.id) } label: {
                                        Label("删除收藏", systemImage: "trash")
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: 720, alignment: .leading)
            .padding(24)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Color(uiColor: .systemGroupedBackground))
    }

    private var tabList: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 145, maximum: 280))], spacing: 16) {
                    ForEach(model.tabs.tabs, id: \.id) { tab in
                        VStack(alignment: .leading, spacing: 0) {
                            HStack {
                                Image(systemName: tab.url.isEmpty ? "play.rectangle" : "globe")
                                    .foregroundStyle(Color.accentColor)
                                Spacer()
                                Button { model.host.closeTab(id: tab.id) } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 12, weight: .semibold))
                                        .frame(width: 44, height: 44)
                                        .contentShape(Rectangle())
                                }
                                .accessibilityLabel("关闭\(tab.title.isEmpty ? "标签页" : tab.title)")
                            }
                            .padding(.leading, 16)
                            Button {
                                model.host.selectTab(id: tab.id)
                                sheet = nil
                            } label: {
                                VStack(alignment: .leading, spacing: 10) {
                                    Text(tab.title.isEmpty ? (tab.url.isEmpty ? "播放器" : tab.url) : tab.title)
                                        .font(.headline)
                                        .lineLimit(2)
                                        .frame(maxWidth: .infinity, minHeight: 52, alignment: .topLeading)
                                    Text(tab.url.isEmpty ? "新标签页" : AddressNormalizerKt.addressDisplayText(url: tab.url))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                .padding(16)
                                .contentShape(Rectangle())
                            }
                            .accessibilityAddTraits(tab.id == model.tabs.selectedId ? .isSelected : [])
                        }
                        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 22))
                        .overlay {
                            RoundedRectangle(cornerRadius: 22)
                                .strokeBorder(tab.id == model.tabs.selectedId ? Color.accentColor : .clear, lineWidth: 2)
                        }
                    }
                }
                .buttonStyle(.plain)
                .padding(20)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("标签页")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("完成") { sheet = nil } }
                ToolbarItem(placement: .primaryAction) {
                    Button { model.host.addTab(); sheet = nil } label: { Image(systemName: "plus") }
                        .disabled(model.tabs.tabs.count >= 12)
                        .accessibilityLabel("新建标签页")
                }
            }
        }
    }

    @ViewBuilder
    private var candidatePresentation: some View {
        if #available(iOS 16.4, *) {
            candidateList
                .presentationBackground(.regularMaterial)
        } else {
            candidateList
        }
    }

    private var candidateList: some View {
        NavigationStack {
            List {
                if model.state.snifferEnabled {
                    HStack(spacing: 12) { ProgressView(); Text("正在查找视频") }
                        .listRowBackground(Color.clear)
                }
                if model.state.candidates.isEmpty && !model.state.snifferEnabled {
                    VStack(spacing: 16) {
                        Image(systemName: "play.slash")
                            .font(.system(size: 32, weight: .light))
                            .foregroundStyle(.secondary)
                        Text("未发现视频").font(.headline)
                        Button("重新查找") { model.host.requestSniff() }
                            .buttonStyle(.borderedProminent)
                            .clipShape(Capsule())
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 28)
                        .listRowBackground(Color.clear)
                }
                if !hlsCandidates.isEmpty {
                    Section("m3u8") {
                        ForEach(hlsCandidates, id: \.url) { candidate in
                            candidateRow(candidate)
                        }
                    }
                }
                if !otherCandidates.isEmpty {
                    Section {
                        if hlsCandidates.isEmpty {
                            ForEach(otherCandidates, id: \.url) { candidate in
                                candidateRow(candidate)
                            }
                        } else {
                            DisclosureGroup("其他资源（\(otherCandidates.count)）") {
                                ForEach(otherCandidates, id: \.url) { candidate in
                                    candidateRow(candidate)
                                }
                            }
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .navigationTitle("网页视频")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成") { model.host.dismissCandidates() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button { model.host.requestSniff() } label: {
                            Label("重新查找", systemImage: "arrow.clockwise")
                        }
                        .disabled(model.state.snifferEnabled || model.state.loading)
                        Button(role: .destructive) { model.host.clearCandidates() } label: {
                            Label("清空资源", systemImage: "trash")
                        }
                        .disabled(model.state.candidates.isEmpty)
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("视频资源操作")
                }
            }
        }
    }

    private func candidateRow(_ candidate: ComposeApp.MediaCandidate) -> some View {
        Button {
            pendingCandidate = candidate
            model.host.dismissCandidates()
        } label: {
            HStack(spacing: 14) {
                Image(systemName: "play.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(candidate.kind == .hls ? .white : Color.accentColor)
                    .frame(width: 48, height: 48)
                    .background(candidate.kind == .hls ? Color.accentColor : Color.accentColor.opacity(0.1), in: RoundedRectangle(cornerRadius: 16))
                VStack(alignment: .leading, spacing: 6) {
                    Text(candidate.kind == .hls && !model.state.title.isEmpty ? model.state.title : mediaName(candidate))
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                    Text(candidate.url)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .truncationMode(.middle)
                    MediaKindBadge(kind: candidate.kind)
                }
            }
            .padding(.vertical, 8)
        }
        .accessibilityLabel("播放 \(mediaName(candidate))")
        .contextMenu {
            Button { UIPasteboard.general.string = candidate.url } label: {
                Label("复制链接", systemImage: "doc.on.doc")
            }
            ShareLink(item: candidate.url) { Label("分享链接", systemImage: "square.and.arrow.up") }
        }
    }

    private func mediaName(_ candidate: ComposeApp.MediaCandidate) -> String {
        let name = URL(string: candidate.url)?.lastPathComponent ?? ""
        return name.isEmpty ? candidate.kind.name : name
    }

    private func focusAddress() {
        address = model.currentURL
        addressFocused = true
    }

    private func findVideo() {
        if model.currentURL.isEmpty {
            focusAddress()
        } else {
            addressFocused = false
            model.host.requestSniff()
        }
    }

    private func submitAddress() {
        let input = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty else { return }
        guard let normalized = AddressNormalizerKt.normalizeAddress(input: input) else {
            model.errorMessage = "请输入有效网址"
            return
        }
        addressFocused = false
        let kind = MediaCandidateKt.classifyMedia(url: URL(string: normalized)?.path ?? "")
        if kind == .hls || kind == .mp4 {
            onOpenCandidate(ComposeApp.MediaCandidate(
                url: normalized,
                kind: kind,
                source: "address",
                pageUrl: model.currentURL,
                referer: model.currentURL,
                userAgent: model.preferences.userAgent,
                detectedAtEpochMs: Int64(Date().timeIntervalSince1970 * 1000)
            ))
        } else {
            model.host.loadAddress(address: normalized)
        }
    }
}

private struct BrowserChrome: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular, in: Capsule())
        } else {
            content
                .background(.regularMaterial, in: Capsule())
                .overlay {
                    Capsule().strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5)
                }
                .shadow(color: .black.opacity(0.08), radius: 10, y: 3)
        }
    }
}

private struct MediaKindBadge: View {
    let kind: MediaKind

    private var color: Color {
        // Keep resource badges aligned with the shared Compose candidate list.
        let rgb: UInt32
        switch kind {
        case .hls: rgb = 0x34C759
        case .mp4: rgb = 0x007AFF
        case .dash: rgb = 0xAF52DE
        case .segment: rgb = 0xFF9500
        case .blob: rgb = 0xFF2D55
        default: rgb = 0x8E8E93
        }
        return Color(
            red: Double((rgb >> 16) & 0xFF) / 255,
            green: Double((rgb >> 8) & 0xFF) / 255,
            blue: Double(rgb & 0xFF) / 255
        )
    }

    var body: some View {
        Text(kind == .hls ? "m3u8" : kind.name)
            .font(.caption2.weight(.bold))
            .foregroundStyle(color)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(color.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
            .fixedSize()
    }
}

struct AppleSettingsScreen: View {
    @ObservedObject var model: AppleBrowserModel
    @ObservedObject var adBlockManager: AdBlockManager
    var onDone: (() -> Void)? = nil
    let onOpenBookmark: (ComposeApp.Bookmark) -> Void

    var body: some View {
        NavigationStack {
            Form {
                Section("播放器") {
                    ColorPicker("进度条颜色", selection: playerColor, supportsOpacity: false)
                    Button("恢复默认颜色") { model.host.resetPlayerAccent() }
                }
                Section("浏览器") {
                    NavigationLink("User Agent") { userAgentSettings }
                    NavigationLink {
                        AppleBookmarksScreen(model: model, isModal: false, onOpen: onOpenBookmark)
                    } label: { Label("收藏夹", systemImage: "book") }
                    NavigationLink {
                        AppleAdBlockScreen(manager: adBlockManager)
                    } label: { Label("广告屏蔽", systemImage: "hand.raised") }
                }
                Section("应用") {
                    NavigationLink {
                        AppleAboutScreen()
                    } label: { Label("关于 SniffSubPlayer", systemImage: "info.circle") }
                }
            }
            .navigationTitle("设置")
            .toolbar {
                if let onDone {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成", action: onDone)
                    }
                }
            }
        }
    }

    private var userAgentSettings: some View {
        List {
            ForEach(model.host.userAgentOptions(), id: \.id) { option in
                Button { model.host.setUserAgent(value: option.value) } label: {
                    HStack {
                        Text(option.name).foregroundStyle(.primary)
                        Spacer()
                        if model.preferences.userAgent == option.value {
                            Image(systemName: "checkmark")
                        }
                    }
                }
                .accessibilityAddTraits(model.preferences.userAgent == option.value ? .isSelected : [])
            }
        }
        .navigationTitle("User Agent")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var playerColor: Binding<Color> {
        Binding(get: {
            let rgb = model.preferences.accentArgb
            return Color(red: Double((rgb >> 16) & 255) / 255,
                         green: Double((rgb >> 8) & 255) / 255,
                         blue: Double(rgb & 255) / 255)
        }, set: { color in
            var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
            guard UIColor(color).getRed(&red, green: &green, blue: &blue, alpha: &alpha) else { return }
            let rgb = (Int64((red * 255).rounded()) << 16) |
                (Int64((green * 255).rounded()) << 8) | Int64((blue * 255).rounded())
            model.host.setPlayerAccent(value: rgb)
        })
    }
}

private struct AppleAboutScreen: View {
    private let info = AboutInfo.shared
    private let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"

    var body: some View {
        Form {
            Section {
                LabeledContent("版本", value: version)
                aboutLink("源代码", address: info.sourceUrl)
                aboutLink("版本发布", address: info.releasesUrl)
                aboutLink("开源许可", address: info.licenseUrl, value: info.licenseName)
            }
            Section("开源项目") {
                ForEach(info.iosProjects, id: \.name) { project in
                    aboutLink(project.name, address: project.url)
                }
            }
        }
        .navigationTitle("关于 SniffSubPlayer")
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private func aboutLink(_ title: String, address: String, value: String? = nil) -> some View {
        if let destination = URL(string: address) {
            Link(destination: destination) {
                HStack {
                    Text(title)
                    Spacer()
                    if let value {
                        Text(value).foregroundStyle(.secondary)
                    }
                    Image(systemName: "arrow.up.right")
                        .font(.footnote)
                        .accessibilityHidden(true)
                }
            }
        }
    }
}

struct AppleBookmarksScreen: View {
    @ObservedObject var model: AppleBrowserModel
    let isModal: Bool
    let onOpen: (ComposeApp.Bookmark) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        if isModal {
            NavigationStack { bookmarkList }
        } else {
            bookmarkList
        }
    }

    private var bookmarkList: some View {
        List {
            if model.preferences.bookmarks.isEmpty {
                Text("暂无收藏").foregroundStyle(.secondary)
            }
            ForEach(model.preferences.bookmarks, id: \.id) { bookmark in
                Button {
                    onOpen(bookmark)
                    if !isModal { dismiss() }
                } label: {
                    Label(bookmark.title, systemImage: "globe").foregroundStyle(.primary)
                }
            }
            .onDelete { offsets in
                let ids = offsets.map { model.preferences.bookmarks[$0].id }
                ids.forEach { model.host.removeBookmark(id: $0) }
            }
        }
        .navigationTitle("收藏夹")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if isModal {
                ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() } }
            }
            ToolbarItem(placement: .primaryAction) { EditButton().disabled(model.preferences.bookmarks.isEmpty) }
        }
    }
}

private struct AppleAdBlockScreen: View {
    @ObservedObject var manager: AdBlockManager
    @State private var addingSubscription = false
    @State private var subscriptionURL = ""
    @State private var errorMessage: String?

    var body: some View {
        Form {
            Section {
                Toggle("广告屏蔽", isOn: Binding(get: { manager.isEnabled }, set: manager.setEnabled))
                Toggle("自动更新", isOn: Binding(get: { manager.automaticUpdatesEnabled }, set: manager.setAutomaticUpdatesEnabled))
            }
            Section("订阅") {
                ForEach(manager.subscriptions) { subscription in
                    Toggle(isOn: Binding(
                        get: { manager.subscriptions.first { $0.id == subscription.id }?.isEnabled ?? false },
                        set: { manager.setSubscriptionEnabled(id: subscription.id, enabled: $0) }
                    )) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(subscription.name)
                            Text(verbatim: subscription.urlString)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .lineLimit(nil)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .contextMenu {
                        Button {
                            UIPasteboard.general.string = subscription.urlString
                        } label: {
                            Label("复制链接", systemImage: "doc.on.doc")
                        }
                        ShareLink(item: subscription.urlString) { Label("分享链接", systemImage: "square.and.arrow.up") }
                    }
                }
                .onDelete(perform: manager.removeSubscriptions)
                Button { subscriptionURL = ""; addingSubscription = true } label: {
                    Label("添加订阅", systemImage: "plus")
                }
            }
            Section {
                Button {
                    Task { await manager.updateRules() }
                } label: {
                    HStack {
                        Text("更新规则")
                        Spacer()
                        if manager.isUpdating { ProgressView() }
                    }
                }
                .disabled(manager.isUpdating || manager.subscriptions.allSatisfy { !$0.isEnabled })
                if manager.safariRulesCount > 0 {
                    HStack { Text("规则"); Spacer(); Text(manager.safariRulesCount.formatted()).foregroundStyle(.secondary) }
                }
                if let date = manager.lastUpdatedAt {
                    HStack { Text("上次更新"); Spacer(); Text(date, style: .date).foregroundStyle(.secondary) }
                }
                if manager.configurationNeedsUpdate { Text("待更新").foregroundStyle(.secondary) }
                if case .failed(let message) = manager.updateState {
                    Text(message).foregroundStyle(.red)
                }
            }
        }
        .navigationTitle("广告屏蔽")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $addingSubscription) { addSubscriptionSheet }
    }

    private var addSubscriptionSheet: some View {
        NavigationStack {
            Form {
                TextField("HTTPS 订阅地址", text: $subscriptionURL)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }
            .navigationTitle("添加订阅")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { addingSubscription = false } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("添加") {
                        do {
                            try manager.addSubscription(urlString: subscriptionURL)
                            addingSubscription = false
                        } catch {
                            errorMessage = error.localizedDescription
                        }
                    }
                    .disabled(subscriptionURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .alert("添加失败", isPresented: Binding(
            get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }
        )) {
            Button("确定", role: .cancel) { errorMessage = nil }
        } message: { Text(errorMessage ?? "") }
    }
}
