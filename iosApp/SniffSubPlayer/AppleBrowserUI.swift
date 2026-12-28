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

private struct BrowserAddressField: View {
    @ObservedObject var model: AppleBrowserModel
    let displayAddress: String
    @Binding var isFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState private var pressed = false
    @State private var highlighted = false
    @State private var address = ""

    private var fade: Animation? {
        reduceMotion ? nil : .easeInOut(duration: 0.16)
    }

    var body: some View {
        ZStack {
            Button {
                address = model.currentURL
                isFocused = true
            } label: {
                Text(displayAddress.isEmpty ? String(localized: "Search or enter URL") : displayAddress)
                    .font(.subheadline)
                    .foregroundStyle(displayAddress.isEmpty ? .secondary : .primary)
                    .lineLimit(1)
                    .minimumScaleFactor(displayAddress.isEmpty ? 0.75 : 1)
                    .truncationMode(.middle)
                    .padding(.horizontal, 36)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .simultaneousGesture(DragGesture(minimumDistance: 0).updating($pressed) { _, state, _ in
                state = true
            })
            .offset(x: isFocused && !reduceMotion ? -6 : 0)
            .opacity(isFocused ? 0 : 1)
            .animation(fade, value: isFocused)
            .allowsHitTesting(!isFocused)
            .accessibilityHidden(isFocused)
            .accessibilityLabel("URL or search terms")
            .accessibilityValue(displayAddress)

            AddressEditor(text: $address, focused: $isFocused, submit: submit)
                .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
                .padding(.leading, 32)
                .padding(.trailing, 36)
                .opacity(isFocused ? 1 : 0)
                .animation(fade, value: isFocused)
                .allowsHitTesting(isFocused)
                .accessibilityHidden(!isFocused)
        }
        .frame(height: 44)
        .overlay(alignment: .leading) {
            Image(systemName: "magnifyingglass")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 32)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .overlay(alignment: .trailing) {
            Group {
                if isFocused {
                    Button { address = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                            .frame(width: 36, height: 44)
                    }
                    .accessibilityLabel("Clear address")
                    .opacity(address.isEmpty ? 0 : 1)
                    .disabled(address.isEmpty)
                    .animation(fade, value: address.isEmpty)
                } else if !model.currentURL.isEmpty {
                    Button {
                        if model.state.loading { model.host.stopLoading() }
                        else { model.host.reload() }
                    } label: {
                        Image(systemName: model.state.loading ? "xmark" : "arrow.clockwise")
                            .frame(width: 36, height: 44)
                    }
                    .accessibilityLabel(model.state.loading ? Text("Stop loading") : Text("Reload"))
                }
            }
            .animation(fade, value: isFocused)
        }
        .modifier(ToolbarCapsule())
        .overlay {
            AddressLoadingRing(progress: model.state.progress, isLoading: model.state.loading)
                .id(model.tabs.selectedId)
                .frame(height: ToolbarCapsule.height)
                .opacity(isFocused ? 0.4 : 1)
                .animation(fade, value: isFocused)
                .allowsHitTesting(false)
        }
        .overlay {
            Capsule().fill(.primary.opacity(highlighted ? 0.055 : 0))
                .frame(height: ToolbarCapsule.height)
                .allowsHitTesting(false)
        }
        .scaleEffect(highlighted && !reduceMotion ? 0.985 : 1)
        .onChange(of: pressed) { down in
            // Don't apply the short press animation to the toolbar's expansion on release.
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.08)) { highlighted = down }
        }
    }

    private func submit() {
        let input = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty else { return }
        model.host.loadAddress(address: input)
        isFocused = false
    }
}

// Keep one native editor alive so toolbar animations never recreate the selection or keyboard.
private struct AddressEditor: UIViewRepresentable {
    @Binding var text: String
    @Binding var focused: Bool
    let submit: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UITextField {
        let field = UITextField()
        field.placeholder = String(localized: "Search or enter URL")
        field.accessibilityLabel = String(localized: "URL or search terms")
        field.font = .preferredFont(forTextStyle: .subheadline)
        field.adjustsFontForContentSizeCategory = true
        field.keyboardType = .webSearch
        field.textContentType = .URL
        field.autocapitalizationType = .none
        field.autocorrectionType = .no
        field.returnKeyType = .go
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.delegate = context.coordinator
        field.addTarget(context.coordinator, action: #selector(Coordinator.changed), for: .editingChanged)
        return field
    }

    func updateUIView(_ field: UITextField, context: Context) {
        context.coordinator.editor = self
        if field.text != text { field.text = text }
        if focused && !field.isFirstResponder {
            if field.becomeFirstResponder() {
                field.selectedTextRange = field.textRange(from: field.beginningOfDocument, to: field.endOfDocument)
            }
        } else if !focused && field.isFirstResponder {
            field.resignFirstResponder()
        }
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var editor: AddressEditor
        init(_ editor: AddressEditor) { self.editor = editor }

        @objc func changed(_ field: UITextField) {
            editor.text = field.text ?? ""
        }

        func textFieldDidEndEditing(_ textField: UITextField) {
            if editor.focused { editor.focused = false }
        }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            editor.submit()
            return false
        }
    }
}

private struct AddressLoadingRing: View {
    let progress: Double
    let isLoading: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var displayedProgress = 0.0
    @State private var isVisible = false
    @State private var finishing = false

    private var loadingProgress: Double { min(max(progress, 0), 0.98) }

    var body: some View {
        AddressProgressStroke(
            progress: displayedProgress,
            moving: isVisible && isLoading && !reduceMotion && scenePhase == .active
        )
        .opacity(isVisible ? (finishing ? 1 : 0.82) : 0)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Page loading progress")
        .accessibilityValue(Text(progress, format: .percent.precision(.fractionLength(0))))
        .accessibilityHidden(!isVisible)
        .onChange(of: progress) { _ in
            guard isLoading else { return }
            // A second navigation can reset progress without toggling isLoading.
            withAnimation(reduceMotion || !isVisible ? nil : .easeOut(duration: 0.18)) {
                displayedProgress = loadingProgress
            }
        }
        .task(id: isLoading) {
            if isLoading {
                finishing = false
                withAnimation(isVisible && !reduceMotion ? .easeOut(duration: 0.15) : nil) {
                    displayedProgress = loadingProgress
                }
                guard !isVisible else { return }
                // Fast loads finish before the ring appears.
                do { try await Task.sleep(for: .milliseconds(135)) } catch { return }
                guard !Task.isCancelled else { return }
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.12)) {
                    isVisible = true
                }
                return
            }

            guard isVisible else { return }
            if progress >= 1, !reduceMotion {
                withAnimation(.easeOut(duration: 0.15)) {
                    displayedProgress = 1
                    finishing = true
                }
                do { try await Task.sleep(for: .milliseconds(220)) } catch { return }
            }
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: finishing ? 0.2 : 0.12)) {
                isVisible = false
            }
        }
    }
}

private struct AddressProgressStroke: View, Animatable {
    var progress: CGFloat
    let moving: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    private static let colors: [Color] = [
        Color(red: 0.41, green: 0.87, blue: 1),
        Color(red: 0.36, green: 0.62, blue: 1),
        Color(red: 0.58, green: 0.46, blue: 1),
        Color(red: 0.91, green: 0.65, blue: 0.75),
        Color(red: 1, green: 0.71, blue: 0.53)
    ]

    var body: some View {
        let path = AddressProgressPath()
        ZStack {
            path.trim(from: 0, to: progress)
                .stroke(
                    LinearGradient(colors: Self.colors, startPoint: .bottomLeading, endPoint: .topTrailing),
                    style: StrokeStyle(lineWidth: 1.5, lineCap: .round)
                )
                .opacity(moving ? 0.68 : 1)

            if moving {
                AddressHighlight(progress: progress)
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: moving)
    }
}

private struct AddressHighlight: View {
    let progress: CGFloat
    @State private var lapStart = Date.now

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let perimeter = AddressProgressPath.perimeter(size)
            let lit = perimeter * progress
            let tail = min(84, lit * 0.65)
            let path = AddressProgressPath().path(in: CGRect(origin: .zero, size: size))

            TimelineView(.animation(minimumInterval: 1.0 / 60)) { frame in
                // Measure in points, not fractions of a changing width or loading percentage.
                let elapsed = max(0, frame.date.timeIntervalSince(lapStart))
                let head = elapsed * 260
                Canvas { context, _ in
                    guard lit > 0 else { return }
                    if lit < 56 {
                        context.opacity = 0.65 + 0.3 * sin(elapsed * 5)
                        context.stroke(path.trimmedPath(from: 0, to: progress),
                                       with: .color(.cyan), style: StrokeStyle(lineWidth: 2, lineCap: .round))
                        return
                    }

                    // Reuse each small arc for the colored halo and its brighter core.
                    let segments = 20
                    for i in 0..<segments {
                        let t = CGFloat(i + 1) / CGFloat(segments)
                        let tip = CGFloat(head) - tail * (1 - t)
                        let start = max(0, tip - tail / CGFloat(segments))
                        let end = min(lit, tip)
                        guard end > start else { continue }
                        let segment = path.trimmedPath(from: start / perimeter, to: end / perimeter)
                        let hue = (0.54 + 0.52 * t).truncatingRemainder(dividingBy: 1)
                        let color = Color(hue: hue, saturation: 0.55, brightness: 1)
                        context.stroke(segment, with: .color(color.opacity(0.12 * t)),
                                       style: StrokeStyle(lineWidth: 6, lineCap: .round))
                        context.stroke(segment, with: .color(color.opacity(t)),
                                       style: StrokeStyle(lineWidth: 1.25 + t, lineCap: .round))
                    }
                }
                .onChange(of: lit >= 56 && head >= lit + tail) { finished in
                    if finished { lapStart = frame.date }
                }
            }
        }
    }
}

private struct AddressProgressPath: Shape {
    private static let inset: CGFloat = 1.25

    static func perimeter(_ size: CGSize) -> CGFloat {
        let diameter = size.height - 2 * inset
        guard size.width >= size.height, diameter > 0 else { return 0 }
        return 2 * (size.width - size.height) + .pi * diameter
    }

    func path(in rect: CGRect) -> Path {
        let bounds = rect.insetBy(dx: Self.inset, dy: Self.inset)
        let radius = bounds.height / 2
        guard radius > 0, bounds.width >= bounds.height else { return Path() }

        let left = CGPoint(x: bounds.minX + radius, y: bounds.midY)
        let right = CGPoint(x: bounds.maxX - radius, y: bounds.midY)

        var path = Path()
        path.move(to: CGPoint(x: left.x, y: bounds.maxY))
        path.addRelativeArc(center: left, radius: radius, startAngle: .degrees(90), delta: .degrees(180))
        path.addLine(to: CGPoint(x: right.x, y: bounds.minY))
        path.addRelativeArc(center: right, radius: radius, startAngle: .degrees(270), delta: .degrees(180))
        path.closeSubpath()
        return path
    }
}

private struct BrowserToolbarLayout {
    static let buttonWidth: CGFloat = 44
    let wide: Bool
    let slots: Int

    init(width: CGFloat) {
        wide = width >= 640
        // Reserve space for the address field, outer padding and gaps between capsules.
        let spacing: CGFloat = wide ? 2 * 12 + 5 * 8 : 2 * 6 + 2 * 4
        slots = Int((width - 180 - spacing) / Self.buttonWidth)
    }

    // Back, play, new tab and the menu occupy the first four slots.
    var showsTabs: Bool { slots >= 5 }
    var showsForward: Bool { slots >= 6 }
    var showsBookmarkToggle: Bool { slots >= 7 }
    // Bookmarks and settings replace the menu once one more slot is available.
    var showsAll: Bool { slots >= 8 }
}

struct AppleBrowserScreen: View {
    @ObservedObject var model: AppleBrowserModel
    let onOpenSettings: () -> Void
    let onOpenCandidate: (ComposeApp.MediaCandidate) -> Void
    @State private var sheet: BrowserSheet?
    @State private var pendingCandidate: ComposeApp.MediaCandidate?
    @State private var addressFocused = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private enum BrowserSheet: String, Identifiable {
        case tabs, bookmarks
        var id: String { rawValue }
    }

    var body: some View {
        let showingStartPage = model.currentURL.isEmpty
        NavigationStack {
            VStack(spacing: 0) {
                browserHeader
                ZStack {
                    NativeBrowserView(host: model.host)
                        .ignoresSafeArea(.container, edges: .bottom)
                    ZStack {
                        if showingStartPage {
                            startPage
                                .id(model.tabs.selectedId)
                                .transition(.asymmetric(
                                    insertion: .scale(scale: 0.985, anchor: .top).combined(with: .opacity),
                                    removal: .opacity
                                ))
                        }
                    }
                    .allowsHitTesting(showingStartPage)
                    .accessibilityHidden(!showingStartPage)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .animation(.easeOut(duration: 0.22), value: showingStartPage)
                .animation(.spring(response: 0.34, dampingFraction: 0.88), value: model.tabs.selectedId)
                .overlay(alignment: .top) {
                    if let message = model.state.transientMessage {
                        Text(message)
                            .font(.callout)
                            .padding(.horizontal, 16).padding(.vertical, 10)
                            .background(.regularMaterial, in: Capsule())
                            .padding(.top, 8)
                            .allowsHitTesting(false)
                            .task(id: model.state.transientMessageRevision) {
                                do { try await Task.sleep(nanoseconds: 2_000_000_000) }
                                catch { return }
                                model.host.clearMessage()
                            }
                    }
                }
            }
            .background(Color(uiColor: .systemBackground))
            .toolbar(.hidden, for: .navigationBar)
            .onDisappear { addressFocused = false }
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

    private var displayAddress: String {
        AddressNormalizerKt.addressDisplayText(url: model.currentURL)
    }

    private var browserHeader: some View {
        VStack(spacing: 0) {
            GeometryReader { geometry in
                let leadingInset = windowControlInset(for: geometry)
                let layout = BrowserToolbarLayout(width: max(0, geometry.size.width - leadingInset))
                let wide = layout.wide
                let editingCompact = !wide && addressFocused
                HStack(spacing: wide ? 8 : 0) {
                    HStack(spacing: 0) {
                        toolButton("Back", "chevron.backward") { model.host.goBack() }
                            .disabled(!model.state.canGoBack)
                        if layout.showsForward { forwardButton }
                    }
                    .buttonStyle(ToolbarPressStyle())
                    .modifier(ToolbarCapsule())
                    .padding(.trailing, wide ? 0 : 4)
                    .modifier(AddressToolbarSlot(hidden: editingCompact, edge: .leading))

                    if wide {
                        playButton.buttonStyle(ToolbarPressStyle()).modifier(ToolbarCapsule())
                        Spacer(minLength: 0)
                    }
                    BrowserAddressField(
                        model: model,
                        displayAddress: displayAddress,
                        isFocused: $addressFocused
                    )
                    .frame(maxWidth: wide ? min(600, geometry.size.width * 0.44) : .infinity)
                    if wide { Spacer(minLength: 0) }
                    HStack(spacing: 0) {
                        Group {
                            if !wide { playButton }
                            toolButton("New Tab", "plus") { model.host.addTab() }
                            if layout.showsTabs { tabOverviewButton }
                            if layout.showsBookmarkToggle { bookmarkToggle }
                            if layout.showsAll {
                                bookmarksButton
                                settingsButton
                            }
                        }
                        .buttonStyle(ToolbarPressStyle())
                        if !layout.showsAll {
                            toolsMenu(layout: layout)
                        }
                    }
                    .modifier(ToolbarCapsule())
                    .padding(.leading, wide ? 0 : 4)
                    .modifier(AddressToolbarSlot(hidden: editingCompact, edge: .trailing))

                    if !wide {
                        Button("Done") { addressFocused = false }
                            .padding(.horizontal, 6)
                            .frame(minWidth: 44, minHeight: 44)
                            .padding(.leading, 4)
                            .modifier(AddressToolbarSlot(hidden: !editingCompact, edge: .trailing))
                    }
                }
                .padding(.leading, leadingInset + (wide ? 12 : 6))
                .padding(.trailing, wide ? 12 : 6)
                .frame(maxHeight: .infinity)
                .animation(reduceMotion ? nil : .spring(response: editingCompact ? 0.34 : 0.28,
                                                        dampingFraction: 0.88), value: editingCompact)
            }
            .frame(height: 48)
            if model.tabs.tabs.count > 1 {
                tabStrip
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            Divider()
        }
        .buttonStyle(.plain)
        .background(.bar)
        .animation(.spring(response: 0.34, dampingFraction: 0.86), value: model.tabs.tabs.count)
    }

    private func windowControlInset(for geometry: GeometryProxy) -> CGFloat {
        if #available(iOS 26.0, *) {
            return geometry.containerCornerInsets.topLeading.width
        }
        return 0
    }

    private func toolButton(_ title: LocalizedStringKey, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button {
            addressFocused = false
            action()
        } label: {
            Label(title, systemImage: symbol)
        }
    }

    private var forwardButton: some View {
        toolButton("Forward", "chevron.forward") { model.host.goForward() }
            .disabled(!model.state.canGoForward)
    }

    private var playButton: some View {
        toolButton("Find Videos on Page", "play.rectangle") { model.host.requestSniff() }
            .disabled(model.currentURL.isEmpty || model.state.loading)
    }

    private var tabOverviewButton: some View {
        toolButton("Tab Overview", "square.on.square") { sheet = .tabs }
    }

    private var bookmarkToggle: some View {
        toolButton(
            model.isBookmarked ? "Remove Bookmark" : "Add Bookmark",
            model.isBookmarked ? "bookmark.slash" : "bookmark"
        ) { model.host.toggleBookmark() }
        .disabled(model.currentURL.isEmpty)
    }

    private var bookmarksButton: some View {
        toolButton("Bookmarks", "book") { sheet = .bookmarks }
    }

    private var settingsButton: some View {
        toolButton("Settings", "gearshape", action: onOpenSettings)
    }

    private func toolsMenu(layout: BrowserToolbarLayout) -> some View {
        Menu {
            if !layout.showsForward {
                forwardButton
                if !layout.showsTabs { tabOverviewButton }
                Divider()
            }
            if !layout.showsBookmarkToggle { bookmarkToggle }
            bookmarksButton
            settingsButton
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 16, weight: .medium))
                .frame(width: BrowserToolbarLayout.buttonWidth, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("More Tools")
    }

    private var tabStrip: some View {
        GeometryReader { geometry in
            let width = max(132, geometry.size.width / CGFloat(model.tabs.tabs.count))
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 0) {
                        ForEach(model.tabs.tabs, id: \.id) { tab in
                            let selected = tab.id == model.tabs.selectedId
                            let title = tab.title.isEmpty
                                ? (tab.url.isEmpty ? String(localized: "Untitled Tab") : AddressNormalizerKt.addressDisplayText(url: tab.url))
                                : tab.title
                            HStack(spacing: 0) {
                                Button {
                                    addressFocused = false
                                    model.host.selectTab(id: tab.id)
                                } label: {
                                    Label(title, systemImage: "globe")
                                        .font(.subheadline)
                                        .lineLimit(1)
                                        .padding(.horizontal, 8)
                                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                                        .contentShape(Rectangle())
                                }
                                .accessibilityAddTraits(selected ? .isSelected : [])
                                if selected {
                                    Button {
                                        addressFocused = false
                                        model.host.closeTab(id: tab.id)
                                    } label: {
                                        Image(systemName: "xmark")
                                            .font(.caption.weight(.medium))
                                            .frame(width: 36, height: 36)
                                    }
                                    .accessibilityLabel("Close \(title)")
                                    .transition(.scale(scale: 0.82).combined(with: .opacity))
                                }
                            }
                            .foregroundStyle(selected ? .primary : .secondary)
                            .frame(width: width, height: 36)
                            .background(selected ? Color(uiColor: .systemBackground) : .clear)
                            .overlay(alignment: .trailing) { Divider().padding(.vertical, 6) }
                            .animation(.easeInOut(duration: 0.18), value: selected)
                            .transition(.scale(scale: 0.88, anchor: .trailing).combined(with: .opacity))
                            .id(tab.id)
                        }
                    }
                }
                .onAppear { proxy.scrollTo(model.tabs.selectedId) }
                .onChange(of: model.tabs.selectedId) { id in
                    withAnimation(.easeInOut(duration: 0.22)) {
                        proxy.scrollTo(id, anchor: .center)
                    }
                }
            }
        }
        .frame(height: 36)
        .animation(.spring(response: 0.34, dampingFraction: 0.86), value: model.tabs.tabs.count)
    }

    private var startPage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Text("Bookmarks")
                    .font(.largeTitle.bold())
                    .foregroundStyle(.primary)
                if model.preferences.bookmarks.isEmpty {
                    Image(systemName: "book")
                        .font(.system(size: 40, weight: .light))
                        .foregroundStyle(.tertiary)
                        .frame(maxWidth: .infinity, minHeight: 160)
                        .accessibilityLabel("No Bookmarks")
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 100, maximum: 160))], spacing: 24) {
                        ForEach(model.preferences.bookmarks, id: \.id) { bookmark in
                            Button { model.host.loadAddress(address: bookmark.url) } label: {
                                VStack(spacing: 10) {
                                    Image(systemName: "globe")
                                        .font(.title2)
                                        .frame(width: 60, height: 60)
                                        .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 14))
                                    Text(bookmark.title).font(.subheadline).lineLimit(2)
                                }
                                .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button(role: .destructive) { model.host.removeBookmark(id: bookmark.id) } label: {
                                    Label("Delete Bookmark", systemImage: "trash")
                                }
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: 820, alignment: .leading)
            .padding(24)
            .frame(maxWidth: .infinity)
        }
        .background(Color(uiColor: .systemBackground))
    }

    private var tabList: some View {
        NavigationStack {
            List {
                ForEach(model.tabs.tabs, id: \.id) { tab in
                    Button {
                        model.host.selectTab(id: tab.id)
                        sheet = nil
                    } label: {
                        HStack {
                            Image(systemName: "globe").foregroundStyle(.secondary)
                            Text(tab.title.isEmpty ? (tab.url.isEmpty ? String(localized: "Untitled Tab") : tab.url) : tab.title)
                                .lineLimit(2).foregroundStyle(.primary)
                            Spacer()
                            if tab.id == model.tabs.selectedId {
                                Image(systemName: "checkmark").accessibilityLabel("Current Tab")
                            }
                        }
                        .padding(.vertical, 6)
                    }
                }
                .onDelete { offsets in
                    let ids = offsets.map { model.tabs.tabs[$0].id }
                    ids.forEach { model.host.closeTab(id: $0) }
                }
            }
            .navigationTitle("Tabs")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { sheet = nil } }
                ToolbarItem(placement: .primaryAction) {
                    Button { model.host.addTab(); sheet = nil } label: { Image(systemName: "plus") }
                        .disabled(model.tabs.tabs.count >= 12)
                        .accessibilityLabel("New Tab")
                }
            }
        }
    }

    @ViewBuilder
    private var candidatePresentation: some View {
        if #available(iOS 16.4, *) {
            candidateList
                .presentationBackground { Color.clear }
        } else {
            candidateList
        }
    }

    private var candidateList: some View {
        NavigationStack {
            List {
                if model.state.snifferEnabled {
                    HStack { ProgressView(); Text("Scanning for media…") }
                        .listRowBackground(Color.clear)
                }
                if model.state.candidates.isEmpty && !model.state.snifferEnabled {
                    Text("No Media Found").foregroundStyle(.secondary)
                        .listRowBackground(Color.clear)
                }
                let candidates = model.state.candidates
                let playlistsFirst = candidates.filter { $0.kind == .hls } + candidates.filter { $0.kind != .hls }
                ForEach(playlistsFirst, id: \.url) { candidate in
                    Button {
                        pendingCandidate = candidate
                        model.host.dismissCandidates()
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "play.circle").font(.title2)
                            VStack(alignment: .leading, spacing: 4) {
                                MediaKindBadge(kind: candidate.kind)
                                Text(candidate.url).font(.subheadline).lineLimit(3).foregroundStyle(.primary)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    .contextMenu {
                        ShareLink(item: candidate.url) { Label("Share Link", systemImage: "square.and.arrow.up") }
                    }
                    .listRowBackground(Color.clear)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color.clear)
            .navigationTitle("Media")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { model.host.dismissCandidates() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("Clear", role: .destructive) { model.host.clearCandidates() }
                        .disabled(model.state.candidates.isEmpty)
                }
            }
        }
    }

}

private struct AddressToolbarSlot: ViewModifier {
    let hidden: Bool
    let edge: HorizontalEdge
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .fixedSize(horizontal: true, vertical: false)
            .opacity(hidden ? 0 : 1)
            .offset(x: hidden && !reduceMotion ? (edge == .leading ? -10 : 10) : 0)
            .animation(reduceMotion ? nil : .easeOut(duration: hidden ? 0.14 : 0.18), value: hidden)
            .frame(width: hidden ? 0 : nil, alignment: edge == .leading ? .trailing : .leading)
            .allowsHitTesting(!hidden)
            .accessibilityHidden(hidden)
    }
}

private struct ToolbarPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .labelStyle(.iconOnly)
            .font(.system(size: 16, weight: .medium))
            .frame(width: BrowserToolbarLayout.buttonWidth, height: 44)
            .contentShape(Rectangle())
            .scaleEffect(configuration.isPressed ? 0.88 : 1)
            .opacity(configuration.isPressed ? 0.55 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

private struct ToolbarCapsule: ViewModifier {
    static let height: CGFloat = 36

    func body(content: Content) -> some View {
        content.background {
            if #available(iOS 26.0, *) {
                Capsule()
                    .fill(.clear)
                    .glassEffect(.regular, in: Capsule())
                    .frame(height: Self.height)
            } else {
                Capsule()
                    .fill(Color(uiColor: .secondarySystemBackground))
                    .overlay { Capsule().strokeBorder(.primary.opacity(0.12), lineWidth: 0.5) }
                    .frame(height: Self.height)
            }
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
        Text(displayName)
            .font(.caption2.weight(.bold))
            .foregroundStyle(color)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(color.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
            .fixedSize()
    }

    private var displayName: String {
        switch kind {
        case .segment: return String(localized: "Segment")
        case .other: return String(localized: "Other")
        default: return kind.name
        }
    }
}

struct AppleSettingsScreen: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var model: AppleBrowserModel
    @ObservedObject var adBlockManager: AdBlockManager
    let onOpenBookmark: (ComposeApp.Bookmark) -> Void

    var body: some View {
        NavigationStack {
            Form {
                Section("Browser") {
                    // User Agent is hidden until it has a dedicated presentation.
                    // NavigationLink("User Agent") { userAgentSettings }
                    NavigationLink {
                        AppleBookmarksScreen(model: model, isModal: false, onOpen: onOpenBookmark)
                    } label: { Label("Bookmarks", systemImage: "book") }
                    NavigationLink {
                        AppleAdBlockScreen(manager: adBlockManager)
                    } label: { Label("Ad Blocking", systemImage: "hand.raised") }
                }
                Section("Player") {
                    ColorPicker("Progress Bar Color", selection: playerColor, supportsOpacity: false)
                    Button("Restore Default Color") { model.host.resetPlayerAccent() }
                }
                Section("App") {
                    NavigationLink {
                        AppleAboutScreen()
                    } label: { Label("About SniffSubPlayer", systemImage: "info.circle") }
                }
            }
            .navigationTitle("Settings")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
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
                LabeledContent("Version", value: version)
                aboutLink(String(localized: "Source Code"), address: info.sourceUrl)
                aboutLink(String(localized: "Releases"), address: info.releasesUrl)
                aboutLink(String(localized: "License"), address: info.licenseUrl, value: info.licenseName)
            }
            Section("Open Source Projects") {
                ForEach(info.iosProjects, id: \.name) { project in
                    aboutLink(project.name, address: project.url)
                }
            }
        }
        .navigationTitle("About SniffSubPlayer")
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
                Text("No Bookmarks").foregroundStyle(.secondary)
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
        .navigationTitle("Bookmarks")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if isModal {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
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
                Toggle("Ad Blocking", isOn: Binding(get: { manager.isEnabled }, set: manager.setEnabled))
                Toggle("Automatic Updates", isOn: Binding(get: { manager.automaticUpdatesEnabled }, set: manager.setAutomaticUpdatesEnabled))
            }
            Section("Built-in Rules") {
                ForEach(manager.builtInSubscriptions) { subscription in
                    Toggle(isOn: Binding(
                        get: { manager.subscriptions.first { $0.id == subscription.id }?.isEnabled ?? false },
                        set: { manager.setSubscriptionEnabled(id: subscription.id, enabled: $0) }
                    )) {
                        Text(subscription.name)
                    }
                }
            }
            Section("Custom Subscriptions") {
                ForEach(manager.customSubscriptions) { subscription in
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
                            Label("Copy Link", systemImage: "doc.on.doc")
                        }
                        ShareLink(item: subscription.urlString) { Label("Share Link", systemImage: "square.and.arrow.up") }
                    }
                }
                .onDelete(perform: manager.removeCustomSubscriptions)
                Button { subscriptionURL = ""; addingSubscription = true } label: {
                    Label("Add Subscription", systemImage: "plus")
                }
            }
            Section {
                Button {
                    Task { await manager.updateRules() }
                } label: {
                    HStack {
                        Text("Update Rules")
                        Spacer()
                        if manager.isUpdating { ProgressView() }
                    }
                }
                .disabled(manager.isUpdating || manager.subscriptions.allSatisfy { !$0.isEnabled })
                if manager.safariRulesCount > 0 {
                    HStack { Text("Rules"); Spacer(); Text(manager.safariRulesCount.formatted()).foregroundStyle(.secondary) }
                }
                if let date = manager.lastUpdatedAt {
                    HStack { Text("Last Updated"); Spacer(); Text(date, style: .date).foregroundStyle(.secondary) }
                }
                if manager.configurationNeedsUpdate { Text("Update Pending").foregroundStyle(.secondary) }
                if case .failed(let message) = manager.updateState {
                    Text(message).foregroundStyle(.red)
                }
            }
        }
        .navigationTitle("Ad Blocking")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $addingSubscription) { addSubscriptionSheet }
    }

    private var addSubscriptionSheet: some View {
        NavigationStack {
            Form {
                TextField("HTTPS subscription URL", text: $subscriptionURL)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }
            .navigationTitle("Add Subscription")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { addingSubscription = false } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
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
        .alert("Couldn’t Add Subscription", isPresented: Binding(
            get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) { errorMessage = nil }
        } message: { Text(errorMessage ?? "") }
    }
}
