import AVFoundation
import Combine
import Openhongguo
import SwiftUI
import UIKit

struct PhonePlayer: View {
    private let sync: PhoneSyncCoordinator?
    @Environment(\.scenePhase) private var phase
    @AppStorage("quality", store: PhoneTestEnvironment.store) private var quality = Limits.quality
    @AppStorage("diskMB", store: PhoneTestEnvironment.store) private var diskMB = Limits.disk
    @AppStorage("autoplay", store: PhoneTestEnvironment.store) private var autoplay = true
    @AppStorage("preload", store: PhoneTestEnvironment.store) private var preload = true
    @AppStorage("danmakuEnabled", store: PhoneTestEnvironment.store) private var danmaku = true
    @AppStorage("playbackRate", store: PhoneTestEnvironment.store) private var rate = 1.0
    @State private var session: PhonePlayback
    @State private var request = UUID()
    @State private var target: Episode?
    @State private var startPaused = false
    @State private var failure: String?
    @State private var panel: PhonePlayerPanel?
    @State private var paused = false
    @State private var ended = false
    @State private var seeking = false
    @State private var seconds = 0.0
    @State private var duration = 0.0
    @State private var buffering = false
    @State private var lastProgress = ContinuousClock.now
    @State private var controlsVisible = true
    @State private var waitingForNextSeason = false
    @State private var interruption = PhonePlaybackInterruption()
    @State private var isSceneActive = true

    private var drama: Drama { session.drama }
    private var library: Library { session.library }
    private var player: AVPlayer { session.player }
    private var speed: PlaybackRate { PlaybackRate.resolve(rate) }
    private var muted: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-GuoguoMuted")
        #else
        false
        #endif
    }

    init(drama: Drama, library: Library, sync: PhoneSyncCoordinator? = nil) {
        self.sync = sync
        _session = State(initialValue: PhonePlayback(drama: drama, library: library))
    }

    var body: some View {
        PhonePlayerStage(
            player: player, title: drama.title,
            subtitle: session.current.map { "第 \($0.number) 集" } ?? "",
            closeLabel: "关闭播放", ready: session.ready, ended: ended && !waitingForNextSeason,
            showsCloseFallback: failure != nil, transitionID: request,
            loadingTitle: session.current == nil ? "正在加载选集" : "正在准备播放",
            downloadProgress: session.download,
            seconds: $seconds, duration: duration, panel: $panel,
            togglePlay: togglePlay, scrub: scrub,
            previous: PhonePlayerStep(label: "上一集", enabled: session.previous != nil) {
                if let episode = session.previous { select(episode) }
            },
            next: PhonePlayerStep(label: "下一集", enabled: session.next != nil) {
                if let episode = session.next { select(episode) }
            }, initialControlsVisible: library.autoplayStartFromBeginning == drama.id ? library.autoplayControlsVisible : nil,
            controlsVisibilityChanged: { controlsVisible = $0 },
            initialPlayerLock: PhonePlayerLock(rawValue: library.phonePlayerLockRawValue) ?? .unlocked,
            playerLockChanged: { library.phonePlayerLockRawValue = $0.rawValue }
        ) {
            if session.ready, let episode = session.current {
                PhoneDanmaku(player: player, seriesID: drama.id, episodeID: episode.id)
                    .environment(library)
            }
        } header: {
            let saved = library.isSaved(drama)
            Button { library.toggle(drama) } label: {
                icon(saved ? "heart.fill" : "heart").foregroundStyle(saved ? Color.coral : .white)
            }
            .accessibilityLabel(saved ? "取消收藏" : "收藏")
            Button { panel = .options } label: { icon("ellipsis.circle") }
            .accessibilityLabel("更多播放选项")
        } tools: {
            PhonePlayerTool(title: session.movie?.definition ?? "清晰度", symbol: "slider.horizontal.3") { panel = .quality }
                .accessibilityLabel("清晰度")
                .accessibilityValue(session.movie?.definition ?? "最高")
                .disabled(session.resolutions.isEmpty)
            PhonePlayerTool(title: "弹幕", symbol: danmaku ? "text.bubble.fill" : "text.bubble") {
                panel = .danmaku
            }
            .accessibilityLabel("弹幕设置")
            .accessibilityValue(danmaku ? "已开启" : "已关闭")
            PhonePlayerTool(title: "选集", symbol: "square.grid.2x2") { panel = .episodes(session.episodes.count) }
                .disabled(session.episodes.isEmpty)
        } panelContent: {
            switch panel {
            case .episodes: episodes
            case .options:
                Form {
                    Button("系列", systemImage: "square.stack") { panel = .series }
                        .foregroundStyle(.white)
                    Toggle("自动播放下一集", isOn: $autoplay)
                    Toggle("预缓存下一集", isOn: $preload)
                }
            case .series: PhoneSeasons(seriesID: drama.id) { panel = nil }.environment(library)
            case .danmaku: PhoneDanmakuSettings()
            case .quality: qualityList
            default: EmptyView()
            }
        }
        .overlay {
            if panel == nil {
                if let failure {
                    VStack(spacing: 16) {
                        Text(failure).font(.callout).multilineTextAlignment(.center)
                        Button("重新播放", systemImage: "arrow.clockwise") { select(session.current) }
                            .buttonStyle(.borderedProminent).tint(.coral)
                    }.padding(.horizontal, 28)
                } else if session.ready && buffering {
                    ProgressView().tint(.white).offset(y: 46).allowsHitTesting(false)
                }
            }
        }
        .foregroundStyle(.white)
        .onAppear { isSceneActive = phase == .active }
        .task(id: request) { await play(request) }
        .onChange(of: phase) {
            switch phase {
            case .active:
                isSceneActive = true
                let shouldResume = interruption.sceneChanged(to: .active)
                session.setActive(true)
                guard shouldResume, session.ready, failure == nil, !ended,
                      player.currentItem != nil else { return }
                player.applyPlaybackRate(speed)
                player.play()
                interruption.observePlayback(true, whileActive: true)
                paused = false
                lastProgress = .now
            case .inactive:
                isSceneActive = false
                _ = interruption.sceneChanged(to: .inactive)
            case .background:
                isSceneActive = false
                _ = interruption.sceneChanged(to: .background)
                session.setActive(false)
                paused = true
            @unknown default:
                isSceneActive = false
                _ = interruption.sceneChanged(to: .background)
                session.setActive(false)
                paused = true
            }
        }
        .onReceive(player.publisher(for: \.timeControlStatus).removeDuplicates()) { status in
            if status == .playing {
                interruption.observePlayback(true, whileActive: isSceneActive)
            }
        }
        .onChange(of: quality) {
            select(session.current, pause: session.ready && player.timeControlStatus == .paused)
        }
        .onReceive(Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()) { _ in monitor() }
        .task {
            for await _ in Timer.publish(every: 5, on: .main, in: .common).autoconnect().values {
                if session.ready && player.timeControlStatus == .playing && !seeking { session.save() }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVPlayerItem.timeJumpedNotification)
            .receive(on: RunLoop.main)) { event in
            guard let item = event.object as? AVPlayerItem, item === player.currentItem,
                  player.timeControlStatus == .paused, !seeking else { return }
            session.save()
        }
        .onReceive(NotificationCenter.default.publisher(for: AVPlayerItem.didPlayToEndTimeNotification)) { event in
            guard let item = event.object as? AVPlayerItem, item === player.currentItem else { return }
            if let next = session.finished(item, autoplay: autoplay) {
                select(next)
            } else {
                ended = true
                paused = true
                interruption.reset()
                if autoplay, isSceneActive, session.next == nil { playNextSeason(after: item) }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVPlayerItem.failedToPlayToEndTimeNotification)) { event in
            guard let item = event.object as? AVPlayerItem, item === player.currentItem else { return }
            fail(item.error ?? PlayerError.invalidVideo)
        }
        .onDisappear {
            session.stop()
            interruption.reset()
            if library.autoplayStartFromBeginning == drama.id {
                library.autoplayStartFromBeginning = nil
                library.autoplayControlsVisible = nil
            }
            if let selected = library.selected, library.phonePlayerLockContinuation == selected.id {
                library.phonePlayerLockContinuation = nil
            } else {
                library.phonePlayerLockRawValue = 0
                library.phonePlayerLockContinuation = nil
            }
        }
    }

    private func icon(_ symbol: String) -> some View {
        Image(systemName: symbol).font(.title3.weight(.semibold))
            .frame(width: 44, height: 44).contentShape(Rectangle())
    }

    private func playNextSeason(after item: AVPlayerItem) {
        let attempt = request
        waitingForNextSeason = true
        Task {
            let album = try? await library.client.seasons(drama.id)
            guard request == attempt, ended, player.currentItem === item else { return }
            waitingForNextSeason = false
            if let album { library.rememberHistoryAlbum(album) }
            guard let album,
                  let next = album.nextPlayableSeason(after: drama.id),
                  autoplay, isSceneActive, library.selected?.id == drama.id else { return }
            library.autoplayStartFromBeginning = next.id
            library.autoplayControlsVisible = controlsVisible
            library.phonePlayerLockContinuation = next.id
            library.selected = next
        }
    }

    private var qualityList: some View {
        List([0] + session.resolutions.filter { $0 > 0 }, id: \.self) { value in
            Button {
                quality = value
                panel = nil
            } label: {
                HStack {
                    Text(value == 0 ? "最高" : "\(String(value))p")
                    Spacer()
                    if quality == value { Image(systemName: "checkmark").foregroundStyle(Color.coral) }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private var episodes: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 48), spacing: 8)], spacing: 8) {
                    ForEach(session.episodes, id: \.id) { episode in
                        let selected = episode.id == session.current?.id
                        Button {
                            panel = nil
                            if !selected || failure != nil { select(episode) }
                        } label: {
                            Text("\(episode.number)").font(.body.monospacedDigit())
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .background(selected ? Color.coral : .white.opacity(0.10),
                                            in: RoundedRectangle(cornerRadius: 10))
                        }
                        .buttonStyle(.plain).disabled(!episode.playable).id(episode.id)
                        .opacity(episode.playable ? 1 : 0.4)
                        .accessibilityLabel("第 \(episode.number) 集")
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }.padding(12)
            }
            .onAppear { if let id = session.current?.id { proxy.scrollTo(id, anchor: .center) } }
        }
    }

    private func select(_ episode: Episode?, pause: Bool = false) {
        waitingForNextSeason = false
        interruption.reset()
        if let episode, episode.id != session.episodes.first(where: \.playable)?.id,
           library.autoplayStartFromBeginning == drama.id { library.autoplayStartFromBeginning = nil }
        ended = false
        target = episode
        startPaused = pause
        request = UUID()
    }

    private func play(_ id: UUID) async {
        guard request == id, !Task.isCancelled else { return }
        failure = nil
        ended = false
        seeking = false
        buffering = false
        seconds = 0
        duration = 0
        if !startPaused {
            interruption.observePlayback(true, whileActive: isSceneActive)
        }
        player.isMuted = muted
        do {
            if target == nil {
                await sync?.syncNow()
                guard request == id, !Task.isCancelled else { return }
            }
            try await session.play(target, quality: quality, diskMB: diskMB, rate: speed, paused: startPaused || muted)
            guard request == id, !Task.isCancelled else { return }
            player.isMuted = muted
            player.applyPlaybackRate(speed)
            if muted && !startPaused && isSceneActive { player.play() }
            if !startPaused, isSceneActive {
                interruption.observePlayback(true, whileActive: true)
            }
            lastProgress = .now
            monitor()
        } catch {
            if request == id && !Task.isCancelled && !(error is CancellationError) { fail(error) }
        }
    }

    private func fail(_ error: Error) {
        session.stop()
        interruption.reset()
        failure = (error as? PlayerError)?.localizedDescription ?? "播放中断，请检查网络或尝试其他分集"
    }

    private func togglePlay() {
        if ended {
            ended = false
            player.seek(to: .zero)
            player.play()
            interruption.observePlayback(true, whileActive: isSceneActive)
        } else if player.timeControlStatus == .paused {
            let id = request
            let item = player.currentItem
            Task {
                await sync?.syncNow()
                guard request == id, session.ready, player.currentItem === item, player.timeControlStatus == .paused,
                      isSceneActive, !seeking else { return }
                switch session.resumeTarget() {
                case .episode(let episode):
                    select(episode)
                    return
                case .seek(let position):
                    let time = CMTime(seconds: position, preferredTimescale: 600)
                    guard await player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero),
                          request == id, player.currentItem === item, isSceneActive, !seeking else { return }
                case nil: break
                }
                player.play()
                interruption.observePlayback(true, whileActive: isSceneActive)
                paused = false
            }
        } else {
            player.pause()
            interruption.observePlayback(false, whileActive: isSceneActive)
            session.save()
        }
        paused = player.timeControlStatus == .paused
    }

    private func scrub(_ editing: Bool) {
        seeking = editing
        guard !editing else { return }
        ended = false
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func monitor() {
        guard session.ready, let item = player.currentItem else { return }
        if item.status == .failed || player.status == .failed {
            fail(item.error ?? player.error ?? PlayerError.invalidVideo)
            return
        }
        let now = ContinuousClock.now
        let position = player.currentTime().seconds
        if !paused && player.timeControlStatus == .paused && !seeking { session.save() }
        paused = player.timeControlStatus == .paused
        if paused || seeking || position != seconds { lastProgress = now }
        if !seeking && position.isFinite {
            let total = item.duration.seconds
            if total.isFinite && total > 0 { duration = total }
            seconds = min(max(0, position), duration > 0 ? duration : position)
        }
        buffering = now - lastProgress > .seconds(2)
        if now - lastProgress > .seconds(30) { fail(PlayerError.stalled); return }
        session.updatePreload(enabled: preload, quality: quality, diskMB: diskMB)
    }
}

struct PhoneDanmakuSettings: View {
    @AppStorage("danmakuEnabled", store: PhoneTestEnvironment.store) private var enabled = true
    @AppStorage("danmakuSize", store: PhoneTestEnvironment.store) private var size = 19
    @AppStorage("danmakuArea", store: PhoneTestEnvironment.store) private var area = 25
    @AppStorage("danmakuOpacity", store: PhoneTestEnvironment.store) private var opacity = 0.9

    var body: some View {
        Form {
            Toggle("显示弹幕", isOn: $enabled)
            Picker("字号", selection: $size) {
                Text("小").tag(15)
                Text("中").tag(19)
                Text("大").tag(24)
            }
            Picker("显示区域", selection: $area) {
                Text("顶部").tag(25)
                Text("半屏").tag(50)
                Text("全屏").tag(100)
            }
            LabeledContent("不透明度") {
                Slider(value: $opacity, in: 0.2...1)
            }
        }
    }
}
