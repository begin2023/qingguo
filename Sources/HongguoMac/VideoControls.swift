import AVKit
import SwiftUI
import Openhongguo

enum PictureMode: String {
    case fit, stretch
}

struct VideoControls: View {
    let player: AVPlayer
    let seriesID: String
    let definition: String
    let resolutions: [Int]
    let attempt: UUID
    let episodes: [Episode]
    let current: Episode?
    let previous: Episode?
    let next: Episode?
    let select: (Episode) -> Void
    @Binding var ended: Bool
    @Binding var quality: Int
    @Binding var mode: PictureMode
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
    @ViewState private var hoveringControls = false
    @ViewState private var visible = true
    @ViewState private var showingQuality = false
    @ViewState private var compact = false
    @ViewState private var showingEpisodes = false
    @ViewState private var showingDanmakuSettings = false
    @AppStorage("danmakuEnabled") private var danmakuEnabled = true

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.clear.contentShape(Rectangle())
                .onTapGesture(count: 2) { window.maximize() }
                .onTapGesture { togglePlayback() }
            if danmakuEnabled, !ended, let current, let item = player.currentItem {
                DanmakuOverlay(item: item, seriesID: seriesID, episodeID: current.id, attempt: attempt, seconds: seconds)
                    .id(attempt)
            }
            if ended {
                Button(action: togglePlayback) {
                    Label("重播本集", systemImage: "arrow.counterclockwise").font(.headline)
                        .padding(.horizontal, 20).frame(height: 42).background(Color.coral, in: Capsule())
                }.buttonStyle(HoverStyle()).help("从头播放本集").frame(maxHeight: .infinity)
            }
            VStack(spacing: 6) {
                PlaybackTimeline(position: seconds, duration: duration, buffered: buffered) { target in
                    Diagnostics.record("player.seek", attempt: attempt, ["from": String(seconds), "to": String(target)])
                    ended = false
                    seconds = target
                    player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
                }
                toolbar(compact: compact)
                    .onGeometryChange(for: Bool.self) { $0.size.width < 685 } action: { compact = $0 }
                    .overlay(alignment: .bottomTrailing) { qualityPicker }
            }
            .padding(.horizontal, 18).padding(.bottom, 14).padding(.top, 26)
            .background(LinearGradient(colors: [.clear, .black.opacity(0.85)], startPoint: .top, endPoint: .bottom))
            .onHover { hoveringControls = $0 }
            .opacity(visible ? 1 : 0).allowsHitTesting(visible)
        }
        .environment(\.colorScheme, .dark)
        .onChange(of: showingEpisodes) { if showingEpisodes { showingQuality = false } }
        .onChange(of: showingDanmakuSettings) { if showingDanmakuSettings { showingQuality = false } }
        .onChange(of: danmakuEnabled) {
            Diagnostics.record("danmaku.toggle", attempt: attempt, ["enabled": String(danmakuEnabled)])
        }
        .onContinuousHover { phase in
            if case .active = phase { lastMotion = Date(); visible = true }
        }
        .onAppear {
            volume = player.volume
            muted = player.isMuted
            update()
        }
        .onReceive(Timer.publish(every: 0.4, on: .main, in: .common).autoconnect()) { _ in update() }
    }

    private func toolbar(compact: Bool) -> some View {
        HStack(spacing: compact ? 4 : 11) {
            button("backward.end.fill", "上一集") { if let previous { select(previous) } }.disabled(previous == nil)
            button(playing ? "pause.fill" : "play.fill", playing ? "暂停" : "播放", action: togglePlayback)
                .keyboardShortcut(.space, modifiers: [])
            button("forward.end.fill", "下一集") { if let next { select(next) } }.disabled(next == nil)
            Text("\(time(seconds)) / \(time(duration))").font(.caption.monospacedDigit())
            Text(compact ? "缓冲 \(ahead)s" : "已缓冲 \(ahead) 秒").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                .help("从当前位置起连续可播放的时长")
            Spacer(minLength: 0)
            HStack(spacing: 3) {
                Button { danmakuEnabled.toggle() } label: {
                    Text(compact ? "弹" : "弹幕").font(.system(size: 13, weight: .bold)).fixedSize()
                        .strikethrough(!danmakuEnabled)
                        .foregroundStyle(danmakuEnabled ? Color(red: 1, green: 0.56, blue: 0.58) : .white.opacity(0.8))
                        .padding(.leading, 7).frame(height: 26).contentShape(Rectangle())
                }.buttonStyle(HoverStyle()).help(danmakuEnabled ? "关闭弹幕" : "开启弹幕")
                    .accessibilityLabel(danmakuEnabled ? "关闭弹幕" : "开启弹幕")
                Button { showingDanmakuSettings.toggle() } label: {
                    Image(systemName: "chevron.up").font(.system(size: 10, weight: .bold))
                        .frame(width: 19, height: 26).contentShape(Rectangle())
                }.buttonStyle(HoverStyle()).help("弹幕设置").accessibilityLabel("弹幕设置")
                    .popover(isPresented: $showingDanmakuSettings, arrowEdge: .top) { DanmakuSettings() }
            }.background(.white.opacity(0.13), in: Capsule())
            button(muted || volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill", muted ? "取消静音" : "静音") {
                player.isMuted.toggle()
                muted = player.isMuted
            }
            if !compact {
                Slider(value: $volume, in: 0...1).controlSize(.mini).frame(width: 54).help("调整音量")
                .onChange(of: volume) {
                    player.volume = volume
                    player.isMuted = false
                    muted = false
                }
            }
            EpisodeMenu(episodes: episodes, current: current, select: select, presented: $showingEpisodes)
            Button(definition) { showingQuality.toggle() }
                .font(.system(size: 12, weight: .bold)).padding(.horizontal, 9).padding(.vertical, 5).background(.white.opacity(0.15), in: Capsule()).fixedSize().help("切换清晰度并记住偏好")
            button(mode == .fit ? "arrow.left.and.right" : "aspectratio", mode == .fit ? "拉伸至窗口大小" : "恢复原始比例") {
                mode = mode == .fit ? .stretch : .fit
            }
            if !window.fullscreen {
                button(window.maximized ? "macwindow" : "rectangle.expand.vertical", window.maximized ? "还原窗口" : "最大化窗口") {
                    window.maximize()
                }
            }
            button(window.fullscreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                   window.fullscreen ? "退出全屏" : "进入全屏") { window.toggleFullscreen() }
        }
    }

    @ViewBuilder private var qualityPicker: some View {
        if showingQuality {
            VStack(spacing: 3) {
                ForEach(resolutions, id: \.self) { value in
                    Button {
                        showingQuality = false
                        quality = value
                    } label: {
                        Text("\(String(value))p").font(.headline)
                            .frame(width: 88, height: 31)
                            .background(value == quality ? Color.coral : .clear, in: RoundedRectangle(cornerRadius: 7))
                            .contentShape(Rectangle())
                    }.help("切换到 \(String(value))p")
                }
            }
            .padding(6).background(.black.opacity(0.9), in: RoundedRectangle(cornerRadius: 11))
            .padding(.trailing, window.fullscreen ? 45 : 76).padding(.bottom, 50)
            .fixedSize()
        }
    }

    private func update() {
        playing = player.timeControlStatus != .paused
        visible = showingEpisodes || showingQuality || showingDanmakuSettings || !playing || hoveringControls || Date().timeIntervalSince(lastMotion) < 2.5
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

    private func togglePlayback() {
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

    private func button(_ icon: String, _ text: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 15, weight: .medium))
                .frame(width: 23, height: 26).contentShape(Rectangle())
        }.buttonStyle(HoverStyle()).help(text).accessibilityLabel(text)
    }
}
