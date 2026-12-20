import SwiftUI
import AVKit
import AVFoundation
#if os(macOS)
import AppKit
#endif

struct PlayerView: View {
    @EnvironmentObject private var store: AppStore
    @State var currentItem: VideoItem
    @State private var currentEpisodeIndex: Int = 0
    @State private var enhanceMode: EnhanceMode = .balanced
    @State private var adBlockOn: Bool = true
    @State private var autoFailoverOn: Bool = true
    @State private var alternativeSources: [VideoItem] = []
    @State private var loadingSources = false
    @State private var sourceLatencies: [String: Int] = [:] // >0: ms, -1: 不可用
    @State private var failedSourceIds: Set<String> = []
    @State private var isFailingOver = false

    @State private var player = AVPlayer()
    @State private var videoOutput: AVPlayerItemVideoOutput?
    @State private var isPlaying = false
    @State private var userWantsPlay = true
    @State private var currentTime: Double = 0
    @State private var duration: Double = 0
    @State private var isSeeking = false
    @State private var showControls = true
    @State private var isFullscreen = false
    @State private var timeObserver: Any?
    @State private var statusMessage: String = ""
    @State private var loadStartedAt: Date = Date()
    @State private var lastProgressAt: Date = Date()
    @State private var lastObservedTime: Double = -1

    init(item: VideoItem, initialEpisodeIndex: Int? = nil) {
        _currentItem = State(initialValue: item)
        if let idx = initialEpisodeIndex {
            _currentEpisodeIndex = State(initialValue: idx)
        }
    }

    var body: some View {
        Group {
            if isFullscreen {
                fullscreenPlayerView
            } else {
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
            }
        }
        .navigationTitle(isFullscreen ? "" : currentItem.title)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(isFullscreen ? .hidden : .visible, for: .navigationBar)
        .toolbar(isFullscreen ? .hidden : .visible, for: .tabBar)
        .statusBarHidden(isFullscreen)
        #else
        .toolbar(isFullscreen ? .hidden : .visible, for: .windowToolbar)
        #endif
        .toolbar {
            if !isFullscreen {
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
        }
        .onChange(of: isFullscreen) { full in
            #if os(macOS)
            if let win = NSApp.keyWindow {
                let isCurrentlyFull = win.styleMask.contains(.fullScreen)
                if full != isCurrentlyFull {
                    win.toggleFullScreen(nil)
                }
            }
            #endif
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
            #if os(macOS)
            if isFullscreen, let win = NSApp.keyWindow, win.styleMask.contains(.fullScreen) {
                win.toggleFullScreen(nil)
            }
            #endif
            saveProgressNow()
            removeTimeObserver()
            player.pause()
            player.replaceCurrentItem(with: nil)
        }
    }

    // MARK: - Fullscreen Player

    private var fullscreenPlayerView: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            playerCoreView
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
        // 按 Esc 键快速退出全屏
        .background(
            Button("") { isFullscreen = false }
                .keyboardShortcut(.escape, modifiers: [])
                .opacity(0)
        )
    }

    // MARK: - Player Section

    private var playerCoreView: some View {
        ZStack {
            Color.black
            if enhanceMode == .off {
                VideoPlayer(player: player)
                VStack {
                    HStack {
                        Spacer()
                        Button {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                isFullscreen.toggle()
                            }
                        } label: {
                            Image(systemName: isFullscreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(8)
                                .background(.black.opacity(0.55), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .padding(12)
                    }
                    Spacer()
                }
            } else {
                MetalEnhancedPlayerView(videoOutput: videoOutput, mode: enhanceMode)
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            isFullscreen.toggle()
                        }
                    }
                    .onTapGesture(count: 1) {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            showControls.toggle()
                        }
                    }
                if showControls {
                    enhancedOverlayControls
                }
            }
        }
    }

    private var playerSection: some View {
        playerCoreView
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
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        isFullscreen.toggle()
                    }
                } label: {
                    Image(systemName: isFullscreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(6)
                }
                .buttonStyle(.plain)
                .help(isFullscreen ? "退出全屏 (Esc)" : "全屏播放")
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

                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        isFullscreen = true
                    }
                } label: {
                    Label("全屏", systemImage: "arrow.up.left.and.arrow.down.right")
                        .font(.subheadline)
                }
                .buttonStyle(.bordered)

                Toggle(isOn: $autoFailoverOn) {
                    Text("自动切源")
                        .font(.subheadline)
                }
                .toggleStyle(.switch)
                .fixedSize()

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
                        let lat = sourceLatencies[src.id]
                        let isDead = lat == -1 || failedSourceIds.contains(src.id)
                        Button {
                            guard !selected else { return }
                            let pos = currentTime
                            failedSourceIds.remove(src.id)
                            currentItem = src
                            let safeIdx = min(currentEpisodeIndex, max(0, src.episodes.count - 1))
                            currentEpisodeIndex = safeIdx
                            loadEpisode(at: safeIdx, seekTo: pos)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(src.sourceName)
                                    .font(.subheadline.weight(.semibold))
                                HStack(spacing: 4) {
                                    Text("\(src.episodes.count) 集")
                                    if isDead {
                                        Text("· 失效")
                                            .foregroundStyle(selected ? Color.white : Color.red)
                                    } else if let ms = lat, ms > 0 {
                                        Text(String(format: "· %.1fs", Double(ms) / 1000.0))
                                            .foregroundStyle(selected ? Color.white : Color.green)
                                    }
                                }
                                .font(.caption2)
                                .opacity(0.85)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(selected ? Color.green : (isDead ? Color.red.opacity(0.12) : Color.secondary.opacity(0.15)))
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
                        failedSourceIds.removeAll()
                        sourceLatencies.removeAll()
                        currentEpisodeIndex = idx
                        loadEpisode(at: idx, seekTo: 0)
                        probeAlternativeSources(forEpisode: idx)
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

        duration = 0
        lastObservedTime = -1
        loadStartedAt = Date()
        lastProgressAt = Date()
        userWantsPlay = true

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
        let epIdx = currentEpisodeIndex
        Task {
            let found = await SourceService.shared.search(query: title, sources: enabled)
            let filtered = found.filter { $0.title.contains(title) || title.contains($0.title) }
            await MainActor.run {
                alternativeSources = filtered
                loadingSources = false
                probeAlternativeSources(forEpisode: epIdx)
            }
        }
    }

    private func probeAlternativeSources(forEpisode epIdx: Int) {
        let candidates = ([currentItem] + alternativeSources.filter { $0.id != currentItem.id })
            .filter { epIdx < $0.episodes.count }
        guard !candidates.isEmpty else { return }

        Task {
            await withTaskGroup(of: (String, Bool, Int).self) { group in
                for src in candidates {
                    let u = src.episodes[epIdx].url
                    let sid = src.id
                    group.addTask {
                        let (ok, ms) = await AdBlockProxy.shared.quickProbe(urlString: u)
                        return (sid, ok, ms)
                    }
                }
                for await (sid, ok, ms) in group {
                    await MainActor.run {
                        sourceLatencies[sid] = ok ? ms : -1
                        if !ok {
                            failedSourceIds.insert(sid)
                        }
                        // 如果当前正在播放的源刚被探测出 404/403 不可用，立刻自动切源（< 2 秒）
                        if !ok && sid == currentItem.id && autoFailoverOn && !isFailingOver && duration == 0 {
                            triggerAutoFailover(reason: "线路无响应/403/404")
                        }
                    }
                }
            }
        }
    }

    private func triggerAutoFailover(reason: String) {
        guard autoFailoverOn, !isFailingOver else { return }
        isFailingOver = true
        let brokenName = currentItem.sourceName
        let brokenId = currentItem.id
        let epIdx = currentEpisodeIndex
        let resumePos = currentTime
        failedSourceIds.insert(brokenId)
        sourceLatencies[brokenId] = -1
        statusMessage = "\(brokenName) \(reason)，正在自动切换最快可用线路..."

        let allCandidates = alternativeSources.filter {
            $0.id != brokenId && !failedSourceIds.contains($0.id) && epIdx < $0.episodes.count
        }

        Task {
            // 优先从已测活通过的源里选延迟最低的
            var best: (VideoItem, Int)?
            let knownGood = allCandidates.compactMap { src -> (VideoItem, Int)? in
                if let ms = sourceLatencies[src.id], ms > 0 { return (src, ms) }
                return nil
            }.sorted { $0.1 < $1.1 }

            if let first = knownGood.first {
                best = first
            } else if !allCandidates.isEmpty {
                // 尚未测活完毕：并发竞速，取最快返回 HTTP 200 #EXTM3U 的源
                var probed: [(VideoItem, Int)] = []
                await withTaskGroup(of: (VideoItem, Bool, Int).self) { group in
                    for src in allCandidates {
                        let u = src.episodes[epIdx].url
                        group.addTask {
                            let (ok, ms) = await AdBlockProxy.shared.quickProbe(urlString: u)
                            return (src, ok, ms)
                        }
                    }
                    for await (src, ok, ms) in group {
                        await MainActor.run {
                            sourceLatencies[src.id] = ok ? ms : -1
                            if !ok { failedSourceIds.insert(src.id) }
                        }
                        if ok {
                            probed.append((src, ms))
                            if best == nil {
                                best = (src, ms)
                            }
                        }
                    }
                }
                if let fastest = probed.min(by: { $0.1 < $1.1 }) {
                    best = fastest
                }
            }

            await MainActor.run {
                isFailingOver = false
                if let (winner, ms) = best {
                    currentItem = winner
                    loadEpisode(at: epIdx, seekTo: resumePos)
                    let secStr = String(format: "%.1fs", Double(ms) / 1000.0)
                    statusMessage = "\(brokenName) 不可用，已自动切换至 \(winner.sourceName) (\(secStr))"
                } else {
                    statusMessage = "\(brokenName) \(reason)，当前暂无其他可用线路（请检查代理或手动换源）"
                }
            }
        }
    }

    private func togglePlayPause() {
        if isPlaying {
            userWantsPlay = false
            player.pause()
            isPlaying = false
        } else {
            userWantsPlay = true
            lastProgressAt = Date()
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
            let now = Date()
            let cur = time.seconds.isFinite ? time.seconds : 0
            if !isSeeking {
                currentTime = cur
            }
            if let dur = player.currentItem?.duration.seconds, dur.isFinite, dur > 0 {
                duration = dur
            }
            isPlaying = player.rate > 0

            if abs(cur - lastObservedTime) > 0.15 {
                lastObservedTime = cur
                lastProgressAt = now
            }

            // 1. 立即捕获 404 / 403 / 502 等错误并自动切源
            if let err = player.currentItem?.error {
                if autoFailoverOn && !isFailingOver && !alternativeSources.isEmpty {
                    triggerAutoFailover(reason: "播放出错")
                } else {
                    statusMessage = "播放出错: \(err.localizedDescription)（可尝试切换上方播放源）"
                }
                return
            }

            // 2. 起播超过 4 秒仍无时长/黑屏 -> 自动切源
            if autoFailoverOn && !isFailingOver && userWantsPlay && !alternativeSources.isEmpty {
                if duration == 0 && now.timeIntervalSince(loadStartedAt) >= 4.0 {
                    triggerAutoFailover(reason: "起播超时")
                } else if duration > 0 && !isSeeking && now.timeIntervalSince(lastProgressAt) >= 7.0 {
                    // 3. 播放中途卡顿超过 7 秒无进度 -> 自动切源并无缝续播
                    triggerAutoFailover(reason: "缓冲卡顿")
                }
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
