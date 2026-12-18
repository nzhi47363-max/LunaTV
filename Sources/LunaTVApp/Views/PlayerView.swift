import SwiftUI
import AVKit
import AVFoundation

struct PlayerView: View {
    @EnvironmentObject private var store: AppStore
    @State var currentItem: VideoItem
    @State private var currentEpisodeIndex: Int = 0
    @State private var enhanceMode: EnhanceMode = .balanced
    @State private var adBlockOn: Bool = true
    @State private var alternativeSources: [VideoItem] = []
    @State private var loadingSources = false

    @State private var player = AVPlayer()
    @State private var videoOutput: AVPlayerItemVideoOutput?
    @State private var isPlaying = false
    @State private var currentTime: Double = 0
    @State private var duration: Double = 0
    @State private var isSeeking = false
    @State private var showControls = true
    @State private var timeObserver: Any?
    @State private var statusMessage: String = ""

    init(item: VideoItem, initialEpisodeIndex: Int? = nil) {
        _currentItem = State(initialValue: item)
        if let idx = initialEpisodeIndex {
            _currentEpisodeIndex = State(initialValue: idx)
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                playerSection
                controlBarSection
                sourcePickerSection
                episodeGridSection
                if !currentItem.blurb.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("简介")
                            .font(.headline)
                        Text(currentItem.blurb)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal)
                }
            }
            .padding(.bottom, 32)
        }
        .navigationTitle(currentItem.title)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            ToolbarItem(placement: .automatic) {
                Button {
                    store.toggleFavorite(currentItem)
                } label: {
                    Label(
                        store.isFavorite(currentItem) ? "已收藏" : "收藏",
                        systemImage: store.isFavorite(currentItem) ? "heart.fill" : "heart"
                    )
                    .foregroundStyle(store.isFavorite(currentItem) ? .red : .primary)
                }
            }
        }
        .onAppear {
            enhanceMode = store.defaultEnhanceMode
            adBlockOn = store.adBlockEnabled
            if let saved = store.savedRecord(for: currentItem.title),
               saved.episodeIndex < currentItem.episodes.count {
                currentEpisodeIndex = saved.episodeIndex
                loadEpisode(at: currentEpisodeIndex, seekTo: saved.positionSeconds)
            } else {
                loadEpisode(at: currentEpisodeIndex, seekTo: 0)
            }
            loadAlternativeSources()
            installTimeObserver()
        }
        .onDisappear {
            saveProgressNow()
            removeTimeObserver()
            player.pause()
            player.replaceCurrentItem(with: nil)
        }
    }

    // MARK: - Player Section

    private var playerSection: some View {
        ZStack {
            Color.black
            if enhanceMode == .off {
                VideoPlayer(player: player)
            } else {
                MetalEnhancedPlayerView(videoOutput: videoOutput, mode: enhanceMode)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            showControls.toggle()
                        }
                    }
                if showControls {
                    enhancedOverlayControls
                }
            }
        }
        .aspectRatio(16 / 9, contentMode: .fit)
        .frame(maxWidth: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal)
    }

    private var enhancedOverlayControls: some View {
        VStack {
            HStack {
                Text("\(currentItem.title) · \(currentEpisodeTitle)")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Spacer()
                Text("Metal \(enhanceMode.label)")
                    .font(.caption2.bold())
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(.green.opacity(0.85), in: Capsule())
                    .foregroundStyle(.white)
            }
            .padding(10)
            .background(LinearGradient(colors: [.black.opacity(0.65), .clear], startPoint: .top, endPoint: .bottom))

            Spacer()

            HStack(spacing: 28) {
                Button { seekBy(-15) } label: {
                    Image(systemName: "gobackward.15")
                        .font(.title2)
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)

                Button { togglePlayPause() } label: {
                    Image(systemName: isPlaying ? "pause.circle.fill" : "play.circle.fill")
                        .font(.system(size: 46))
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)

                Button { seekBy(15) } label: {
                    Image(systemName: "goforward.15")
                        .font(.title2)
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
            }

            Spacer()

            HStack(spacing: 10) {
                Text(formatTime(currentTime))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.white)
                Slider(
                    value: Binding(
                        get: { duration > 0 ? min(currentTime, duration) : 0 },
                        set: { newVal in
                            currentTime = newVal
                        }
                    ),
                    in: 0...max(duration, 1),
                    onEditingChanged: { editing in
                        isSeeking = editing
                        if !editing {
                            player.seek(to: CMTime(seconds: currentTime, preferredTimescale: 600))
                        }
                    }
                )
                .tint(.green)
                Text(formatTime(duration))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.white)
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 10)
            .background(LinearGradient(colors: [.clear, .black.opacity(0.75)], startPoint: .top, endPoint: .bottom))
        }
    }

    // MARK: - Control Bar (AI Enhance + AdBlock)

    private var controlBarSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Text("AI 画质")
                    .font(.subheadline.weight(.medium))
                Picker("AI 画质", selection: $enhanceMode) {
                    ForEach(EnhanceMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(maxWidth: 260)

                Spacer()

                Toggle(isOn: $adBlockOn) {
                    Text("智能去广告")
                        .font(.subheadline)
                }
                .toggleStyle(.switch)
                .fixedSize()
                .onChange(of: adBlockOn) { _ in
                    let pos = currentTime
                    loadEpisode(at: currentEpisodeIndex, seekTo: pos)
                }
            }

            if !statusMessage.isEmpty {
                Text(statusMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal)
    }

    // MARK: - Source Switching

    private var sourcePickerSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("播放源")
                    .font(.headline)
                if loadingSources {
                    ProgressView().scaleEffect(0.7)
                }
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    let allSources = ([currentItem] + alternativeSources.filter { $0.id != currentItem.id })
                    ForEach(allSources) { src in
                        let selected = src.id == currentItem.id
                        Button {
                            guard !selected else { return }
                            let pos = currentTime
                            currentItem = src
                            let safeIdx = min(currentEpisodeIndex, max(0, src.episodes.count - 1))
                            currentEpisodeIndex = safeIdx
                            loadEpisode(at: safeIdx, seekTo: pos)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(src.sourceName)
                                    .font(.subheadline.weight(.semibold))
                                Text("\(src.episodes.count) 集")
                                    .font(.caption2)
                                    .opacity(0.8)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(selected ? Color.green : Color.secondary.opacity(0.15))
                            .foregroundStyle(selected ? .white : .primary)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(.horizontal)
    }

    // MARK: - Episodes

    private var episodeGridSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("选集（共 \(currentItem.episodes.count) 集）")
                .font(.headline)

            let columns = [GridItem(.adaptive(minimum: 82), spacing: 8)]
            LazyVGrid(columns: columns, spacing: 8) {
                ForEach(Array(currentItem.episodes.enumerated()), id: \.offset) { idx, ep in
                    let isCurrent = idx == currentEpisodeIndex
                    Button {
                        currentEpisodeIndex = idx
                        loadEpisode(at: idx, seekTo: 0)
                    } label: {
                        Text(ep.title)
                            .font(.caption.weight(isCurrent ? .bold : .regular))
                            .lineLimit(1)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .padding(.horizontal, 6)
                            .background(isCurrent ? Color.green : Color.secondary.opacity(0.14))
                            .foregroundStyle(isCurrent ? .white : .primary)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.horizontal)
    }

    // MARK: - Playback Helpers

    private var currentEpisodeTitle: String {
        guard currentEpisodeIndex < currentItem.episodes.count else { return "" }
        return currentItem.episodes[currentEpisodeIndex].title
    }

    private func loadEpisode(at index: Int, seekTo seconds: Double) {
        guard index >= 0, index < currentItem.episodes.count else { return }
        let ep = currentItem.episodes[index]
        guard let url = AdBlockProxy.shared.proxiedURL(for: ep.url, enableAdBlock: adBlockOn) else {
            statusMessage = "无效播放地址"
            return
        }

        statusMessage = "正在加载 \(currentItem.sourceName) · \(ep.title)..."
        let asset = AVURLAsset(url: url)
        let item = AVPlayerItem(asset: asset)
        item.preferredForwardBufferDuration = 30
        item.canUseNetworkResourcesForLiveStreamingWhilePaused = true

        let outputAttrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ]
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: outputAttrs)
        item.add(output)
        videoOutput = output

        player.automaticallyWaitsToMinimizeStalling = false
        player.replaceCurrentItem(with: item)
        if seconds > 2 {
            player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600))
        }
        player.play()
        isPlaying = true
        statusMessage = "\(currentItem.sourceName) · \(ep.title)\(adBlockOn ? " · 已开启去广告" : "")"
    }

    private func loadAlternativeSources() {
        loadingSources = true
        let title = currentItem.title
        let enabled = store.enabledSources
        Task {
            let found = await SourceService.shared.search(query: title, sources: enabled)
            let filtered = found.filter { $0.title.contains(title) || title.contains($0.title) }
            await MainActor.run {
                alternativeSources = filtered
                loadingSources = false
            }
        }
    }

    private func togglePlayPause() {
        if isPlaying {
            player.pause()
            isPlaying = false
        } else {
            player.play()
            isPlaying = true
        }
    }

    private func seekBy(_ delta: Double) {
        let target = max(0, min(duration > 0 ? duration : currentTime + delta, currentTime + delta))
        currentTime = target
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600))
    }

    private func installTimeObserver() {
        let interval = CMTime(seconds: 0.5, preferredTimescale: 600)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { time in
            if !isSeeking {
                currentTime = time.seconds.isFinite ? time.seconds : 0
            }
            if let dur = player.currentItem?.duration.seconds, dur.isFinite, dur > 0 {
                duration = dur
            }
            isPlaying = player.rate > 0
            if let err = player.currentItem?.error {
                statusMessage = "播放出错: \(err.localizedDescription)（可尝试切换上方播放源）"
            }
        }
    }

    private func removeTimeObserver() {
        if let obs = timeObserver {
            player.removeTimeObserver(obs)
            timeObserver = nil
        }
    }

    private func saveProgressNow() {
        guard currentTime > 2 else { return }
        store.recordProgress(
            item: currentItem,
            episodeIndex: currentEpisodeIndex,
            position: currentTime,
            duration: duration
        )
    }

    private func formatTime(_ sec: Double) -> String {
        guard sec.isFinite, sec >= 0 else { return "00:00" }
        let total = Int(sec)
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%02d:%02d", m, s)
    }
}
