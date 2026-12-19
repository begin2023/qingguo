import AVKit
import SwiftUI

@MainActor
struct LocalPlaybackCheckpoint {
    private var lastPosition: Double?

    mutating func record(_ playlist: LocalPlaylist, file: URL, seconds: Double, duration: Double,
                         completed: Bool = false) {
        guard seconds.isFinite else { return }
        let position = max(0, seconds)
        if let lastPosition, abs(lastPosition - position) < 0.01, !completed { return }
        lastPosition = position
        playlist.record(file, seconds: position, duration: duration.isFinite ? duration : 0, completed: completed)
    }

    func resumePosition(_ playlist: LocalPlaylist, file: URL, seconds: Double, duration: Double) -> Double? {
        guard let lastPosition, abs(lastPosition - seconds) < 0.01,
              let latest = playlist.resumePosition(for: file, duration: duration),
              abs(latest - lastPosition) >= 0.01 else { return nil }
        return latest
    }
}

struct LocalWatchView: View {
    let playlist: LocalPlaylist
    let index: Int
    var queue: [LocalVideo]? = nil
    @Environment(WindowState.self) private var window
    @AppStorage("autoplay") private var autoplay = true
    @AppStorage("playbackRate") private var playbackRate = PlaybackRate.normal.rawValue
    @AppStorage("volume") private var volume = 1.0
    @AppStorage("muted") private var muted = false
    @ViewState private var showList = true
    @ViewState private var mode = PictureMode.fit
    @ViewState private var player = AVPlayer()
    @ViewState private var attempt = UUID()
    @ViewState private var automaticFile: URL?
    @ViewState private var ended = false
    @ViewState private var ready = false
    @ViewState private var preparing = false
    @ViewState private var failed = false
    @ViewState private var loadedFile: URL?
    @ViewState private var checkpoint = LocalPlaybackCheckpoint()
    @ViewState private var loading: Task<Void, Never>?
    @ViewState private var temporaryFile: URL?
    @ViewState private var outOfSpace = false
    @ViewState private var sidebarQuery = ""
    @FocusState private var retryFocused: Bool
    @FocusState private var sidebarSearching: Bool

    private var file: URL { playlist.files[index].url }
    private var automatic: Bool { automaticFile == file }
    private var queueFiles: [LocalVideo] { queue ?? playlist.files }
    private var sidebarFiles: [LocalVideo] {
        let terms = sidebarQuery.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !terms.isEmpty else { return queueFiles }
        return queueFiles.filter { video in
            let searchable = "\(video.url.lastPathComponent) \(playlist.relativePath(for: video))"
            return terms.allSatisfy { searchable.localizedCaseInsensitiveContains($0) }
        }
    }
    private var activeQueue: [LocalVideo] {
        guard !sidebarQuery.isEmpty else { return queueFiles }
        let activeID = playlist.files[index].id
        return sidebarFiles.contains { $0.id == activeID } ? sidebarFiles : []
    }
    private var queueIndex: Int? {
        let activeID = playlist.files[index].id
        return activeQueue.firstIndex { $0.id == activeID }
    }
    private var previous: (() -> Void)? {
        guard let current = queueIndex, current > 0 else { return nil }
        let target = activeQueue[current - 1]
        return { play(target) }
    }
    private var nextVideo: LocalVideo? {
        guard let current = queueIndex, current + 1 < activeQueue.count else { return nil }
        return activeQueue[current + 1]
    }
    private var next: (() -> Void)? {
        guard let target = nextVideo else { return nil }
        return { play(target) }
    }

    var body: some View {
        let visibleSidebarFiles = sidebarFiles
        VStack(spacing: 0) {
            if !window.fullscreen { header }
            HStack(spacing: 16) {
                video
                    .environment(\.colorScheme, .dark)
                    .clipShape(RoundedRectangle(cornerRadius: window.fullscreen ? 0 : 16))
                if showList && !window.fullscreen && queueFiles.count > 1 {
                    VStack(spacing: 14) {
                        HStack {
                            Text("播放列表").font(.title3.bold())
                            Spacer()
                            HStack(spacing: 8) {
                                Text("自动连播").font(.caption).foregroundStyle(.secondary)
                                AppSwitch(isOn: $autoplay, label: "自动连播")
                            }
                        }
                        HStack(spacing: 8) {
                            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                            TextField("搜索播放列表", text: $sidebarQuery)
                                .textFieldStyle(.plain)
                                .focused($sidebarSearching)
                            if !sidebarQuery.isEmpty {
                                Button { sidebarQuery = "" } label: {
                                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                                }
                                .help("清空播放列表搜索")
                            }
                        }
                        .padding(.horizontal, 10).frame(height: 32)
                        .background(.primary.opacity(0.055), in: Capsule())
                        .overlay(Capsule().stroke(sidebarSearching ? Color.coral : Color.primary.opacity(0.06)))
                        .background {
                            Button("搜索播放列表") { sidebarSearching = true }
                                .keyboardShortcut("f")
                                .buttonStyle(.plain)
                                .frame(width: 0, height: 0)
                                .opacity(0)
                                .accessibilityHidden(true)
                        }
                        if visibleSidebarFiles.isEmpty {
                            Text("没有找到匹配的视频")
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        } else {
                            LocalVideoList(playlist: playlist, files: visibleSidebarFiles, minimumCardWidth: 116)
                        }
                    }
                    .padding(16).frame(width: 300)
                    .background(.primary.opacity(0.036), in: RoundedRectangle(cornerRadius: 18))
                }
            }.padding([.horizontal, .bottom], window.fullscreen ? 0 : 24)
        }
        .ignoresSafeArea()
        .onChange(of: file, initial: true) {
            play()
        }
        .onChange(of: playlist.files.count) {
            if ended { advanceIfNeeded() }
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
        .onReceive(Timer.publish(every: 5, on: .main, in: .common).autoconnect()) { _ in
            if player.timeControlStatus == .playing { saveProgress() }
        }
        .onReceive(player.publisher(for: \.timeControlStatus, options: [.new]).receive(on: RunLoop.main)) { status in
            if status == .paused && player.timeControlStatus == .paused { saveProgress() }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVPlayerItem.timeJumpedNotification)
            .receive(on: RunLoop.main)) { event in
            guard let item = event.object as? AVPlayerItem, item === player.currentItem,
                  player.timeControlStatus == .paused else { return }
            saveProgress()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in stop() }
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
            if queueFiles.count > 1 {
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
                    Text(outOfSpace ? "临时空间不足，请清理磁盘后重试。" : "请检查文件是否可访问，以及系统是否支持该视频编码。").foregroundStyle(.secondary)
                    HStack {
                        Button("重试", action: play).keyboardShortcut(.defaultAction).focused($retryFocused)
                        if let next { Button("下一个视频", action: next) }
                    }.buttonStyle(.appSecondary)
                }
                .onAppear { retryFocused = true }
            } else if ready {
                VideoControls(player: player, attempt: attempt, automatic: automatic, online: nil, previous: previous,
                              next: next, ended: $ended, mode: $mode, playbackRate: $playbackRate,
                              volume: $volume, muted: $muted, resumePosition: resumePosition).id(attempt)
            } else {
                PlaybackLoading(automatic: automatic) {
                    ProgressView("正在打开视频")
                }.id(attempt)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if window.fullscreen && !ready && (!automatic || failed) {
                Button { window.toggleFullscreen() } label: { Image(systemName: "arrow.down.right.and.arrow.up.left") }
                    .foregroundStyle(.white).help("退出全屏").padding(22)
            }
        }
        .onReceive(player.publisher(for: \.currentItem?.status).receive(on: RunLoop.main)) { _ in
            guard let item = player.currentItem else { return }
            if item.status == .failed { fail() }
            if item.status == .readyToPlay && !ready && !preparing {
                preparing = true
                let target = attempt
                let url = file
                Task { @MainActor in
                    let duration = item.duration.seconds
                    if let resume = playlist.resumePosition(for: url, duration: duration) {
                        guard attempt == target, loadedFile == url, player.currentItem === item, !Task.isCancelled else {
                            if attempt == target { preparing = false }
                            return
                        }
                        let completed = await player.seek(
                            to: CMTime(seconds: resume, preferredTimescale: 600),
                            toleranceBefore: .zero, toleranceAfter: .zero
                        )
                        guard attempt == target, loadedFile == url, player.currentItem === item, !Task.isCancelled else {
                            if attempt == target { preparing = false }
                            return
                        }
                        Diagnostics.record("local.resume", attempt: attempt, ["seconds": String(resume), "completed": String(completed)])
                    }
                    guard attempt == target, loadedFile == url, player.currentItem === item, !Task.isCancelled else {
                        if attempt == target { preparing = false }
                        return
                    }
                    player.applyPlaybackRate(PlaybackRate.resolve(playbackRate))
                    player.volume = Float(volume)
                    player.isMuted = muted
                    ready = true
                    preparing = false
                    player.play()
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVPlayerItem.didPlayToEndTimeNotification)) { notification in
            guard let item = notification.object as? AVPlayerItem, item === player.currentItem else { return }
            if let loadedFile {
                let duration = item.duration.seconds.isFinite ? item.duration.seconds : 0
                checkpoint.record(playlist, file: loadedFile, seconds: duration, duration: duration, completed: true)
            }
            ended = true
            advanceIfNeeded()
        }
        .onReceive(NotificationCenter.default.publisher(for: AVPlayerItem.failedToPlayToEndTimeNotification)) { notification in
            guard let item = notification.object as? AVPlayerItem, item === player.currentItem else { return }
            fail()
        }
    }

    private func advanceIfNeeded() {
        guard autoplay, let nextVideo else { return }
        automaticFile = nextVideo.url
        play(nextVideo)
    }

    private func play(_ video: LocalVideo) {
        guard let target = playlist.files.firstIndex(where: { $0.id == video.id }) else { return }
        playlist.current = target
    }

    private func play() {
        if !automatic || failed { automaticFile = nil }
        stop()
        failed = false
        ended = false
        attempt = UUID()
        let target = file
        loadedFile = target
        if player.status == .failed { player = AVPlayer() }
        outOfSpace = false
        let id = attempt
        loading = Task {
            do {
                let playable = try await LocalRemux.prepare(target, attempt: id)
                guard !Task.isCancelled, id == attempt, loadedFile == target else {
                    if playable != target { Media.remove(playable, attempt: id) }
                    return
                }
                if playable != target { temporaryFile = playable }
                player.replaceCurrentItem(with: AVPlayerItem(url: playable))
            } catch {
                guard !Task.isCancelled, id == attempt else { return }
                outOfSpace = error as? PlayerError == .diskLimit
                Diagnostics.record("local.open.failed", attempt: id, error: error)
                fail()
            }
        }
    }

    private func fail() {
        stop()
        failed = true
    }

    private func stop() {
        loading?.cancel()
        loading = nil
        saveProgress()
        checkpoint = LocalPlaybackCheckpoint()
        ready = false
        preparing = false
        player.pause()
        player.currentItem?.cancelPendingSeeks()
        player.replaceCurrentItem(with: nil)
        if let temporaryFile { Media.remove(temporaryFile, attempt: attempt) }
        temporaryFile = nil
        loadedFile = nil
    }

    private func saveProgress() {
        guard ready, !ended, let loadedFile, let item = player.currentItem, item.status == .readyToPlay else { return }
        checkpoint.record(playlist, file: loadedFile, seconds: player.currentTime().seconds, duration: item.duration.seconds)
    }

    private func resumePosition() -> Double? {
        guard ready, let loadedFile, let item = player.currentItem else { return nil }
        return checkpoint.resumePosition(playlist, file: loadedFile, seconds: player.currentTime().seconds,
                                         duration: item.duration.seconds)
    }
}
