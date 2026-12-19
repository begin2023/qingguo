import AVFoundation
import Combine
import Openhongguo
import SwiftUI
import UIKit

struct PhonePlayer: View {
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

    init(drama: Drama, library: Library) {
        _session = State(initialValue: PhonePlayback(drama: drama, library: library))
    }

    var body: some View {
        PhonePlayerStage(
            player: player, title: drama.title,
            subtitle: session.current.map { "第 \($0.number) 集" } ?? "",
            closeLabel: "关闭播放", ready: session.ready, ended: ended,
            seconds: $seconds, duration: duration, panel: $panel,
            togglePlay: togglePlay, scrub: scrub,
            previous: PhonePlayerStep(label: "上一集", enabled: session.previous != nil) {
                if let episode = session.previous { select(episode) }
            },
            next: PhonePlayerStep(label: "下一集", enabled: session.next != nil) {
                if let episode = session.next { select(episode) }
            }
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
                } else if !session.ready {
                    VStack(spacing: 14) {
                        ProgressView().tint(.white)
                        Text(session.current == nil ? "正在加载选集" : "正在准备播放").font(.callout)
                        if session.download > 0 {
                            ProgressView(value: session.download).frame(width: 160).tint(.coral)
                        }
                    }
                } else if buffering {
                    ProgressView().tint(.white).offset(y: 46).allowsHitTesting(false)
                }
            }
        }
        .foregroundStyle(.white)
        .task(id: request) { await play(request) }
        .onChange(of: phase, initial: true) {
            session.setActive(phase == .active)
            if phase != .active { paused = true }
        }
        .onChange(of: quality) {
            select(session.current, pause: session.ready && player.timeControlStatus == .paused)
        }
        .onReceive(Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()) { _ in monitor() }
        .onReceive(Timer.publish(every: 5, on: .main, in: .common).autoconnect()) { _ in
            if session.ready && !paused && !seeking { session.save() }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVPlayerItem.didPlayToEndTimeNotification)) { event in
            guard let item = event.object as? AVPlayerItem, item === player.currentItem else { return }
            if let next = session.finished(item, autoplay: autoplay) {
                select(next)
            } else {
                ended = true
                paused = true
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVPlayerItem.failedToPlayToEndTimeNotification)) { event in
            guard let item = event.object as? AVPlayerItem, item === player.currentItem else { return }
            fail(item.error ?? PlayerError.invalidVideo)
        }
        .onDisappear { session.stop() }
    }

    private func icon(_ symbol: String) -> some View {
        Image(systemName: symbol).font(.title3.weight(.semibold))
            .frame(width: 44, height: 44).contentShape(Rectangle())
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
        player.isMuted = muted
        do {
            try await session.play(target, quality: quality, diskMB: diskMB, rate: speed, paused: startPaused || muted)
            guard request == id, !Task.isCancelled else { return }
            player.isMuted = muted
            player.applyPlaybackRate(speed)
            if muted && !startPaused && phase == .active { player.play() }
            lastProgress = .now
            monitor()
        } catch {
            if request == id && !Task.isCancelled && !(error is CancellationError) { fail(error) }
        }
    }

    private func fail(_ error: Error) {
        session.stop()
        failure = (error as? PlayerError)?.localizedDescription ?? "播放中断，请检查网络或尝试其他分集"
    }

    private func togglePlay() {
        if ended {
            ended = false
            player.seek(to: .zero)
            player.play()
        } else if player.timeControlStatus == .paused {
            player.play()
        } else {
            player.pause()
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

struct PhoneEdgeSwipeBackPolicy {
    static let edgeWidth: CGFloat = 28
    static let minimumTravel: CGFloat = 72

    static func shouldDismiss(startLocation: CGPoint, translation: CGSize) -> Bool {
        guard startLocation.x >= 0, startLocation.x <= edgeWidth,
              translation.width >= minimumTravel else { return false }
        return abs(translation.height) <= translation.width * 0.45
    }
}

private struct PhoneEdgeSwipeBackModifier: ViewModifier {
    let enabled: Bool
    let action: () -> Void
    @State private var offset: CGFloat = 0
    @State private var dismissing = false
    @State private var width: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .offset(x: offset)
            .simultaneousGesture(edgeGesture, isEnabled: enabled)
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.width
            } action: { newWidth in
                width = newWidth
            }
    }

    private var edgeGesture: some Gesture {
        DragGesture(minimumDistance: 8, coordinateSpace: .global)
            .onChanged { value in
                guard !dismissing,
                      value.startLocation.x >= 0,
                      value.startLocation.x <= PhoneEdgeSwipeBackPolicy.edgeWidth,
                      abs(value.translation.height) <= max(24, value.translation.width * 0.9) else { return }
                offset = max(0, value.translation.width)
            }
            .onEnded { value in
                guard !dismissing else { return }
                if PhoneEdgeSwipeBackPolicy.shouldDismiss(
                    startLocation: value.startLocation,
                    translation: value.translation
                ) {
                    dismissing = true
                    withAnimation(.easeOut(duration: 0.22)) {
                        offset = max(width, 320)
                    } completion: {
                        action()
                    }
                } else {
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
                        offset = 0
                    }
                }
            }
    }
}

extension View {
    func phoneEdgeSwipeBack(enabled: Bool = true, action: @escaping () -> Void) -> some View {
        modifier(PhoneEdgeSwipeBackModifier(enabled: enabled, action: action))
    }
}
