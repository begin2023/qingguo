import AVKit
import Combine
import SwiftUI

struct PhoneLocalPlayer: View {
    let library: LocalPlaylist
    private let videos: [LocalVideo]
    @State private var index: Int
    @State private var player = AVPlayer()
    @State private var failed = false
    @State private var ready = false
    @State private var panel: PhonePlayerPanel?
    @State private var transitionID = UUID()
    @State private var seconds = 0.0
    @State private var duration = 0.0
    @State private var seeking = false
    @State private var ended = false
    @State private var interruption = PhonePlaybackInterruption()
    @State private var isSceneActive = true
    @AppStorage("autoplay", store: PhoneTestEnvironment.store) private var autoplay = true
    @AppStorage("playbackRate", store: PhoneTestEnvironment.store) private var rate = PlaybackRate.normal.rawValue
    @Environment(\.scenePhase) private var scenePhase

    init(library: LocalPlaylist, videos: [LocalVideo], first: LocalVideo) {
        self.library = library
        if let index = videos.firstIndex(where: { $0.id == first.id }) {
            self.videos = videos
            _index = State(initialValue: index)
        } else {
            self.videos = [first]
            _index = State(initialValue: 0)
        }
    }

    private var video: LocalVideo { videos[index] }

    var body: some View {
        PhonePlayerStage(
            player: player, title: video.url.lastPathComponent,
            subtitle: videos.count > 1 ? "本地视频 · \(index + 1) / \(videos.count)" : "本地视频",
            closeLabel: "关闭本地播放", ready: ready && !failed, ended: ended,
            showsCloseFallback: failed, transitionID: transitionID,
            seconds: $seconds, duration: duration, panel: $panel,
            togglePlay: togglePlay, scrub: scrub,
            previous: videos.count > 1 ? PhonePlayerStep(label: "上一个", enabled: index > 0) {
                jump(to: index - 1)
            } : nil,
            next: videos.count > 1 ? PhonePlayerStep(label: "下一个", enabled: index + 1 < videos.count) {
                jump(to: index + 1)
            } : nil,
            toolsWidth: videos.count > 1 ? 260 : 116
        ) {
            EmptyView()
        } header: {
            if videos.count > 1 {
                Toggle(isOn: $autoplay) {
                    Image(systemName: autoplay ? "infinity.circle.fill" : "infinity.circle")
                        .font(.title3.weight(.semibold))
                        .frame(width: 44, height: 44)
                }
                .toggleStyle(.button)
                .accessibilityLabel("自动连播")
            }
        } tools: {
            if videos.count > 1 {
                PhonePlayerTool(title: "播放列表", symbol: "list.bullet") { panel = .queue }
                    .accessibilityLabel("播放列表 \(index + 1) / \(videos.count)")
                    .accessibilityIdentifier("localPlaylist")
            }
        } panelContent: {
            ScrollViewReader { proxy in
                List(Array(videos.enumerated()), id: \.element.id) { offset, entry in
                    Button {
                        panel = nil
                        if offset != index { jump(to: offset) }
                    } label: {
                        HStack {
                            Text(library.relativePath(for: entry)).lineLimit(2).truncationMode(.middle)
                            Spacer()
                            if offset == index { Image(systemName: "speaker.wave.2.fill").foregroundStyle(Color.coral) }
                        }.contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).id(offset)
                    .accessibilityIdentifier("localQueueRow")
                }
                .onAppear { proxy.scrollTo(index, anchor: .center) }
            }
        }
        .overlay {
            if panel == nil {
                if failed {
                    VStack(spacing: 12) {
                        Image(systemName: "exclamationmark.triangle").font(.largeTitle)
                        Text("无法播放这个视频").font(.headline)
                        Text("请检查文件是否已下载，或选择系统支持的视频格式。")
                            .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        Button("重试") { load() }.buttonStyle(.bordered)
                    }.padding()
                }
            }
        }
        .foregroundStyle(.white)
        .onAppear {
            isSceneActive = scenePhase == .active
            load()
        }
        .onDisappear {
            save()
            player.pause()
            player.replaceCurrentItem(with: nil)
            library.current = nil
            interruption.reset()
        }
        .onChange(of: scenePhase) {
            switch scenePhase {
            case .active:
                isSceneActive = true
                guard interruption.sceneChanged(to: .active), ready, !failed, !ended,
                      player.currentItem?.status == .readyToPlay else { return }
                player.applyPlaybackRate(PlaybackRate.resolve(rate))
                player.play()
                interruption.observePlayback(true, whileActive: true)
            case .inactive:
                isSceneActive = false
                _ = interruption.sceneChanged(to: .inactive)
                save()
            case .background:
                isSceneActive = false
                _ = interruption.sceneChanged(to: .background)
                save()
                player.pause()
            @unknown default:
                isSceneActive = false
                _ = interruption.sceneChanged(to: .background)
                player.pause()
            }
        }
        .onReceive(Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()) { _ in
            guard ready, !seeking, let item = player.currentItem else { return }
            if item.duration.seconds.isFinite { duration = max(0, item.duration.seconds) }
            let position = player.currentTime().seconds
            if position.isFinite { seconds = max(0, position) }
        }
        .onReceive(Timer.publish(every: 5, on: .main, in: .common).autoconnect()) { _ in
            if player.timeControlStatus == .playing { save() }
        }
        .onReceive(player.publisher(for: \.currentItem?.status).receive(on: RunLoop.main)) { _ in
            guard let item = player.currentItem else { return }
            if item.status == .failed {
                failed = true
                interruption.reset()
            }
            if item.status == .readyToPlay, !ready, !failed {
                ready = true
                if let seconds = library.resumePosition(for: video.url, duration: item.duration.seconds) {
                    player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600),
                                toleranceBefore: .zero, toleranceAfter: .zero)
                }
                player.applyPlaybackRate(PlaybackRate.resolve(rate))
                if isSceneActive {
                    player.play()
                    interruption.observePlayback(true, whileActive: true)
                }
            }
        }
        .onReceive(player.publisher(for: \.timeControlStatus).receive(on: RunLoop.main)) { status in
            if status == .playing {
                interruption.observePlayback(true, whileActive: isSceneActive)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVPlayerItem.failedToPlayToEndTimeNotification)) { event in
            guard let item = event.object as? AVPlayerItem, item === player.currentItem else { return }
            save()
            failed = true
            interruption.reset()
        }
        .onReceive(NotificationCenter.default.publisher(for: AVPlayerItem.didPlayToEndTimeNotification)) { event in
            guard let item = event.object as? AVPlayerItem, item === player.currentItem else { return }
            save(completed: true)
            interruption.reset()
            if autoplay, isSceneActive, index + 1 < videos.count {
                index += 1
                load()
            } else {
                ended = true
            }
        }
    }

    private func togglePlay() {
        if ended {
            ended = false
            player.seek(to: .zero)
            player.play()
            interruption.observePlayback(true, whileActive: isSceneActive)
        } else if player.timeControlStatus == .paused {
            player.play()
            interruption.observePlayback(true, whileActive: isSceneActive)
        } else {
            player.pause()
            interruption.observePlayback(false, whileActive: isSceneActive)
            save()
        }
    }

    private func scrub(_ editing: Bool) {
        seeking = editing
        guard !editing else { return }
        ended = false
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600),
                    toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func load() {
        transitionID = UUID()
        seconds = 0
        duration = 0
        seeking = false
        ended = false
        ready = false
        failed = false
        interruption.reset()
        interruption.observePlayback(true, whileActive: isSceneActive)
        library.current = library.files.firstIndex { $0.id == video.id }
        player.pause()
        #if DEBUG
        player.isMuted = ProcessInfo.processInfo.arguments.contains("-GuoguoMuted")
        #endif
        player.replaceCurrentItem(with: AVPlayerItem(url: video.url))
    }

    private func jump(to target: Int) {
        guard videos.indices.contains(target) else { return }
        save()
        index = target
        load()
    }

    private func save(completed: Bool = false) {
        guard ready, !failed, let item = player.currentItem else { return }
        let duration = item.duration.seconds
        let seconds = completed ? duration : player.currentTime().seconds
        guard seconds.isFinite, duration.isFinite, duration > 0 else { return }
        library.record(video.url, seconds: seconds, duration: duration, completed: completed || ended)
    }
}
