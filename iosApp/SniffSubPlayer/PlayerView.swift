import ComposeApp
import AVFoundation
import AVKit
import MediaPlayer
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import WebKit

struct PlayerView: View {
    let candidate: ComposeApp.MediaCandidate
    let pageTitle: String

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("SniffSubPlayer.playerAccentColor") private var playerAccentColorID = PlayerAccentColor.defaultValue
    @State private var player = AVPlayer()
    @StateObject private var pictureInPicture = PlayerPictureInPicture()
    @State private var timeObserver: Any?
    @State private var itemObservations: [NSKeyValueObservation] = []
    @State private var subtitleTimeObserver: Any?
    @State private var subtitleTimeline: SubtitleTimeline?
    @State private var subtitleText = ""
    @State private var subtitleOffsetMs: Int64 = 0
    @State private var subtitleSize = 30.0
    @State private var subtitleBottom = 38.0
    @State private var showingSubtitleImporter = false
    @State private var showingSubtitleSearch = false
    @State private var showingSubtitleSettings = false
    @State private var subtitlecatPage: WebSheetPage?
    @State private var subtitleStatus = ""
    @State private var subtitleStatusTask: Task<Void, Never>?
    @State private var networkSpeed: String?
    @State private var networkSpeedTask: Task<Void, Never>?
    @State private var status = ""
    @State private var isPlaying = false
    @State private var wantsPlayback = false
    @State private var playbackRate: Float = 1
    @State private var isHoldingSpeed = false
    @State private var currentTime = 0.0
    @State private var duration = 0.0
    @State private var seekableRanges: [ClosedRange<Double>] = []
    @State private var bufferedRanges: [ClosedRange<Double>] = []
    @State private var isScrubbing = false
    @State private var isDraggingSeek = false
    @State private var seekRevision = 0
    @State private var searchQuery = ""
    @State private var didStartAutomaticSubtitleSearch = false
    @State private var allowsAutomaticSubtitleSelection = true
    @State private var selectedOnlineSubtitleURL: String?
    @State private var manualSubtitleTask: Task<Void, Never>?
    @State private var onlineSubtitles: [OnlineSubtitle] = []
    @State private var isSearchingSubtitles = false
    @State private var lastSubtitleSearchQuery: String?
    @State private var downloadingSubtitleURL: String?
    @State private var subtitleSearchMessage = ""
    @State private var showControls = true
    @State private var hideControlsTask: Task<Void, Never>?
    @State private var seekFeedbackText = ""
    @State private var seekFeedbackIcon = "goforward.15"
    @State private var showSeekFeedback = false
    @State private var seekFeedbackTask: Task<Void, Never>?
    @State private var panStartTime = 0.0
    @State private var brightnessStart = UIScreen.main.brightness
    @State private var volumeStart: Float = 1
    @State private var systemVolume = PlayerSystemVolumeControl()

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black.ignoresSafeArea()

            PlayerLayerView(
                player: player,
                pictureInPicture: pictureInPicture,
                allowsAutomaticPictureInPicture: wantsPlayback && !isScrubbing &&
                    !showingSubtitleSettings && !showingSubtitleSearch &&
                    !showingSubtitleImporter,
                systemVolume: systemVolume,
                onSingleTap: toggleControlsVisibility,
                onDoubleTap: handleDoubleTap,
                onPan: handlePan,
                onVerticalPan: handleVerticalPan,
                onHoldChanged: setHoldingSpeed,
                canSeek: playbackRange != nil
            )
                .ignoresSafeArea()
                .allowsHitTesting(!pictureInPicture.isPresenting)

            if pictureInPicture.isPresenting {
                Button {
                    pictureInPicture.stop()
                } label: {
                    Label {
                        Text("Return to Full Screen")
                    } icon: {
                        Image(uiImage: AVPictureInPictureController.pictureInPictureButtonStopImage)
                            .renderingMode(.template)
                    }
                    .padding(.horizontal, 16)
                    .frame(minHeight: 44)
                    .modifier(PlayerGlassSurface(shape: Capsule()))
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            if !pictureInPicture.isPresenting && isHoldingSpeed {
                Label(rateLabel(effectivePlaybackRate), systemImage: "forward.fill")
                    .font(.headline.monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(.black.opacity(0.68), in: Capsule())
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .padding(.top, 18)
                    .allowsHitTesting(false)
            }

            if !pictureInPicture.isPresenting && showSeekFeedback {
                Label(seekFeedbackText, systemImage: seekFeedbackIcon)
                    .font(.headline)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 14)
                    .background(.black.opacity(0.68), in: Capsule())
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                    .offset(y: 86)
                    .transition(.scale(scale: 0.9).combined(with: .opacity))
                    .allowsHitTesting(false)
            }

            if !pictureInPicture.isPresenting && !subtitleText.isEmpty {
                Text(subtitleText)
                    .font(.system(size: subtitleSize, weight: .bold))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .lineLimit(4)
                    .shadow(color: .black, radius: 4, x: 0, y: 2)
                    .shadow(color: .black, radius: 10, x: 0, y: 0)
                    .padding(.horizontal, 18)
                    .padding(.bottom, subtitleBottom)
                    .allowsHitTesting(false)
            }

            if !pictureInPicture.isPresenting && showControls && !showingSubtitleSettings {
                controls
                    .transition(.opacity)
            }

            if !pictureInPicture.isPresenting, !showControls, wantsPlayback, !isScrubbing,
               !showingSubtitleSettings, networkSpeed != nil {
                GeometryReader { geometry in
                    NetworkSpeedText(speed: networkSpeed)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .padding(.leading, windowControlInset(for: geometry) + 22)
                        .padding(.top, 18)
                }
                .allowsHitTesting(false)
            }

            subtitleSettingsDrawer
                .allowsHitTesting(showingSubtitleSettings)
                .zIndex(1)
        }
        .animation(.easeInOut(duration: 0.22), value: showControls)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.38), value: showingSubtitleSettings)
        .onChange(of: playbackRate) { _ in
            applyPlaybackRate()
            keepControlsVisibleForInteraction()
        }
        .onChange(of: pictureInPicture.isPresenting) { isPresenting in
            if isPresenting {
                hideControlsTask?.cancel()
            } else {
                wantsPlayback = player.timeControlStatus != .paused
                isPlaying = player.timeControlStatus == .playing
                keepControlsVisibleForInteraction()
            }
        }
        .onChange(of: pictureInPicture.errorMessage) { message in
            if message != nil {
                keepControlsVisibleForInteraction()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            setHoldingSpeed(false)
        }
        .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime)) { notification in
            guard let item = notification.object as? AVPlayerItem, item === player.currentItem else { return }
            wantsPlayback = false
            isPlaying = false
            if duration > 0 { currentTime = duration }
            updateSubtitle(at: currentTime)
            setHoldingSpeed(false)
            showControls = true
            hideControlsTask?.cancel()
        }
        .fileImporter(
            isPresented: $showingSubtitleImporter,
            allowedContentTypes: subtitleContentTypes,
            allowsMultipleSelection: false,
            onCompletion: importSubtitle
        )
        .sheet(isPresented: $showingSubtitleSearch, onDismiss: keepControlsVisibleForInteraction) {
            subtitleSearchSheet
        }
        .task {
            await loadInitialSubtitle()
        }
        .onAppear {
            OrientationManager.lock([.landscapeLeft, .landscapeRight], preferred: .landscapeRight)
            configureAudioSession()
            configurePlayer()
            addTimeObserver()
            updateSubtitleObserver()
            scheduleControlsAutoHide()
        }
        .onDisappear {
            manualSubtitleTask?.cancel()
            pictureInPicture.stop()
            hideControlsTask?.cancel()
            seekFeedbackTask?.cancel()
            subtitleStatusTask?.cancel()
            networkSpeedTask?.cancel()
            seekRevision += 1
            wantsPlayback = false
            isHoldingSpeed = false
            player.pause()
            if let timeObserver {
                player.removeTimeObserver(timeObserver)
            }
            timeObserver = nil
            updateSubtitleObserver()
            itemObservations.forEach { $0.invalidate() }
            itemObservations.removeAll()
            player.replaceCurrentItem(with: nil)
            OrientationManager.unlock()
        }
    }

    private var playerAccentColor: Color {
        PlayerAccentColor.color(from: playerAccentColorID)
    }

    private func windowControlInset(for geometry: GeometryProxy) -> CGFloat {
        if #available(iOS 26.0, *) {
            return geometry.containerCornerInsets.topLeading.width
        }
        return 0
    }

    private var effectivePlaybackRate: Float {
        isHoldingSpeed ? max(2, playbackRate) : playbackRate
    }

    private var playbackRange: ClosedRange<Double>? {
        if let range = seekableRanges.first(where: { $0.contains(currentTime) }) ?? seekableRanges.last {
            return range
        }
        guard duration > 0, player.currentItem?.status == .readyToPlay else { return nil }
        return 0...duration
    }

    @ViewBuilder
    private var controls: some View {
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: 0) {
                controlLayout
            }
        } else {
            controlLayout
        }
    }

    private var controlLayout: some View {
        ZStack {
            LinearGradient(
                colors: [.black.opacity(0.62), .clear, .black.opacity(0.76)],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()
            .allowsHitTesting(false)

            VStack(spacing: 0) {
                GeometryReader { geometry in
                    HStack {
                        Button { dismiss() } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 15, weight: .semibold))
                                .frame(width: 38, height: 38)
                                .modifier(PlayerGlassSurface(shape: Circle(), usesClearGlass: true))
                        }
                        .accessibilityLabel("Close Player")

                        if wantsPlayback, !isScrubbing, networkSpeed != nil {
                            NetworkSpeedText(speed: networkSpeed)
                        }

                        let playerStatus = pictureInPicture.errorMessage ?? (status.isEmpty ? subtitleStatus : status)
                        if !playerStatus.isEmpty {
                            Text(playerStatus)
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.76))
                                .lineLimit(1)
                                .padding(.leading, 8)
                        }

                        Spacer()

                        if AVPictureInPictureController.isPictureInPictureSupported() {
                            Button {
                                setHoldingSpeed(false)
                                pictureInPicture.start()
                            } label: {
                                Image(uiImage: AVPictureInPictureController.pictureInPictureButtonStartImage)
                                    .renderingMode(.template)
                                    .frame(width: 44, height: 38)
                                    .modifier(PlayerGlassSurface(shape: Capsule(), usesClearGlass: true))
                            }
                            .disabled(!pictureInPicture.isPossible || isScrubbing)
                            .accessibilityLabel("Picture in Picture")
                        }
                    }
                    .foregroundStyle(.white)
                    .padding(.leading, windowControlInset(for: geometry) + 22)
                    .padding(.trailing, 22)
                }
                .frame(height: 38)
                .padding(.top, 14)

                Spacer()

                HStack(spacing: 8) {
                    subtitleMenu
                    playbackSpeedMenu
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.horizontal, 24)
                .padding(.bottom, 6)

                let endTime = duration > 0 ? duration : playbackRange?.upperBound ?? 0
                let showHours = endTime >= 3600
                let remaining = max(0, endTime - currentTime).rounded(.up)
                HStack(spacing: 8) {
                    Text(formatTime(currentTime, showHours: showHours))
                        .fixedSize()

                    PlayerProgressBar(
                        value: Binding(
                            get: { clampedPlaybackTime(currentTime) },
                            set: previewSeek
                        ),
                        range: playbackRange ?? 0...1,
                        bufferedRanges: playbackRange == nil ? [] : bufferedRanges,
                        accentColor: playerAccentColor,
                        isExpanded: isDraggingSeek,
                        onEditingChanged: { editing in
                            if editing { beginScrubbing() }
                            else { seek(to: currentTime) }
                        }
                    )
                    .disabled(playbackRange == nil)

                    Text(endTime > 0 ? "−" + formatTime(remaining, showHours: showHours) : "--:--")
                        .fixedSize()
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(.white.opacity(0.68))
                .padding(.horizontal, 24)
                .padding(.bottom, 18)
            }

            HStack(spacing: 42) {
                playerControlButton(systemName: "gobackward.15", size: 26) {
                    keepControlsVisibleForInteraction()
                    seekBy(-15)
                }
                .disabled(playbackRange == nil)
                .accessibilityLabel("Back 15 Seconds")

                playerControlButton(systemName: wantsPlayback ? "pause.fill" : "play.fill", size: 31, prominent: true) {
                    keepControlsVisibleForInteraction()
                    togglePlay()
                }
                .accessibilityLabel(wantsPlayback ? Text("Pause") : Text("Play"))

                playerControlButton(systemName: "goforward.15", size: 26) {
                    keepControlsVisibleForInteraction()
                    seekBy(15)
                }
                .disabled(playbackRange == nil)
                .accessibilityLabel("Forward 15 Seconds")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func playerControlButton(
        systemName: String,
        size: CGFloat,
        prominent: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: size, weight: .semibold))
                .frame(width: prominent ? 70 : 54, height: prominent ? 70 : 54)
                .modifier(PlayerGlassSurface(shape: Circle(), usesClearGlass: true))
        }
        .foregroundStyle(.white)
        .shadow(color: .black.opacity(0.32), radius: 12, y: 5)
    }

    private var playbackSpeedMenu: some View {
        Menu {
            Picker("Playback Speed", selection: $playbackRate) {
                ForEach([Float(0.5), 0.75, 1, 1.25, 1.5, 1.75, 2], id: \.self) { rate in
                    Text(rateLabel(rate)).tag(rate)
                }
            }
        } label: {
            playbackMenuIcon("speedometer")
        }
        .simultaneousGesture(TapGesture().onEnded { hideControlsTask?.cancel() })
        .accessibilityLabel("Playback Speed")
        .accessibilityValue(rateLabel(playbackRate))
    }

    private var subtitleMenu: some View {
        Menu {
            Button {
                allowsAutomaticSubtitleSelection = false
                showingSubtitleSearch = true
            } label: {
                Label("Online Subtitles", systemImage: "magnifyingglass")
            }
            Button {
                allowsAutomaticSubtitleSelection = false
                manualSubtitleTask?.cancel()
                showingSubtitleImporter = true
            } label: {
                Label("Import File", systemImage: "doc.badge.plus")
            }
            Button {
                hideControlsTask?.cancel()
                showingSubtitleSettings = true
            } label: {
                Label("Display & Sync", systemImage: "slider.horizontal.3")
            }
            Button(action: turnOffSubtitles) {
                Label("Turn Off Subtitles", systemImage: "captions.bubble")
            }
            .disabled(subtitleTimeline == nil && !allowsAutomaticSubtitleSelection && downloadingSubtitleURL == nil)
        } label: {
            playbackMenuIcon(subtitleTimeline == nil ? "captions.bubble" : "captions.bubble.fill")
        }
        .simultaneousGesture(TapGesture().onEnded { hideControlsTask?.cancel() })
        .accessibilityLabel("Subtitles")
        .accessibilityValue(subtitleTimeline == nil ? Text("Off") : Text("On"))
    }

    private func playbackMenuIcon(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 17, weight: .semibold))
            .frame(width: 44, height: 44)
            .modifier(PlayerGlassSurface(shape: Capsule(), usesClearGlass: true))
    }

    private var subtitleSettingsDrawer: some View {
        GeometryReader { geometry in
            ZStack(alignment: .trailing) {
                if showingSubtitleSettings {
                    Color.black.opacity(0.14)
                        .ignoresSafeArea()
                        .onTapGesture(perform: closeSubtitleSettings)
                        .accessibilityHidden(true)
                        .transition(reduceMotion ? .identity : .opacity)

                    subtitleSettingsPanel
                        .frame(width: min(340, max(0, geometry.size.width - 48)))
                        .padding(12)
                        .transition(reduceMotion ? .identity : .move(edge: .trailing))
                        .zIndex(1)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
        }
    }

    private var subtitleSettingsPanel: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Subtitle Display & Sync")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button("Done", action: closeSubtitleSettings)
                    .buttonStyle(.bordered)
                    .frame(minHeight: 44)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 6)

            Divider()

            ScrollView {
                VStack(spacing: 12) {
                    subtitleSyncControls
                    Divider()
                    LabeledContent("Font Size") {
                        Slider(value: $subtitleSize, in: 18...56, step: 1)
                            .tint(playerAccentColor)
                            .accessibilityLabel("Font Size")
                            .accessibilityValue("\(Int(subtitleSize)) points")
                    }
                    Divider()
                    LabeledContent("Position") {
                        Slider(value: $subtitleBottom, in: 8...180, step: 1)
                            .tint(playerAccentColor)
                            .accessibilityLabel("Position")
                            .accessibilityValue("\(Int(subtitleBottom)) points")
                    }
                }
                .padding(12)
                .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 14))
                .padding(16)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .modifier(PlayerGlassSurface(
            shape: RoundedRectangle(cornerRadius: 24),
            fallbackMaterial: .regular,
            interactive: false
        ))
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape, closeSubtitleSettings)
    }

    private var subtitleOffsetLabel: String {
        let seconds = (Double(abs(subtitleOffsetMs)) / 1000).formatted(.number.precision(.fractionLength(1)))
        guard subtitleOffsetMs != 0 else { return String(localized: "\(seconds) s") }
        return subtitleOffsetMs < 0
            ? String(localized: "\(seconds) s earlier")
            : String(localized: "\(seconds) s later")
    }

    private var subtitleSyncControls: some View {
        VStack(spacing: 4) {
            HStack {
                Text("Sync")
                Spacer()
                Button {
                    setSubtitleOffset(0)
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                        .frame(width: 44, height: 44)
                }
                .tint(playerAccentColor)
                .disabled(subtitleOffsetMs == 0)
                .accessibilityLabel("Reset Subtitle Timing")
            }
            HStack(spacing: 8) {
                SubtitleStepButton(title: "Earlier") { adjustOffset(by: -$0) }
                    .accessibilityLabel("Move subtitles 0.1 seconds earlier")
                    .accessibilityValue(subtitleOffsetLabel)
                Text(subtitleOffsetLabel)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(maxWidth: .infinity)
                SubtitleStepButton(title: "Later") { adjustOffset(by: $0) }
                    .accessibilityLabel("Move subtitles 0.1 seconds later")
                    .accessibilityValue(subtitleOffsetLabel)
            }
        }
    }

    private func closeSubtitleSettings() {
        showingSubtitleSettings = false
        keepControlsVisibleForInteraction()
    }

    private var subtitleSearchSheet: some View {
        NavigationStack {
            VStack(spacing: 12) {
                HStack {
                    TextField("Search terms", text: $searchQuery)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        .textFieldStyle(.roundedBorder)
                        .submitLabel(.search)
                        .onSubmit(requestSubtitleSearch)

                    Button(action: requestSubtitleSearch) {
                        Image(systemName: "magnifyingglass")
                    }
                    .accessibilityLabel("Search Subtitles")
                    .frame(minWidth: 44, minHeight: 44)
                    .disabled(subtitleSearchQuery.isEmpty || isSearchingSubtitles || downloadingSubtitleURL != nil)
                }

                if !subtitleSearchMessage.isEmpty {
                    Text(subtitleSearchMessage)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                if onlineSubtitles.isEmpty {
                    Group {
                        if isSearchingSubtitles {
                            ProgressView("Searching for subtitles…")
                        } else if let query = lastSubtitleSearchQuery, subtitleSearchMessage.isEmpty {
                            subtitleSearchEmptyState(query: query)
                        } else {
                            Spacer()
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List(onlineSubtitles) { item in
                        Button {
                            manualSubtitleTask?.cancel()
                            manualSubtitleTask = Task { await loadRemoteSubtitle(item) }
                        } label: {
                            HStack {
                                Text(item.displayName)
                                    .font(.body)
                                Spacer()
                                if downloadingSubtitleURL == item.url {
                                    ProgressView()
                                } else if selectedOnlineSubtitleURL == item.url {
                                    Image(systemName: "checkmark")
                                        .accessibilityLabel("Current Subtitles")
                                }
                            }
                        }
                        .disabled(downloadingSubtitleURL != nil || isSearchingSubtitles)
                    }
                }
            }
            .padding()
            .navigationTitle("Online Subtitles")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { showingSubtitleSearch = false }
                }
            }
        }
        .sheet(item: $subtitlecatPage) { page in
            NavigationStack {
                SubtitlecatWebView(url: page.url)
                    .navigationTitle(Text(verbatim: "Subtitlecat"))
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Close") { subtitlecatPage = nil }
                        }
                    }
            }
        }
        .task {
            let query = subtitleSearchQuery
            guard query != lastSubtitleSearchQuery else { return }
            await searchOnlineSubtitles(query)
        }
    }

    private func subtitleSearchEmptyState(query: String) -> some View {
        var components = URLComponents(string: "https://subtitlecat.com/index.php")
        components?.queryItems = [URLQueryItem(name: "search", value: query)]
        var message = AttributedString(localized: "No subtitles found. Try searching on Subtitlecat.")
        if let linkRange = message.range(of: "Subtitlecat") {
            message[linkRange].link = components?.url
        }

        return Text(message)
            .multilineTextAlignment(.center)
            .environment(\.openURL, OpenURLAction { url in
                subtitlecatPage = WebSheetPage(url: url)
                return .handled
            })
    }

    private var subtitleContentTypes: [UTType] {
        [
            .plainText,
            UTType(filenameExtension: "srt"),
            UTType(filenameExtension: "vtt")
        ].compactMap { $0 }
    }

    private func configureAudioSession() {
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {
            status = String(localized: "Couldn’t set up audio. \(error.localizedDescription)")
        }
    }

    private func configurePlayer() {
        guard let url = URL(string: candidate.url), candidate.kind != .blob else {
            status = String(localized: "Blob URLs only work on the original page. Choose an M3U8 or MP4 link.")
            return
        }

        let headers = [
            "User-Agent": candidate.userAgent,
            "Referer": candidate.referer
        ].filter { !$0.value.isEmpty }

        let asset = AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
        let item = AVPlayerItem(asset: asset)
        currentTime = 0
        duration = 0
        seekableRanges = []
        bufferedRanges = []
        isScrubbing = false
        isDraggingSeek = false
        item.audioTimePitchAlgorithm = .spectral
        itemObservations.forEach { $0.invalidate() }
        itemObservations = [
            item.observe(\.status, options: [.initial, .new]) { observedItem, _ in
                Task { @MainActor in
                    guard player.currentItem === observedItem else { return }
                    refreshPlaybackTimeline()
                    if observedItem.status == .failed {
                        status = observedItem.error?.localizedDescription ?? String(localized: "Couldn’t load the video.")
                        wantsPlayback = false
                        isPlaying = false
                        setHoldingSpeed(false)
                        showControls = true
                        hideControlsTask?.cancel()
                    }
                }
            },
            item.observe(\.duration, options: [.new]) { observedItem, _ in
                Task { @MainActor in
                    guard player.currentItem === observedItem else { return }
                    refreshPlaybackTimeline()
                }
            },
            item.observe(\.loadedTimeRanges, options: [.initial, .new]) { observedItem, _ in
                Task { @MainActor in
                    guard player.currentItem === observedItem else { return }
                    bufferedRanges = playbackRanges(observedItem.loadedTimeRanges)
                }
            },
            item.observe(\.seekableTimeRanges, options: [.new]) { observedItem, _ in
                Task { @MainActor in
                    guard player.currentItem === observedItem else { return }
                    refreshPlaybackTimeline()
                }
            }
        ]
        player.replaceCurrentItem(with: item)
        startNetworkSpeedSampling(item)
        player.volume = 1
        player.isMuted = false
        wantsPlayback = true
        applyPlaybackRate()
        isPlaying = true
    }

    private func startNetworkSpeedSampling(_ item: AVPlayerItem) {
        networkSpeedTask?.cancel()
        networkSpeed = nil
        networkSpeedTask = Task { @MainActor in
            var previous = speedSample(for: item)
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 1_000_000_000) } catch { return }
                guard wantsPlayback, player.currentItem === item else {
                    networkSpeed = nil
                    previous = speedSample(for: item)
                    continue
                }
                let current = speedSample(for: item)
                networkSpeed = speedRate(previous: previous, current: current)
                previous = current
            }
        }
    }

    private func speedSample(for item: AVPlayerItem) -> SpeedSample? {
        guard let events = item.accessLog()?.events, let event = events.last else { return nil }
        return SpeedSample(
            eventCount: events.count,
            bytes: event.numberOfBytesTransferred,
            observedBitrate: event.observedBitrate,
            time: CACurrentMediaTime()
        )
    }

    private func speedRate(previous: SpeedSample?, current: SpeedSample?) -> String? {
        guard let current else { return nil }
        if current.observedBitrate > 0 {
            let amount = ByteCountFormatter.string(
                fromByteCount: Int64(current.observedBitrate / 8),
                countStyle: .decimal
            )
            return "\(amount)/s"
        }
        guard let previous, previous.eventCount == current.eventCount,
              current.bytes >= previous.bytes, current.time > previous.time else { return nil }
        let rate = Int64(Double(current.bytes - previous.bytes) / (current.time - previous.time))
        let amount = rate == 0 ? "0 B" : ByteCountFormatter.string(fromByteCount: rate, countStyle: .decimal)
        return "\(amount)/s"
    }

    private func refreshPlaybackTimeline() {
        guard let item = player.currentItem else { return }
        let itemDuration = item.duration.seconds
        duration = itemDuration.isFinite && itemDuration > 0 ? itemDuration : 0
        seekableRanges = playbackRanges(item.seekableTimeRanges)
    }

    private func playbackRanges(_ values: [NSValue]) -> [ClosedRange<Double>] {
        values.compactMap { value in
            let range = value.timeRangeValue
            let start = range.start.seconds
            let end = CMTimeRangeGetEnd(range).seconds
            guard start.isFinite, end.isFinite, start >= 0, end > start else { return nil }
            return start...end
        }
    }

    private func addTimeObserver() {
        guard timeObserver == nil else { return }
        let interval = CMTime(seconds: 0.2, preferredTimescale: 600)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { time in
            refreshPlaybackTimeline()
            if !isScrubbing {
                currentTime = time.seconds.isFinite ? time.seconds : 0
            }
            let wasPlaying = isPlaying
            isPlaying = player.timeControlStatus == .playing
            if isPlaying && !wasPlaying {
                scheduleControlsAutoHide()
            }
        }
    }

    private func updateSubtitleObserver() {
        guard timeObserver != nil, subtitleTimeline != nil else {
            if let subtitleTimeObserver {
                player.removeTimeObserver(subtitleTimeObserver)
                self.subtitleTimeObserver = nil
            }
            return
        }
        guard subtitleTimeObserver == nil else { return }
        let interval = CMTime(value: 1, timescale: 20)
        subtitleTimeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { time in
            guard !isScrubbing, time.seconds.isFinite else { return }
            updateSubtitle(at: time.seconds)
        }
    }

    private func rateLabel(_ rate: Float) -> String {
        "\(rate.formatted(.number.precision(.fractionLength(0...2))))×"
    }

    private func applyPlaybackRate() {
        player.defaultRate = effectivePlaybackRate
        if wantsPlayback && !isScrubbing { player.play() }
    }

    private func setHoldingSpeed(_ holding: Bool) {
        guard holding != isHoldingSpeed else { return }
        if holding {
            guard wantsPlayback, !isScrubbing, !showingSubtitleSettings,
                  player.currentItem?.status == .readyToPlay else { return }
            hideControlsTask?.cancel()
        }
        isHoldingSpeed = holding
        applyPlaybackRate()
        if !holding { scheduleControlsAutoHide() }
    }

    private func togglePlay() {
        if wantsPlayback {
            wantsPlayback = false
            setHoldingSpeed(false)
            player.pause()
            refreshSubtitle()
            isPlaying = false
            networkSpeed = nil
            showControls = true
            hideControlsTask?.cancel()
        } else {
            wantsPlayback = true
            if duration > 0, currentTime >= duration - 0.1, let range = playbackRange {
                seek(to: range.lowerBound)
            } else {
                applyPlaybackRate()
            }
            scheduleControlsAutoHide()
        }
    }

    private func clampedPlaybackTime(_ seconds: Double) -> Double {
        guard let range = playbackRange else { return 0 }
        return min(range.upperBound, max(range.lowerBound, seconds.isFinite ? seconds : range.lowerBound))
    }

    private func beginScrubbing() {
        guard playbackRange != nil, !isDraggingSeek else { return }
        seekRevision += 1
        isDraggingSeek = true
        isScrubbing = true
        player.pause()
        showControls = true
        hideControlsTask?.cancel()
    }

    private func previewSeek(_ seconds: Double) {
        guard playbackRange != nil else { return }
        beginScrubbing()
        currentTime = clampedPlaybackTime(seconds)
        updateSubtitle(at: currentTime)
    }

    private func seek(to seconds: Double) {
        guard playbackRange != nil, let item = player.currentItem, item.status == .readyToPlay else {
            isDraggingSeek = false
            isScrubbing = false
            applyPlaybackRate()
            scheduleControlsAutoHide()
            return
        }
        let target = clampedPlaybackTime(seconds)
        currentTime = target
        updateSubtitle(at: target)
        isDraggingSeek = false
        isScrubbing = true
        player.pause()
        hideControlsTask?.cancel()
        seekRevision += 1
        let revision = seekRevision
        let tolerance = CMTime(seconds: 0.1, preferredTimescale: 600)
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600),
                    toleranceBefore: tolerance, toleranceAfter: tolerance) { _ in
            Task { @MainActor in
                guard revision == seekRevision, player.currentItem === item else { return }
                isScrubbing = false
                let actualTime = player.currentTime().seconds
                if actualTime.isFinite { currentTime = actualTime }
                updateSubtitle(at: currentTime)
                applyPlaybackRate()
                scheduleControlsAutoHide()
            }
        }
    }

    private func seekBy(_ delta: TimeInterval) {
        seek(to: currentTime + delta)
    }

    private func handleDoubleTap(_ direction: PlayerSeekDirection) {
        guard playbackRange != nil else { return }
        let delta: TimeInterval = direction == .forward ? 15 : -15
        seekBy(delta)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()

        seekFeedbackTask?.cancel()
        seekFeedbackText = direction == .forward
            ? String(localized: "Forward 15 Seconds")
            : String(localized: "Back 15 Seconds")
        seekFeedbackIcon = direction == .forward ? "goforward.15" : "gobackward.15"
        withAnimation(.easeOut(duration: 0.16)) {
            showSeekFeedback = true
        }

        seekFeedbackTask = Task {
            try? await Task.sleep(nanoseconds: 700_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                withAnimation(.easeIn(duration: 0.16)) {
                    showSeekFeedback = false
                }
            }
        }
    }

    private func handlePan(_ event: PlayerPanEvent) {
        switch event {
        case .began:
            guard playbackRange != nil else { return }
            seekFeedbackTask?.cancel()
            panStartTime = currentTime
            beginScrubbing()
            seekFeedbackIcon = "arrow.left.and.right"
            seekFeedbackText = formatTime(currentTime)
            showSeekFeedback = true

        case .changed(let progress):
            guard let range = playbackRange else { return }
            let seekRange = min(max((range.upperBound - range.lowerBound) * 0.1, 60), 600)
            previewSeek(panStartTime + Double(progress) * seekRange)
            seekFeedbackText = "\(formatTime(currentTime)) / \(formatTime(range.upperBound))"

        case .ended:
            guard isScrubbing else { return }
            seek(to: currentTime)
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            hideSeekFeedbackAfterDelay()

        case .cancelled:
            guard isScrubbing else { return }
            currentTime = panStartTime
            isDraggingSeek = false
            isScrubbing = false
            updateSubtitle(at: currentTime)
            applyPlaybackRate()
            scheduleControlsAutoHide()
            hideSeekFeedbackAfterDelay()
        }
    }

    private func hideSeekFeedbackAfterDelay() {
        seekFeedbackTask?.cancel()
        seekFeedbackTask = Task {
            try? await Task.sleep(nanoseconds: 450_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                withAnimation(.easeIn(duration: 0.16)) {
                    showSeekFeedback = false
                }
            }
        }
    }

    private func handleVerticalPan(_ event: PlayerVerticalPanEvent) {
        switch event {
        case .began(let control):
            seekFeedbackTask?.cancel()
            brightnessStart = UIScreen.main.brightness
            volumeStart = systemVolume.volume
            seekFeedbackIcon = control == .brightness ? "sun.max.fill" : "speaker.wave.2.fill"
            let value = control == .brightness ? brightnessStart : Double(volumeStart)
            seekFeedbackText = "\(Int((value * 100).rounded()))%"
            showSeekFeedback = true

        case .changed(let control, let progress):
            let value: Double
            switch control {
            case .brightness:
                value = min(1, max(0, brightnessStart + Double(progress)))
                UIScreen.main.brightness = value
            case .volume:
                value = Double(systemVolume.setVolume(volumeStart + Float(progress)))
            }
            seekFeedbackText = "\(Int((value * 100).rounded()))%"

        case .ended, .cancelled:
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            hideSeekFeedbackAfterDelay()
        }
    }

    private func refreshSubtitle() {
        let seconds = player.currentTime().seconds
        updateSubtitle(at: isScrubbing || !seconds.isFinite ? currentTime : seconds)
    }

    private func updateSubtitle(at seconds: TimeInterval) {
        guard let subtitleTimeline else { return }
        let text = subtitleTimeline.textAt(
            positionMs: SubtitleParser.milliseconds(seconds),
            offsetMs: subtitleOffsetMs
        )
        if text != subtitleText { subtitleText = text }
    }

    private func importSubtitle(_ result: Result<[URL], Error>) {
        defer { keepControlsVisibleForInteraction() }
        do {
            guard let url = try result.get().first else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer {
                if scoped { url.stopAccessingSecurityScopedResource() }
            }

            let data = try Data(contentsOf: url)
            let text = String(data: data, encoding: .utf8)
                ?? String(data: data, encoding: .unicode)
                ?? String(data: data, encoding: .shiftJIS)
                ?? ""
            if applySubtitle(text, label: url.lastPathComponent) {
                selectedOnlineSubtitleURL = nil
            } else {
                showSubtitleStatus(String(localized: "No valid subtitles found."), autoHide: true)
            }
        } catch {
            showSubtitleStatus(String(localized: "Couldn’t import subtitles. \(error.localizedDescription)"), autoHide: true)
        }
    }

    private func applySubtitle(_ text: String, label: String?) -> Bool {
        let timeline = SubtitleTimeline(text: text)
        guard timeline.cueCount > 0 else { return false }

        subtitleTimeline = timeline
        updateSubtitleObserver()
        refreshSubtitle()
        if let label {
            showSubtitleStatus(String(localized: "Subtitles loaded (\(Int(timeline.cueCount))) · \(label)"), autoHide: true)
        } else {
            subtitleStatusTask?.cancel()
            subtitleStatus = ""
        }
        return true
    }

    private func turnOffSubtitles() {
        allowsAutomaticSubtitleSelection = false
        manualSubtitleTask?.cancel()
        subtitleTimeline = nil
        updateSubtitleObserver()
        subtitleText = ""
        selectedOnlineSubtitleURL = nil
        showSubtitleStatus(String(localized: "Subtitles off"), autoHide: true)
        keepControlsVisibleForInteraction()
    }

    private func showSubtitleStatus(_ message: String, autoHide: Bool = false) {
        subtitleStatusTask?.cancel()
        subtitleStatus = message
        guard autoHide else { return }
        subtitleStatusTask = Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                if subtitleStatus == message { subtitleStatus = "" }
            }
        }
    }

    private func adjustOffset(by deltaMs: Int64) {
        guard showingSubtitleSettings else { return }
        let next = subtitleOffsetMs + deltaMs
        if (subtitleOffsetMs < 0 && next >= 0) || (subtitleOffsetMs > 0 && next <= 0) {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
        setSubtitleOffset(next)
    }

    private func setSubtitleOffset(_ offsetMs: Int64) {
        subtitleOffsetMs = offsetMs
        refreshSubtitle()
    }

    private func toggleControlsVisibility() {
        showControls.toggle()
        if showControls {
            scheduleControlsAutoHide()
        } else {
            hideControlsTask?.cancel()
        }
    }

    private func keepControlsVisibleForInteraction() {
        showControls = true
        scheduleControlsAutoHide()
    }

    private func scheduleControlsAutoHide() {
        hideControlsTask?.cancel()

        guard !isScrubbing, !isHoldingSpeed, !showingSubtitleSettings else { return }
        guard player.timeControlStatus == .playing || isPlaying else {
            showControls = true
            return
        }

        hideControlsTask = Task {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard !showingSubtitleSearch,
                      !showingSubtitleImporter,
                      !showingSubtitleSettings,
                      !isScrubbing,
                      !isHoldingSpeed,
                      subtitlecatPage == nil,
                      player.timeControlStatus == .playing else {
                    return
                }
                showControls = false
            }
        }
    }

    private var subtitleSearchQuery: String {
        searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func loadInitialSubtitle() async {
        guard !didStartAutomaticSubtitleSearch, candidate.kind != .blob, !Task.isCancelled else { return }
        didStartAutomaticSubtitleSearch = true
        defer { allowsAutomaticSubtitleSelection = false }

        let identifier = VideoIDExtractor.extract(from: [candidate.pageUrl, candidate.url])
        let query = identifier.isEmpty ? pageTitle.trimmingCharacters(in: .whitespacesAndNewlines) : identifier
        guard !query.isEmpty else { return }
        if searchQuery.isEmpty { searchQuery = query }
        await searchOnlineSubtitles(query)
        guard !Task.isCancelled, allowsAutomaticSubtitleSelection,
              lastSubtitleSearchQuery == query, let subtitle = onlineSubtitles.first else { return }
        await loadRemoteSubtitle(subtitle, automatically: true)
    }

    private func requestSubtitleSearch() {
        let query = subtitleSearchQuery
        guard !query.isEmpty, !isSearchingSubtitles, downloadingSubtitleURL == nil else { return }
        manualSubtitleTask?.cancel()
        manualSubtitleTask = Task { await searchOnlineSubtitles(query) }
    }

    private func searchOnlineSubtitles(_ query: String) async {
        guard !query.isEmpty, !Task.isCancelled, !isSearchingSubtitles, downloadingSubtitleURL == nil else { return }

        isSearchingSubtitles = true
        lastSubtitleSearchQuery = nil
        onlineSubtitles = []
        subtitleSearchMessage = ""
        defer { isSearchingSubtitles = false }

        do {
            var components = URLComponents(string: "https://api-shoulei-ssl.xunlei.com/oracle/subtitle")
            components?.queryItems = [URLQueryItem(name: "name", value: query)]
            guard let url = components?.url else { throw URLError(.badURL) }

            var request = URLRequest(url: url)
            request.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                throw URLError(.badServerResponse)
            }

            let decoded = try JSONDecoder().decode(RemoteSubtitleSearchResponse.self, from: data)
            try Task.checkCancellation()
            onlineSubtitles = (decoded.data ?? [])
                .filter { $0.url.lowercased().contains(".srt") || $0.url.lowercased().contains(".vtt") }
            lastSubtitleSearchQuery = query
        } catch {
            guard !Task.isCancelled else { return }
            subtitleSearchMessage = String(localized: "Subtitle search failed. \(error.localizedDescription)")
        }
    }

    private func loadRemoteSubtitle(_ item: OnlineSubtitle, automatically: Bool = false) async {
        guard !Task.isCancelled, downloadingSubtitleURL == nil, !isSearchingSubtitles else { return }
        guard let url = URL(string: item.url) else {
            subtitleSearchMessage = String(localized: "Invalid subtitle link.")
            return
        }
        if !automatically {
            downloadingSubtitleURL = item.url
            subtitleSearchMessage = ""
        }
        defer { if !automatically { downloadingSubtitleURL = nil } }

        do {
            var request = URLRequest(url: url)
            request.setValue("text/plain,*/*", forHTTPHeaderField: "Accept")
            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                throw URLError(.badServerResponse)
            }

            guard !Task.isCancelled, !automatically || allowsAutomaticSubtitleSelection else { return }
            let text = String(data: data, encoding: .utf8)
                ?? String(data: data, encoding: .unicode)
                ?? String(data: data, encoding: .shiftJIS)
                ?? ""
            guard applySubtitle(text, label: automatically ? nil : item.name) else {
                subtitleSearchMessage = String(localized: "No valid subtitles found.")
                return
            }
            selectedOnlineSubtitleURL = item.url
            if !automatically { showingSubtitleSearch = false }
        } catch {
            guard !Task.isCancelled, !automatically || allowsAutomaticSubtitleSelection else { return }
            subtitleSearchMessage = String(localized: "Couldn’t download subtitles. \(error.localizedDescription)")
        }
    }

    private func formatTime(_ seconds: TimeInterval, showHours: Bool = false) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "00:00" }
        let total = Int(seconds.rounded(.down))
        let s = total % 60
        let m = (total / 60) % 60
        let h = total / 3600
        if showHours || h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%02d:%02d", m, s)
    }
}

private struct SubtitleStepButton: View {
    let title: LocalizedStringKey
    let step: (Int64) -> Void
    @State private var didRepeat = false

    var body: some View {
        Button(title) {
            if !didRepeat { step(100) }
            didRepeat = false
        }
        .buttonStyle(RepeatStyle(didRepeat: $didRepeat, step: step))
    }

    private struct RepeatStyle: ButtonStyle {
        @Environment(\.scenePhase) private var scenePhase
        @Binding var didRepeat: Bool
        let step: (Int64) -> Void

        func makeBody(configuration: Configuration) -> some View {
            let pressed = configuration.isPressed && scenePhase == .active
            configuration.label
                .font(.body.weight(.medium))
                .frame(minWidth: 64, minHeight: 44)
                .background(.primary.opacity(pressed ? 0.18 : 0.08), in: Capsule())
                .contentShape(Capsule())
                .task(id: pressed) { @MainActor in
                    guard pressed else { return }
                    didRepeat = false
                    let start = ContinuousClock.now
                    do {
                        try await Task.sleep(for: .milliseconds(400))
                        while !Task.isCancelled {
                            didRepeat = true
                            step(start.duration(to: .now) >= .milliseconds(1500) ? 500 : 100)
                            try await Task.sleep(for: .milliseconds(150))
                        }
                    } catch { return }
                }
        }
    }
}

private struct PlayerGlassSurface<SurfaceShape: Shape>: ViewModifier {
    let shape: SurfaceShape
    var fallbackMaterial: Material = .ultraThin
    var interactive = true
    var usesClearGlass = false

    @Environment(\.isEnabled) private var isEnabled

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            let glass: Glass = usesClearGlass ? .clear : .regular
            content.glassEffect(glass.interactive(interactive && isEnabled), in: shape)
        } else {
            content.background(fallbackMaterial, in: shape)
        }
    }
}

private struct SpeedSample {
    let eventCount: Int
    let bytes: Int64
    let observedBitrate: Double
    let time: TimeInterval
}

private struct NetworkSpeedText: View {
    let speed: String?

    var body: some View {
        if let speed {
            Text(speed)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.white.opacity(0.76))
                .shadow(color: .black.opacity(0.8), radius: 2, y: 1)
                .lineLimit(1)
                .padding(.leading, 8)
        }
    }
}

struct PlayerProgressBar: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let bufferedRanges: [ClosedRange<Double>]
    let accentColor: Color
    let isExpanded: Bool
    let onEditingChanged: (Bool) -> Void
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState private var isDragging = false
    @State private var isEditing = false

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Rectangle().fill(.white.opacity(0.34))
                ForEach(bufferedRanges.indices, id: \.self) { index in
                    let start = fraction(at: bufferedRanges[index].lowerBound)
                    let end = fraction(at: bufferedRanges[index].upperBound)
                    Rectangle()
                        .fill(.white.opacity(0.32))
                        .frame(width: geometry.size.width * (end - start))
                        .offset(x: geometry.size.width * start)
                }
                Rectangle()
                    .fill(accentColor)
                    .frame(width: geometry.size.width * progressFraction)
            }
            .mask {
                Capsule()
                    .frame(height: isExpanded ? 14 : 7)
                    .animation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.82),
                               value: isExpanded)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($isDragging) { _, dragging, _ in dragging = true }
                    .onChanged { gesture in
                        guard isEnabled, geometry.size.width > 0 else { return }
                        if !isEditing {
                            isEditing = true
                            onEditingChanged(true)
                        }
                        let fraction = min(1, max(0, gesture.location.x / geometry.size.width))
                        value = range.lowerBound + Double(fraction) * (range.upperBound - range.lowerBound)
                    }
                    .onEnded { _ in finishEditing() },
                including: isEnabled ? .all : .none
            )
        }
        .frame(height: 44)
        .opacity(isEnabled ? 1 : 0.4)
        .onChange(of: isDragging) { dragging in
            if !dragging { finishEditing() }
        }
        .onChange(of: isEnabled) { enabled in
            if !enabled { finishEditing() }
        }
        .onDisappear { finishEditing() }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Playback Position")
        .accessibilityValue(Text(Double(progressFraction), format: .percent.precision(.fractionLength(0))))
        .accessibilityAdjustableAction { direction in
            guard isEnabled else { return }
            let step = (range.upperBound - range.lowerBound) * 0.05
            onEditingChanged(true)
            switch direction {
            case .increment:
                value = min(range.upperBound, value + step)
            case .decrement:
                value = max(range.lowerBound, value - step)
            @unknown default:
                break
            }
            onEditingChanged(false)
        }
    }

    private func finishEditing() {
        guard isEditing else { return }
        isEditing = false
        onEditingChanged(false)
    }

    private var progressFraction: CGFloat {
        fraction(at: value)
    }

    private func fraction(at time: Double) -> CGFloat {
        let span = range.upperBound - range.lowerBound
        guard span > 0 else { return 0 }
        return CGFloat(min(1, max(0, (time - range.lowerBound) / span)))
    }

}

enum PlayerSeekDirection {
    case backward
    case forward
}

enum PlayerPanEvent {
    case began
    case changed(CGFloat)
    case ended
    case cancelled
}

enum PlayerVerticalControl {
    case brightness
    case volume
}

enum PlayerVerticalPanEvent {
    case began(PlayerVerticalControl)
    case changed(PlayerVerticalControl, CGFloat)
    case ended
    case cancelled
}

@MainActor
final class PlayerSystemVolumeControl {
    // Keep the native control mounted for its system-volume connection while
    // the player presents its existing gesture feedback instead of a slider.
    let view = MPVolumeView(frame: CGRect(x: -1000, y: -1000, width: 200, height: 44))

    init() {
        view.isUserInteractionEnabled = false
        view.accessibilityElementsHidden = true
    }

    var volume: Float { AVAudioSession.sharedInstance().outputVolume }

    @discardableResult
    func setVolume(_ value: Float) -> Float {
        guard view.window != nil,
              let slider = view.subviews.compactMap({ $0 as? UISlider }).first else {
            return volume
        }
        slider.setValue(min(1, max(0, value)), animated: false)
        slider.sendActions(for: .valueChanged)
        return slider.value
    }
}

@MainActor
final class PlayerPictureInPicture: NSObject, ObservableObject, AVPictureInPictureControllerDelegate {
    @Published private(set) var isPossible = false
    @Published private(set) var isPresenting = false
    @Published private(set) var errorMessage: String?

    private var controller: AVPictureInPictureController?
    private var possibilityObservation: NSKeyValueObservation?
    private var isRestoringPlayer = false

    func attach(to layer: AVPlayerLayer) {
        guard AVPictureInPictureController.isPictureInPictureSupported(),
              let controller = AVPictureInPictureController(playerLayer: layer) else { return }

        self.controller = controller
        controller.delegate = self
        possibilityObservation = controller.observe(\.isPictureInPicturePossible, options: [.initial, .new]) {
            [weak self] observedController, _ in
            let controllerID = ObjectIdentifier(observedController)
            DispatchQueue.main.async {
                guard let self, let controller = self.controller, ObjectIdentifier(controller) == controllerID else { return }
                self.isPossible = controller.isPictureInPicturePossible
            }
        }
    }

    func detach(from layer: AVPlayerLayer) {
        guard let controller, controller.playerLayer === layer else { return }
        stop()
        controller.delegate = nil
        possibilityObservation?.invalidate()
        possibilityObservation = nil
        self.controller = nil
    }

    func setAllowsAutomaticStart(_ allowsAutomaticStart: Bool) {
        if let controller, controller.canStartPictureInPictureAutomaticallyFromInline != allowsAutomaticStart {
            controller.canStartPictureInPictureAutomaticallyFromInline = allowsAutomaticStart
        }
    }

    func start() {
        guard let controller, controller.isPictureInPicturePossible, !isPresenting else { return }
        errorMessage = nil
        controller.startPictureInPicture()
    }

    func stop() {
        if let controller, controller.isPictureInPictureActive {
            controller.stopPictureInPicture()
        }
    }

    nonisolated func pictureInPictureControllerWillStartPictureInPicture(_ controller: AVPictureInPictureController) {
        let controllerID = ObjectIdentifier(controller)
        DispatchQueue.main.async { [weak self] in
            guard let self, self.controller.map(ObjectIdentifier.init) == controllerID else { return }
            self.isRestoringPlayer = false
            self.errorMessage = nil
            self.isPresenting = true
        }
    }

    nonisolated func pictureInPictureController(
        _ controller: AVPictureInPictureController,
        failedToStartPictureInPictureWithError error: Error
    ) {
        let controllerID = ObjectIdentifier(controller)
        let message = String(localized: "Couldn’t start Picture in Picture. \(error.localizedDescription)")
        DispatchQueue.main.async { [weak self] in
            guard let self, self.controller.map(ObjectIdentifier.init) == controllerID else { return }
            self.isPresenting = false
            self.errorMessage = message
        }
    }

    nonisolated func pictureInPictureController(
        _ controller: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping @Sendable (Bool) -> Void
    ) {
        // The fullscreen player stays presented, including its current playback item.
        let controllerID = ObjectIdentifier(controller)
        DispatchQueue.main.async { [weak self] in
            guard let self, let controller = self.controller, ObjectIdentifier(controller) == controllerID else {
                completionHandler(false)
                return
            }
            self.isRestoringPlayer = controller.playerLayer.player?.currentItem != nil
            completionHandler(self.isRestoringPlayer)
        }
    }

    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        let controllerID = ObjectIdentifier(controller)
        DispatchQueue.main.async { [weak self] in
            guard let self, let controller = self.controller, ObjectIdentifier(controller) == controllerID else { return }
            if !self.isRestoringPlayer && UIApplication.shared.applicationState == .background {
                controller.playerLayer.player?.pause()
            }
            self.isPresenting = false
        }
    }
}

struct PlayerLayerView: UIViewRepresentable {
    let player: AVPlayer
    let pictureInPicture: PlayerPictureInPicture
    let allowsAutomaticPictureInPicture: Bool
    let systemVolume: PlayerSystemVolumeControl
    let onSingleTap: () -> Void
    let onDoubleTap: (PlayerSeekDirection) -> Void
    let onPan: (PlayerPanEvent) -> Void
    let onVerticalPan: (PlayerVerticalPanEvent) -> Void
    let onHoldChanged: (Bool) -> Void
    let canSeek: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(
            pictureInPicture: pictureInPicture,
            onSingleTap: onSingleTap,
            onDoubleTap: onDoubleTap,
            onPan: onPan,
            onVerticalPan: onVerticalPan,
            onHoldChanged: onHoldChanged,
            canSeek: canSeek
        )
    }

    func makeUIView(context: Context) -> PlayerLayerContainerView {
        let view = PlayerLayerContainerView()
        view.playerLayer.player = player
        pictureInPicture.attach(to: view.playerLayer)
        view.addSubview(systemVolume.view)

        let singleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleSingleTap))
        let doubleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        singleTap.require(toFail: doubleTap)
        let pan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handlePan(_:)))
        pan.name = "horizontalSeek"
        pan.delegate = context.coordinator
        let verticalPan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleVerticalPan(_:)))
        verticalPan.name = "verticalControl"
        verticalPan.delegate = context.coordinator
        let hold = UILongPressGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleHold(_:)))
        hold.minimumPressDuration = 0.4
        hold.allowableMovement = 15
        singleTap.require(toFail: hold)
        view.addGestureRecognizer(singleTap)
        view.addGestureRecognizer(doubleTap)
        view.addGestureRecognizer(pan)
        view.addGestureRecognizer(verticalPan)
        view.addGestureRecognizer(hold)
        return view
    }

    func updateUIView(_ uiView: PlayerLayerContainerView, context: Context) {
        if uiView.playerLayer.player !== player {
            uiView.playerLayer.player = player
        }
        pictureInPicture.setAllowsAutomaticStart(allowsAutomaticPictureInPicture)
        context.coordinator.onSingleTap = onSingleTap
        context.coordinator.onDoubleTap = onDoubleTap
        context.coordinator.onPan = onPan
        context.coordinator.onVerticalPan = onVerticalPan
        context.coordinator.onHoldChanged = onHoldChanged
        context.coordinator.canSeek = canSeek
    }

    static func dismantleUIView(_ view: PlayerLayerContainerView, coordinator: Coordinator) {
        coordinator.pictureInPicture.detach(from: view.playerLayer)
        coordinator.onHoldChanged(false)
        view.playerLayer.player = nil
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        let pictureInPicture: PlayerPictureInPicture
        var onSingleTap: () -> Void
        var onDoubleTap: (PlayerSeekDirection) -> Void
        var onPan: (PlayerPanEvent) -> Void
        var onVerticalPan: (PlayerVerticalPanEvent) -> Void
        var onHoldChanged: (Bool) -> Void
        var canSeek: Bool
        private var activeVerticalControl: PlayerVerticalControl = .brightness

        init(
            pictureInPicture: PlayerPictureInPicture,
            onSingleTap: @escaping () -> Void,
            onDoubleTap: @escaping (PlayerSeekDirection) -> Void,
            onPan: @escaping (PlayerPanEvent) -> Void,
            onVerticalPan: @escaping (PlayerVerticalPanEvent) -> Void,
            onHoldChanged: @escaping (Bool) -> Void,
            canSeek: Bool
        ) {
            self.pictureInPicture = pictureInPicture
            self.onSingleTap = onSingleTap
            self.onDoubleTap = onDoubleTap
            self.onPan = onPan
            self.onVerticalPan = onVerticalPan
            self.onHoldChanged = onHoldChanged
            self.canSeek = canSeek
        }

        @objc func handleSingleTap() {
            onSingleTap()
        }

        @objc func handleHold(_ recognizer: UILongPressGestureRecognizer) {
            switch recognizer.state {
            case .began:
                onHoldChanged(true)
            case .ended, .cancelled, .failed:
                onHoldChanged(false)
            default:
                break
            }
        }

        @objc func handleDoubleTap(_ recognizer: UITapGestureRecognizer) {
            guard let view = recognizer.view else { return }
            let direction: PlayerSeekDirection = recognizer.location(in: view).x < view.bounds.midX ? .backward : .forward
            onDoubleTap(direction)
        }

        @objc func handlePan(_ recognizer: UIPanGestureRecognizer) {
            guard let view = recognizer.view, view.bounds.width > 0 else { return }
            let translation = recognizer.translation(in: view)

            switch recognizer.state {
            case .began:
                onPan(.began)
            case .changed:
                onPan(.changed(translation.x / view.bounds.width))
            case .ended:
                onPan(.ended)
            case .cancelled, .failed:
                onPan(.cancelled)
            default:
                break
            }
        }

        @objc func handleVerticalPan(_ recognizer: UIPanGestureRecognizer) {
            guard let view = recognizer.view, view.bounds.height > 0 else { return }
            let translation = recognizer.translation(in: view)

            switch recognizer.state {
            case .began:
                activeVerticalControl = recognizer.location(in: view).x < view.bounds.midX ? .brightness : .volume
                onVerticalPan(.began(activeVerticalControl))
            case .changed:
                onVerticalPan(.changed(activeVerticalControl, -translation.y / view.bounds.height))
            case .ended:
                onVerticalPan(.ended)
            case .cancelled, .failed:
                onVerticalPan(.cancelled)
            default:
                break
            }
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return true }
            let velocity = pan.velocity(in: pan.view)
            if pan.name == "verticalControl" {
                return abs(velocity.y) > abs(velocity.x) * 1.2
            }
            return canSeek && abs(velocity.x) > abs(velocity.y) * 1.2
        }
    }
}

final class PlayerLayerContainerView: UIView {
    override class var layerClass: AnyClass {
        AVPlayerLayer.self
    }

    var playerLayer: AVPlayerLayer {
        layer as! AVPlayerLayer
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        playerLayer.videoGravity = .resizeAspect
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

struct SubtitlecatWebView: UIViewRepresentable {
    let url: URL

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.allowsInlineMediaPlayback = true
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.load(URLRequest(url: url))
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        if webView.url != url {
            webView.load(URLRequest(url: url))
        }
    }
}

struct WebSheetPage: Identifiable {
    let id = UUID()
    let url: URL
}
