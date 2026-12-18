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
    @State private var showingQueue = false
    @AppStorage("autoplay", store: PhoneTestEnvironment.store) private var autoplay = true
    @AppStorage("playbackRate", store: PhoneTestEnvironment.store) private var rate = PlaybackRate.normal.rawValue
    @Environment(\.dismiss) private var dismiss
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
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Button("关闭本地播放", systemImage: "chevron.left") { dismiss() }.labelStyle(.iconOnly)
                    .frame(width: 44, height: 44).contentShape(Rectangle())
                Text(video.url.lastPathComponent).font(.headline).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                Menu {
                    Toggle("自动连播", isOn: $autoplay)
                    Picker("播放速度", selection: $rate) {
                        ForEach(PlaybackRate.allCases, id: \.rawValue) { speed in
                            Text(speed.label).tag(speed.rawValue)
                        }
                    }
                } label: {
                    Text(PlaybackRate.resolve(rate).label)
                        .font(.subheadline.bold()).padding(.horizontal, 12).padding(.vertical, 6)
                        .background(.white.opacity(0.16), in: Capsule())
                }
                .accessibilityLabel("播放速度与自动连播")
            }
            .padding(.horizontal)
            ZStack {
                VideoPlayer(player: player)
                if failed {
                    Color.black
                    VStack(spacing: 12) {
                        Image(systemName: "exclamationmark.triangle").font(.largeTitle)
                        Text("无法播放这个视频").font(.headline)
                        Text("请检查文件是否已下载，或选择系统支持的视频格式。")
                            .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        Button("重试") { load() }.buttonStyle(.bordered)
                    }
                    .padding()
                } else if !ready {
                    ProgressView().tint(.white).allowsHitTesting(false)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            if videos.count > 1 {
                HStack {
                    Button("上一个", systemImage: "backward.end.fill") { jump(to: index - 1) }
                        .labelStyle(.iconOnly)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                        .disabled(index == 0)
                    Spacer()
                    Button { showingQueue = true } label: {
                        Label("播放列表  \(index + 1) / \(videos.count)", systemImage: "list.bullet")
                            .font(.subheadline.monospacedDigit())
                    }
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("localPlaylist")
                    Spacer()
                    Button("下一个", systemImage: "forward.end.fill") { jump(to: index + 1) }
                        .labelStyle(.iconOnly)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                        .disabled(index == videos.count - 1)
                }
                .padding(.horizontal, 32).frame(height: 52)
            }
        }
        .background(.black)
        .phoneEdgeSwipeBack { dismiss() }
        .preferredColorScheme(.dark)
        .tint(.white)
        .sheet(isPresented: $showingQueue) {
            NavigationStack {
                ScrollViewReader { proxy in
                    List(Array(videos.enumerated()), id: \.element.id) { offset, entry in
                        Button {
                            showingQueue = false
                            if offset != index { jump(to: offset) }
                        } label: {
                            HStack {
                                Text(library.relativePath(for: entry)).lineLimit(2).truncationMode(.middle)
                                Spacer()
                                if offset == index { Image(systemName: "speaker.wave.2.fill").foregroundStyle(.tint) }
                            }
                        }
                        .buttonStyle(.plain).id(offset)
                        .accessibilityIdentifier("localQueueRow")
                    }
                    .onAppear { proxy.scrollTo(index, anchor: .center) }
                }
                .navigationTitle("播放列表").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("完成") { showingQueue = false } }
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .onAppear { load() }
        .onDisappear {
            save()
            player.pause()
            player.replaceCurrentItem(with: nil)
            library.current = nil
        }
        .onChange(of: scenePhase) {
            if scenePhase != .active { save() }
            if scenePhase == .background { player.pause() }
        }
        .onChange(of: rate) { player.applyPlaybackRate(PlaybackRate.resolve(rate)) }
        .onReceive(Timer.publish(every: 5, on: .main, in: .common).autoconnect()) { _ in
            if player.timeControlStatus == .playing { save() }
        }
        .onReceive(player.publisher(for: \.currentItem?.status).receive(on: RunLoop.main)) { _ in
            guard let item = player.currentItem else { return }
            if item.status == .failed { failed = true }
            if item.status == .readyToPlay, !ready, !failed {
                ready = true
                if let seconds = library.resumePosition(for: video.url, duration: item.duration.seconds) {
                    player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600),
                                toleranceBefore: .zero, toleranceAfter: .zero)
                }
                player.applyPlaybackRate(PlaybackRate.resolve(rate))
                if scenePhase == .active { player.play() }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVPlayerItem.failedToPlayToEndTimeNotification)) { event in
            guard let item = event.object as? AVPlayerItem, item === player.currentItem else { return }
            save()
            failed = true
        }
        .onReceive(NotificationCenter.default.publisher(for: AVPlayerItem.didPlayToEndTimeNotification)) { event in
            guard let item = event.object as? AVPlayerItem, item === player.currentItem else { return }
            save(completed: true)
            if autoplay, scenePhase == .active, index + 1 < videos.count {
                index += 1
                load()
            }
        }
    }

    private func load() {
        ready = false
        failed = false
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
        library.record(video.url, seconds: seconds, duration: duration, completed: completed)
    }
}
