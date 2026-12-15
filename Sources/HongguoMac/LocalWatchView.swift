import AVKit
import SwiftUI

struct LocalWatchView: View {
    let playlist: LocalPlaylist
    let index: Int
    @Environment(WindowState.self) private var window
    @AppStorage("autoplay") private var autoplay = true
    @AppStorage("playbackRate") private var playbackRate = PlaybackRate.normal.rawValue
    @ViewState private var showList = true
    @ViewState private var mode = PictureMode.fit
    @ViewState private var player = AVPlayer()
    @ViewState private var attempt = UUID()
    @ViewState private var ended = false
    @ViewState private var ready = false
    @ViewState private var failed = false

    private var file: URL { playlist.files[index] }
    private var previous: (() -> Void)? {
        guard index > 0 else { return nil }
        return { playlist.current = index - 1 }
    }
    private var next: (() -> Void)? {
        guard index + 1 < playlist.files.count else { return nil }
        return { playlist.current = index + 1 }
    }

    var body: some View {
        VStack(spacing: 0) {
            if !window.fullscreen { header }
            HStack(spacing: 16) {
                video
                    .environment(\.colorScheme, .dark)
                    .clipShape(RoundedRectangle(cornerRadius: window.fullscreen ? 0 : 16))
                if showList && !window.fullscreen && (playlist.files.count > 1 || playlist.hasMore) {
                    VStack(spacing: 14) {
                        HStack {
                            Text("播放列表").font(.title3.bold())
                            Spacer()
                            HStack(spacing: 8) {
                                Text("自动连播").font(.caption).foregroundStyle(.secondary)
                                AppSwitch(isOn: $autoplay, label: "自动连播")
                            }
                        }
                        LocalVideoList(playlist: playlist)
                    }
                    .padding(16).frame(width: 300)
                    .background(.primary.opacity(0.036), in: RoundedRectangle(cornerRadius: 18))
                }
            }.padding([.horizontal, .bottom], window.fullscreen ? 0 : 24)
        }
        .ignoresSafeArea()
        .onChange(of: index, initial: true) {
            if next == nil { playlist.loadMore() }
            play()
        }
        .onChange(of: playlist.files.count) {
            if ended && autoplay { next?() }
        }
        .onChange(of: playbackRate) {
            player.applyPlaybackRate(PlaybackRate.resolve(playbackRate))
        }
        .onDisappear { stop() }
    }

    private var header: some View {
        HStack(spacing: 14) {
            Button { playlist.current = nil } label: {
                Image(systemName: "arrow.left").font(.system(size: 16, weight: .semibold))
                    .frame(width: 36, height: 36).background(.primary.opacity(0.065), in: Circle())
            }.buttonStyle(HoverStyle()).help("返回本地播放（Esc）").accessibilityLabel("返回")
            Text(file.lastPathComponent).font(.system(size: 17, weight: .bold)).lineLimit(1).truncationMode(.middle)
            Spacer()
            if playlist.files.count > 1 || playlist.hasMore {
                Button { showList.toggle() } label: {
                    Label(showList ? "收起列表" : "展开列表", systemImage: "sidebar.right")
                        .padding(.horizontal, 12).frame(height: 34).background(.primary.opacity(0.06), in: Capsule())
                }.fixedSize()
            }
        }
        .padding(.horizontal, 24).padding(.top, 22).frame(height: 82).background(WindowDragSurface())
    }

    private var video: some View {
        ZStack {
            Color.black
            NativeVideo(player: player, mode: mode).allowsHitTesting(false)
            if failed {
                VStack(spacing: 14) {
                    Text("无法播放这个视频").font(.title2.bold())
                    Text("请检查文件是否可访问，以及系统是否支持该视频编码。").foregroundStyle(.secondary)
                    HStack {
                        Button("重试", action: play)
                        if let next { Button("下一个视频", action: next) }
                    }.buttonStyle(.appSecondary)
                }
            } else if ready {
                VideoControls(player: player, attempt: attempt, online: nil, previous: previous,
                              next: next, ended: $ended, mode: $mode, playbackRate: $playbackRate).id(attempt)
            } else {
                ProgressView("正在打开视频")
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if window.fullscreen && !ready {
                Button { window.toggleFullscreen() } label: { Image(systemName: "arrow.down.right.and.arrow.up.left") }
                    .foregroundStyle(.white).help("退出全屏").padding(22)
            }
        }
        .onReceive(player.publisher(for: \.currentItem?.status).receive(on: RunLoop.main)) { _ in
            guard let item = player.currentItem else { return }
            if item.status == .failed { fail() }
            if item.status == .readyToPlay && !ready {
                ready = true
                player.applyPlaybackRate(PlaybackRate.resolve(playbackRate))
                player.play()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVPlayerItem.didPlayToEndTimeNotification)) { notification in
            guard let item = notification.object as? AVPlayerItem, item === player.currentItem else { return }
            ended = true
            if autoplay { next?() }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVPlayerItem.failedToPlayToEndTimeNotification)) { notification in
            guard let item = notification.object as? AVPlayerItem, item === player.currentItem else { return }
            fail()
        }
    }

    private func play() {
        stop()
        failed = false
        ended = false
        attempt = UUID()
        if player.status == .failed { player = AVPlayer() }
        player.replaceCurrentItem(with: AVPlayerItem(url: file))
    }

    private func fail() {
        stop()
        failed = true
    }

    private func stop() {
        ready = false
        player.pause()
        player.currentItem?.cancelPendingSeeks()
        player.replaceCurrentItem(with: nil)
    }
}
