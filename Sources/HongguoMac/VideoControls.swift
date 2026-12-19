import AVKit
import SwiftUI
import Openhongguo

enum PictureMode: String {
    case fit, stretch
}

struct PlaybackLoading<Content: View>: View {
    let automatic: Bool
    @ViewBuilder let content: () -> Content
    @ViewState private var delayed = false

    var body: some View {
        ZStack {
            if !automatic { content() }
            else if delayed { ProgressView().controlSize(.small) }
        }
        .task {
            guard automatic else { return }
            do { try await Task.sleep(for: .seconds(1)) }
            catch { return }
            delayed = true
        }
    }
}

struct VideoControls: View {
    struct Online {
        let seriesID: String
        let preloadStatus: String
        let definition: String
        let resolutions: [Int]
        let episodes: [Episode]
        let current: Episode?
        let progress: ProgressRecord?
        let select: (Episode) -> Void
        let resume: () -> OnlinePlaybackCheckpoint.Resume?
        @Binding var quality: Int

        var currentQuality: Int {
            Int(definition.prefix(while: \.isNumber)) ?? (quality > 0 ? quality : resolutions.first ?? 0)
        }
    }

    let player: AVPlayer
    let attempt: UUID
    let automatic: Bool
    let online: Online?
    let previous: (() -> Void)?
    let next: (() -> Void)?
    @Binding var ended: Bool
    @Binding var mode: PictureMode
    @Binding var playbackRate: Double
    @Binding var volume: Double
    @Binding var muted: Bool
    var resumePosition: (() -> Double?)? = nil
    @Environment(WindowState.self) private var window
    @ViewState private var seconds: Double = 0
    @ViewState private var duration: Double = 0
    @ViewState private var playing = false
    @ViewState private var buffered: [Range<Double>] = []
    private var ahead: Int {
        let end = buffered.first(where: { $0.contains(seconds) })?.upperBound ?? seconds
        return Int(max(0, end - seconds))
    }
    @ViewState private var lastMotion = Date.distantPast
    @ViewState private var initialPointer = NSEvent.mouseLocation
    @ViewState private var hoveringVideo = false
    @ViewState private var cursorHidden = false
    @ViewState private var hoveringControls = false
    @ViewState private var visible = false
    @ViewState private var compact = false
    @ViewState private var activePanel: PlayerPanel?
    @FocusState private var focusedTrigger: PlayerPanel?
    @FocusState private var panelFocused: Bool
    @AppStorage("danmakuEnabled") private var danmakuEnabled = true
    @ViewState private var feedback: String?
    @ViewState private var feedbackUntil = Date.distantPast

    private var playbackActions: PlaybackActions? {
        guard activePanel == nil else { return nil }
        return PlaybackActions(
            playPause: togglePlayback, skip: skip, adjustVolume: adjustVolume, mute: toggleMute,
            previous: previous, next: next,
            danmaku: online == nil ? nil : { danmakuEnabled.toggle() }, fullscreen: window.toggleFullscreen,
            playbackRate: PlaybackRate.resolve(playbackRate), setPlaybackRate: setPlaybackRate
        )
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.clear.contentShape(Rectangle())
                .onTapGesture(count: 2) {
                    dismissPanelWithoutFocus()
                    window.maximize()
                }
                .onTapGesture {
                    if activePanel != nil { dismissPanelWithoutFocus() }
                    else { togglePlayback() }
                }
            if danmakuEnabled, !ended, let online, let current = online.current, let item = player.currentItem {
                DanmakuOverlay(item: item, seriesID: online.seriesID, episodeID: current.id, attempt: attempt, seconds: seconds)
                    .id(attempt)
            }
            if ended {
                Button(action: togglePlayback) {
                    Label(online == nil ? "重播" : "重播本集", systemImage: "arrow.counterclockwise").font(.headline)
                        .padding(.horizontal, 20).frame(height: 42).background(Color.coral, in: Capsule())
                }.buttonStyle(HoverStyle()).help("从头播放").frame(maxHeight: .infinity)
            }
            VStack(spacing: 6) {
                PlaybackTimeline(position: seconds, duration: duration, buffered: buffered, seek: seek)
                toolbar(compact: compact)
                    .onGeometryChange(for: Bool.self) { $0.size.width < 685 } action: { compact = $0 }
            }
            .padding(.horizontal, 18).padding(.bottom, 14).padding(.top, 26)
            .background(LinearGradient(colors: [.clear, .black.opacity(0.85)], startPoint: .top, endPoint: .bottom))
            .onHover { hoveringControls = $0 }
            .opacity(visible ? 1 : 0).allowsHitTesting(visible)
        }
        .overlayPreferenceValue(PlayerPanelAnchorKey.self) { anchors in
            GeometryReader { proxy in
                if let activePanel, let anchor = anchors[activePanel] {
                    let frame = proxy[anchor]
                    let trailing = min(max(0, proxy.size.width - frame.maxX),
                                       max(0, proxy.size.width - activePanel.width))
                    playerPanel(activePanel)
                        .fixedSize()
                        .focusable()
                        .focused($panelFocused)
                        .focusSection()
                        .accessibilityLabel("播放器面板")
                        .padding(.trailing, trailing)
                        .padding(.bottom, proxy.size.height - frame.minY + 8)
                        .frame(width: proxy.size.width, height: proxy.size.height, alignment: .bottomTrailing)
                }
            }
            .allowsHitTesting(activePanel != nil)
        }
        .overlay(alignment: .bottom) {
            if let feedback {
                Text(feedback).font(.system(size: 14, weight: .semibold).monospacedDigit())
                    .padding(.horizontal, 16).padding(.vertical, 9)
                    .background(.black.opacity(0.82), in: Capsule()).padding(.bottom, 84)
                    .allowsHitTesting(false)
            }
        }
        .focusedSceneValue(\.playback, playbackActions)
        .background {
            SeekKeys(skip: skip, canSeek: activePanel == nil, dismissPanel: dismissPanel)
        }
        .environment(\.colorScheme, .dark)
        .onChange(of: activePanel) { _, panel in
            panelFocused = panel != nil
        }
        .onChange(of: danmakuEnabled) {
            guard online != nil else { return }
            showFeedback(danmakuEnabled ? "弹幕已开启" : "弹幕已关闭")
            Diagnostics.record("danmaku.toggle", attempt: attempt, ["enabled": String(danmakuEnabled)])
        }
        .onContinuousHover { phase in
            switch phase {
            case .active:
                hoveringVideo = true
                if automatic && lastMotion == .distantPast && NSEvent.mouseLocation == initialPointer { return }
                setCursorHidden(false)
                lastMotion = Date()
                visible = true
            case .ended:
                hoveringVideo = false
                setCursorHidden(false)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { notification in
            if notification.object as? NSWindow === window.window { setCursorHidden(false) }
        }
        .onDisappear {
            hoveringVideo = false
            setCursorHidden(false)
        }
        .onAppear {
            if !automatic { lastMotion = Date() }
            player.volume = Float(volume)
            player.isMuted = muted
            player.applyPlaybackRate(PlaybackRate.resolve(playbackRate))
            update()
        }
        .onChange(of: playbackRate) {
            player.applyPlaybackRate(PlaybackRate.resolve(playbackRate))
        }
        .onChange(of: volume) {
            player.volume = Float(volume)
        }
        .onChange(of: muted) {
            player.isMuted = muted
        }
        .onReceive(Timer.publish(every: 0.4, on: .main, in: .common).autoconnect()) { _ in update() }
    }

    private func toolbar(compact: Bool) -> some View {
        HStack(spacing: compact ? 4 : 11) {
            button("backward.end.fill", online == nil ? "上一个视频" : "上一集", key: "⌘←") {
                activePanel = nil
                previous?()
            }.disabled(previous == nil)
            button(playing ? "pause.fill" : "play.fill", playing ? "暂停" : "播放", key: "空格", action: togglePlayback)
            button("forward.end.fill", online == nil ? "下一个视频" : "下一集", key: "⌘→") {
                activePanel = nil
                next?()
            }.disabled(next == nil)
            Text("\(time(seconds)) / \(time(duration))").font(.caption.monospacedDigit())
            if let online {
                Text(compact ? "缓冲 \(ahead)s" : "已缓冲 \(ahead) 秒").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    .help("从当前位置起连续可播放的时长")
                if !online.preloadStatus.isEmpty {
                    Image(systemName: online.preloadStatus == "下一集已缓存" ? "checkmark.circle.fill" : "arrow.down.circle")
                        .font(.caption).foregroundStyle(.secondary).help(online.preloadStatus).accessibilityLabel(online.preloadStatus)
                }
            }
            Spacer(minLength: 0)
            if online != nil {
                HStack(spacing: 3) {
                    Button { danmakuEnabled.toggle() } label: {
                        Text(compact ? "弹" : "弹幕").font(.system(size: 13, weight: .bold)).fixedSize()
                            .strikethrough(!danmakuEnabled)
                            .foregroundStyle(danmakuEnabled ? Color(red: 1, green: 0.56, blue: 0.58) : .white.opacity(0.8))
                            .padding(.leading, 7).frame(height: 26).contentShape(Rectangle())
                    }.buttonStyle(HoverStyle()).help(danmakuEnabled ? "关闭弹幕（D）" : "开启弹幕（D）")
                        .accessibilityLabel(danmakuEnabled ? "关闭弹幕" : "开启弹幕")
                    Button { togglePanel(.danmaku) } label: {
                        Image(systemName: "chevron.up").font(.system(size: 10, weight: .bold))
                            .foregroundStyle(activePanel == .danmaku ? Color.coral : .white.opacity(0.85))
                            .rotationEffect(.degrees(activePanel == .danmaku ? 180 : 0))
                            .frame(width: 19, height: 26).contentShape(Rectangle())
                    }.buttonStyle(HoverStyle()).help("弹幕设置").accessibilityLabel("弹幕设置")
                        .playerPanelAnchor(.danmaku)
                        .focused($focusedTrigger, equals: .danmaku)
                }.background(.white.opacity(0.13), in: Capsule())
            }
            button(muted || volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill", muted ? "取消静音" : "静音", key: "M", action: toggleMute)
            if !compact {
                AppSlider(label: "音量", value: Binding(get: { volume }, set: setVolume), in: 0...1)
                    .frame(width: 54).help("调整音量（↑ / ↓）")
            }
            rateButton
            if let online {
                Button { togglePanel(.episodes) } label: {
                    Label("选集", systemImage: "square.grid.2x2").font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(activePanel == .episodes ? Color.coral : .white)
                        .fixedSize().frame(height: 26).contentShape(Rectangle())
                }.buttonStyle(HoverStyle()).help("打开选集列表")
                    .playerPanelAnchor(.episodes)
                    .focused($focusedTrigger, equals: .episodes)
                Button(online.definition) { togglePanel(.quality) }
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(activePanel == .quality ? Color.coral : .white)
                    .padding(.horizontal, 9).padding(.vertical, 5)
                    .background(.white.opacity(0.15), in: Capsule()).fixedSize().help("切换清晰度并记住偏好")
                    .playerPanelAnchor(.quality)
                    .focused($focusedTrigger, equals: .quality)
            }
            button(mode == .fit ? "arrow.left.and.right" : "aspectratio", mode == .fit ? "拉伸至窗口大小" : "恢复原始比例") {
                mode = mode == .fit ? .stretch : .fit
            }
            if !window.fullscreen {
                button(window.maximized ? "macwindow" : "rectangle.expand.vertical", window.maximized ? "还原窗口" : "最大化窗口") {
                    window.maximize()
                }
            }
            button(window.fullscreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                   window.fullscreen ? "退出全屏" : "进入全屏", key: "F") { window.toggleFullscreen() }
        }
    }

    private var rateButton: some View {
        Button { togglePanel(.speed) } label: {
            Text(PlaybackRate.resolve(playbackRate).label)
                .font(.system(size: 12, weight: .bold).monospacedDigit())
                .foregroundStyle(activePanel == .speed ? Color.coral : .white)
                .padding(.horizontal, 8).frame(height: 26)
                .background(.white.opacity(0.13), in: Capsule())
                .contentShape(Rectangle())
        }
        .buttonStyle(HoverStyle())
        .help("播放速度")
        .accessibilityLabel("播放速度 \(PlaybackRate.resolve(playbackRate).label)")
        .playerPanelAnchor(.speed)
        .focused($focusedTrigger, equals: .speed)
    }

    @ViewBuilder private func playerPanel(_ panel: PlayerPanel) -> some View {
        switch panel {
        case .speed:
            PlayerOptionPanel(
                options: PlaybackRate.allCases,
                selection: PlaybackRate.resolve(playbackRate),
                title: { $0.label },
                help: { "以 \($0.label) 速度播放" },
                select: setPlaybackRate
            )
        case .quality:
            if let online {
                PlayerOptionPanel(
                    options: online.resolutions,
                    selection: online.currentQuality,
                    title: { "\(String($0))p" },
                    help: { "切换到 \(String($0))p" }
                ) { value in
                    closePanel(returnFocusTo: .quality)
                    online.quality = value
                }
            }
        case .episodes:
            if let online {
                EpisodePanel(episodes: online.episodes, current: online.current,
                             progress: online.progress, close: { closePanel(returnFocusTo: .episodes) }) { episode in
                    closePanel(returnFocusTo: .episodes)
                    online.select(episode)
                }
            }
        case .danmaku:
            if online != nil {
                DanmakuSettings(close: { closePanel(returnFocusTo: .danmaku) })
            }
        }
    }

    private func togglePanel(_ panel: PlayerPanel) {
        lastMotion = Date()
        if activePanel == panel {
            closePanel(returnFocusTo: panel)
        } else {
            activePanel = panel
            focusedTrigger = nil
        }
        visible = true
    }

    private func closePanel(returnFocusTo trigger: PlayerPanel? = nil) {
        let target = trigger ?? activePanel
        activePanel = nil
        panelFocused = false
        if let target { focusedTrigger = target }
    }

    private func dismissPanelWithoutFocus() {
        activePanel = nil
        panelFocused = false
        focusedTrigger = nil
    }

    private func dismissPanel() -> Bool {
        guard activePanel != nil else { return false }
        closePanel()
        lastMotion = Date()
        visible = true
        return true
    }

    private func setCursorHidden(_ hidden: Bool) {
        guard hidden != cursorHidden else { return }
        NSCursor.setHiddenUntilMouseMoves(hidden)
        cursorHidden = hidden
    }

    private func update() {
        if feedback != nil, Date() >= feedbackUntil { feedback = nil }
        playing = player.timeControlStatus != .paused
        visible = activePanel != nil || !playing || hoveringControls || Date().timeIntervalSince(lastMotion) < 2.5
        setCursorHidden(hoveringVideo && !visible && !ended && player.timeControlStatus == .playing && window.window?.isKeyWindow == true)
        guard let item = player.currentItem, item.duration.seconds.isFinite else { return }
        duration = max(0, item.duration.seconds)
        if (item.asset as? AVURLAsset)?.url.isFileURL == true {
            buffered = [0..<duration]
        } else {
            buffered = item.loadedTimeRanges.compactMap { value in
                let range = value.timeRangeValue
                let start = max(range.start.seconds, 0)
                let end = min(range.end.seconds, duration)
                return start < end ? start..<end : nil
            }
        }
        let position = player.currentTime().seconds
        if position.isFinite { seconds = max(0, min(position, duration)) }
    }

    private func time(_ value: Double) -> String {
        String(format: "%02d:%02d", Int(value) / 60, Int(value) % 60)
    }

    private func showFeedback(_ text: String) {
        lastMotion = Date()
        visible = true
        feedbackUntil = lastMotion.addingTimeInterval(0.9)
        feedback = text
    }

    private func seek(to target: Double) {
        Diagnostics.record("player.seek", attempt: attempt, ["from": String(seconds), "to": String(target)])
        ended = false
        seconds = target
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func skip(_ delta: Double) {
        guard duration > 0 else { return }
        let position = player.currentTime().seconds
        let target = min(duration, max(0, (position.isFinite ? position : seconds) + delta))
        seek(to: target)
        let direction = delta < 0 ? "快退" : "快进"
        showFeedback("\(direction) \(Int(abs(delta))) 秒  ·  \(time(target)) / \(time(duration))")
    }

    private func setVolume(_ value: Double) {
        volume = min(1, max(0, value))
        player.volume = Float(volume)
        player.isMuted = false
        muted = false
    }

    private func setPlaybackRate(_ rate: PlaybackRate) {
        if activePanel != nil { closePanel(returnFocusTo: .speed) }
        playbackRate = rate.rawValue
        player.applyPlaybackRate(rate)
        showFeedback("播放速度 \(rate.label)")
        Diagnostics.record("player.rate", attempt: attempt, ["rate": String(rate.rawValue)])
    }

    private func adjustVolume(_ delta: Int) {
        let percent = Int((volume * 100).rounded()) + delta
        setVolume(Double(percent) / 100)
        showFeedback("音量 \(Int((volume * 100).rounded()))%")
    }

    private func toggleMute() {
        muted.toggle()
        player.isMuted = muted
        showFeedback(muted ? "已静音" : "已取消静音")
    }

    private func togglePlayback() {
        lastMotion = Date()
        activePanel = nil
        panelFocused = false
        focusedTrigger = nil
        if player.timeControlStatus == .paused {
            if ended || (duration > 0 && seconds >= duration - 0.1) {
                Diagnostics.record("player.replay", attempt: attempt)
                ended = false
                player.seek(to: .zero)
            } else if let online, let target = online.resume() {
                switch target {
                case .episode(let episode):
                    online.select(episode)
                    return
                case .seek(let position):
                    seek(to: position)
                }
            } else if let target = resumePosition?() {
                seek(to: target)
            }
            player.play()
        } else { player.pause() }
        update()
    }

    private func button(_ icon: String, _ text: String, key: String? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 15, weight: .medium))
                .frame(width: 23, height: 26).contentShape(Rectangle())
        }.buttonStyle(HoverStyle()).help(key.map { "\(text)（\($0)）" } ?? text).accessibilityLabel(text)
    }
}

private struct PlayerPanelAnchorKey: PreferenceKey {
    static var defaultValue: [PlayerPanel: Anchor<CGRect>] { [:] }

    static func reduce(value: inout [PlayerPanel: Anchor<CGRect>], nextValue: () -> [PlayerPanel: Anchor<CGRect>]) {
        for (panel, anchor) in nextValue() {
            value[panel] = anchor
        }
    }
}

private extension View {
    func playerPanelAnchor(_ panel: PlayerPanel) -> some View {
        anchorPreference(key: PlayerPanelAnchorKey.self, value: .bounds) { [panel: $0] }
    }
}
