import AVKit
import SwiftUI
import Openhongguo

enum PictureMode: String {
    case fit, stretch
}

struct VideoControls: View {
    struct Online {
        let seriesID: String
        let preloadStatus: String
        let definition: String
        let resolutions: [Int]
        let episodes: [Episode]
        let current: Episode?
        let select: (Episode) -> Void
        @Binding var quality: Int
    }

    let player: AVPlayer
    let attempt: UUID
    let online: Online?
    let previous: (() -> Void)?
    let next: (() -> Void)?
    @Binding var ended: Bool
    @Binding var mode: PictureMode
    @Binding var playbackRate: Double
    @Environment(WindowState.self) private var window
    @ViewState private var seconds: Double = 0
    @ViewState private var duration: Double = 0
    @ViewState private var volume: Float = 1
    @ViewState private var muted = false
    @ViewState private var playing = false
    @ViewState private var buffered: [Range<Double>] = []
    private var ahead: Int {
        let end = buffered.first(where: { $0.contains(seconds) })?.upperBound ?? seconds
        return Int(max(0, end - seconds))
    }
    @ViewState private var lastMotion = Date()
    @ViewState private var hoveringVideo = false
    @ViewState private var cursorHidden = false
    @ViewState private var hoveringControls = false
    @ViewState private var visible = true
    @ViewState private var showingQuality = false
    @ViewState private var compact = false
    @ViewState private var showingEpisodes = false
    @ViewState private var showingDanmakuSettings = false
    @AppStorage("danmakuEnabled") private var danmakuEnabled = true
    @ViewState private var feedback: String?
    @ViewState private var feedbackUntil = Date.distantPast

    private var playbackActions: PlaybackActions? {
        guard !showingEpisodes, !showingDanmakuSettings else { return nil }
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
                .onTapGesture(count: 2) { window.maximize() }
                .onTapGesture { togglePlayback() }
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
                    .overlay(alignment: .bottomTrailing) { qualityPicker }
            }
            .padding(.horizontal, 18).padding(.bottom, 14).padding(.top, 26)
            .background(LinearGradient(colors: [.clear, .black.opacity(0.85)], startPoint: .top, endPoint: .bottom))
            .onHover { hoveringControls = $0 }
            .opacity(visible ? 1 : 0).allowsHitTesting(visible)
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
            if !showingEpisodes && !showingDanmakuSettings { SeekKeys(skip: skip) }
        }
        .environment(\.colorScheme, .dark)
        .onChange(of: showingEpisodes) { if showingEpisodes { showingQuality = false } }
        .onChange(of: showingDanmakuSettings) { if showingDanmakuSettings { showingQuality = false } }
        .onChange(of: danmakuEnabled) {
            guard online != nil else { return }
            showFeedback(danmakuEnabled ? "弹幕已开启" : "弹幕已关闭")
            Diagnostics.record("danmaku.toggle", attempt: attempt, ["enabled": String(danmakuEnabled)])
        }
        .onContinuousHover { phase in
            setCursorHidden(false)
            switch phase {
            case .active:
                hoveringVideo = true
                lastMotion = Date()
                visible = true
            case .ended:
                hoveringVideo = false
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
            volume = player.volume
            muted = player.isMuted
            player.applyPlaybackRate(PlaybackRate.resolve(playbackRate))
            update()
        }
        .onChange(of: playbackRate) {
            player.applyPlaybackRate(PlaybackRate.resolve(playbackRate))
        }
        .onReceive(Timer.publish(every: 0.4, on: .main, in: .common).autoconnect()) { _ in update() }
    }

    private func toolbar(compact: Bool) -> some View {
        HStack(spacing: compact ? 4 : 11) {
            button("backward.end.fill", online == nil ? "上一个视频" : "上一集", key: "⌘←") { previous?() }.disabled(previous == nil)
            button(playing ? "pause.fill" : "play.fill", playing ? "暂停" : "播放", key: "空格", action: togglePlayback)
            button("forward.end.fill", online == nil ? "下一个视频" : "下一集", key: "⌘→") { next?() }.disabled(next == nil)
            PlaybackRateMenu(rate: PlaybackRate.resolve(playbackRate), select: setPlaybackRate)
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
                    Button { showingDanmakuSettings.toggle() } label: {
                        Image(systemName: "chevron.up").font(.system(size: 10, weight: .bold))
                            .frame(width: 19, height: 26).contentShape(Rectangle())
                    }.buttonStyle(HoverStyle()).help("弹幕设置").accessibilityLabel("弹幕设置")
                        .popover(isPresented: $showingDanmakuSettings, arrowEdge: .top) { DanmakuSettings() }
                }.background(.white.opacity(0.13), in: Capsule())
            }
            button(muted || volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill", muted ? "取消静音" : "静音", key: "M", action: toggleMute)
            if !compact {
                Slider(value: Binding(get: { volume }, set: setVolume), in: 0...1)
                    .controlSize(.mini).frame(width: 54).help("调整音量（↑ / ↓）")
            }
            if let online {
                EpisodeMenu(episodes: online.episodes, current: online.current, select: online.select, presented: $showingEpisodes)
                Button(online.definition) { showingQuality.toggle() }
                    .font(.system(size: 12, weight: .bold)).padding(.horizontal, 9).padding(.vertical, 5)
                    .background(.white.opacity(0.15), in: Capsule()).fixedSize().help("切换清晰度并记住偏好")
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

    @ViewBuilder private var qualityPicker: some View {
        if showingQuality, let online {
            VStack(spacing: 3) {
                ForEach(online.resolutions, id: \.self) { value in
                    Button {
                        showingQuality = false
                        online.quality = value
                    } label: {
                        Text("\(String(value))p").font(.headline)
                            .frame(width: 88, height: 31)
                            .background(value == online.quality ? Color.coral : .clear, in: RoundedRectangle(cornerRadius: 7))
                            .contentShape(Rectangle())
                    }.help("切换到 \(String(value))p")
                }
            }
            .padding(6).background(.black.opacity(0.9), in: RoundedRectangle(cornerRadius: 11))
            .padding(.trailing, window.fullscreen ? 45 : 76).padding(.bottom, 50)
            .fixedSize()
        }
    }

    private func setCursorHidden(_ hidden: Bool) {
        guard hidden != cursorHidden else { return }
        NSCursor.setHiddenUntilMouseMoves(hidden)
        cursorHidden = hidden
    }

    private func update() {
        if feedback != nil, Date() >= feedbackUntil { feedback = nil }
        playing = player.timeControlStatus != .paused
        visible = showingEpisodes || showingQuality || showingDanmakuSettings || !playing || hoveringControls || Date().timeIntervalSince(lastMotion) < 2.5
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

    private func setVolume(_ value: Float) {
        volume = min(1, max(0, value))
        player.volume = volume
        player.isMuted = false
        muted = false
    }

    private func setPlaybackRate(_ rate: PlaybackRate) {
        playbackRate = rate.rawValue
        player.applyPlaybackRate(rate)
        showFeedback("播放速度 \(rate.label)")
        Diagnostics.record("player.rate", attempt: attempt, ["rate": String(rate.rawValue)])
    }

    private func adjustVolume(_ delta: Int) {
        let percent = Int((volume * 100).rounded()) + delta
        setVolume(Float(percent) / 100)
        showFeedback("音量 \(Int((volume * 100).rounded()))%")
    }

    private func toggleMute() {
        player.isMuted.toggle()
        muted = player.isMuted
        showFeedback(muted ? "已静音" : "已取消静音")
    }

    private func togglePlayback() {
        lastMotion = Date()
        if showingQuality { showingQuality = false; return }
        if player.timeControlStatus == .paused {
            if ended || (duration > 0 && seconds >= duration - 0.1) {
                Diagnostics.record("player.replay", attempt: attempt)
                ended = false
                player.seek(to: .zero)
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
