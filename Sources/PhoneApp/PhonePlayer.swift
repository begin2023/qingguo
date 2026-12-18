import AVFoundation
import Combine
import Openhongguo
import SwiftUI
import UIKit

struct PhonePlayer: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @AppStorage("quality", store: PhoneTestEnvironment.store) private var quality = Limits.quality
    @AppStorage("diskMB", store: PhoneTestEnvironment.store) private var diskMB = Limits.disk
    @AppStorage("autoplay", store: PhoneTestEnvironment.store) private var autoplay = true
    @AppStorage("preload", store: PhoneTestEnvironment.store) private var preload = true
    @AppStorage("danmakuEnabled", store: PhoneTestEnvironment.store) private var danmaku = true
    @AppStorage("danmakuSize", store: PhoneTestEnvironment.store) private var danmakuSize = 19
    @AppStorage("danmakuArea", store: PhoneTestEnvironment.store) private var danmakuArea = 25
    @AppStorage("danmakuOpacity", store: PhoneTestEnvironment.store) private var danmakuOpacity = 0.9
    @AppStorage("playbackRate", store: PhoneTestEnvironment.store) private var rate = 1.0
    @State private var session: PhonePlayback
    @State private var request = UUID()
    @State private var target: Episode?
    @State private var startPaused = false
    @State private var failure: String?
    @State private var choosingEpisode = false
    @State private var showingSeries = false
    @State private var showingDanmakuSettings = false
    @State private var controls = true
    @State private var hideToken = UUID()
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
        ZStack {
            Color.black.ignoresSafeArea()
            PhoneVideoSurface(player: player).ignoresSafeArea().allowsHitTesting(false)
            if session.ready, let episode = session.current {
                PhoneDanmaku(player: player, seriesID: drama.id, episodeID: episode.id)
                    .environment(library)
            }
            gestureSurface
            if controls || failure != nil || !session.ready {
                VStack(spacing: 0) {
                    header
                    Spacer(minLength: 0)
                    if session.ready { transport }
                    Spacer(minLength: 0)
                    footer
                }
                .background(shade.ignoresSafeArea().allowsHitTesting(false))
                .transition(.opacity)
            }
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
            } else if buffering && !controls {
                ProgressView().tint(.white).allowsHitTesting(false)
            }
        }
        .foregroundStyle(.white)
        .phoneEdgeSwipeBack { dismiss() }
        .preferredColorScheme(.dark)
        .statusBarHidden(!controls && session.ready)
        .persistentSystemOverlays(controls ? .automatic : .hidden)
        .task(id: request) { await play(request) }
        .task(id: hideToken) {
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            guard session.ready, !paused, !seeking, !choosingEpisode, !showingSeries,
                  !showingDanmakuSettings else { return }
            withAnimation(.easeOut(duration: 0.2)) { controls = false }
        }
        .onChange(of: phase, initial: true) {
            session.setActive(phase == .active)
            if phase != .active { paused = true; controls = true }
        }
        .onChange(of: quality) {
            select(session.current, pause: session.ready && player.timeControlStatus == .paused)
        }
        .onChange(of: rate) { player.applyPlaybackRate(speed); showControls() }
        .onChange(of: danmaku) { showControls() }
        .onChange(of: danmakuSize) { showControls() }
        .onChange(of: danmakuArea) { showControls() }
        .onChange(of: danmakuOpacity) { showControls() }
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
                showControls()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVPlayerItem.failedToPlayToEndTimeNotification)) { event in
            guard let item = event.object as? AVPlayerItem, item === player.currentItem else { return }
            fail(item.error ?? PlayerError.invalidVideo)
        }
        .onDisappear { session.stop() }
        .sheet(isPresented: $choosingEpisode, onDismiss: showControls) { episodeSheet }
        .sheet(isPresented: $showingSeries, onDismiss: showControls) {
            NavigationStack {
                PhoneSeasons(seriesID: drama.id).environment(library)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { Button("完成") { showingSeries = false } }
            }
            .presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showingDanmakuSettings, onDismiss: showControls) {
            PhoneDanmakuSettings()
                .presentationDetents([.medium]).presentationDragIndicator(.visible)
        }
    }

    private var gestureSurface: some View {
        Color.clear.contentShape(Rectangle())
            .onTapGesture(count: 2) { if session.ready { togglePlay() } }
            .onTapGesture {
                if controls && session.ready { controls = false } else { showControls() }
            }
            .gesture(DragGesture(minimumDistance: 30).onEnded { value in
                guard abs(value.translation.height) > max(65, abs(value.translation.width)) else { return }
                if let episode = value.translation.height < 0 ? session.next : session.previous { select(episode) }
            })
    }

    private var shade: some View {
        LinearGradient(colors: [.black.opacity(0.72), .clear, .clear, .black.opacity(0.85)],
                       startPoint: .top, endPoint: .bottom)
    }

    private var header: some View {
        HStack(spacing: 6) {
            Button { dismiss() } label: { icon("chevron.left") }.accessibilityLabel("关闭播放")
            VStack(alignment: .leading, spacing: 3) {
                Text(drama.title).font(.headline).lineLimit(1)
                if let episode = session.current {
                    Text("第 \(episode.number) 集").font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            let saved = library.isSaved(drama)
            Button { library.toggle(drama); showControls() } label: {
                icon(saved ? "heart.fill" : "heart").foregroundStyle(saved ? Color.coral : .white)
            }.accessibilityLabel(saved ? "取消收藏" : "收藏")
            Menu {
                Button("系列", systemImage: "square.stack") { showingSeries = true }
                Toggle("自动播放下一集", isOn: $autoplay)
                Toggle("预缓存下一集", isOn: $preload)
            } label: { icon("ellipsis.circle") }.accessibilityLabel("更多播放选项")
        }.padding(.horizontal, 16).padding(.top, 4)
    }

    private func icon(_ symbol: String) -> some View {
        Image(systemName: symbol).font(.title3.weight(.semibold))
            .frame(width: 44, height: 44).contentShape(Rectangle())
    }

    private var transport: some View {
        HStack(spacing: 34) {
            Button { if let episode = session.previous { select(episode) } } label: { icon("backward.end.fill") }
                .disabled(session.previous == nil).opacity(session.previous == nil ? 0.35 : 1)
                .accessibilityLabel("上一集")
            Button(action: togglePlay) {
                Image(systemName: ended ? "arrow.counterclockwise" : paused ? "play.fill" : "pause.fill")
                    .font(.title.weight(.semibold)).frame(width: 66, height: 66)
                    .background(.black.opacity(0.4), in: Circle())
                    .overlay { if buffering { ProgressView().tint(.white).offset(y: 48) } }
            }.accessibilityLabel(ended ? "重播" : paused ? "播放" : "暂停")
            Button { if let episode = session.next { select(episode) } } label: { icon("forward.end.fill") }
                .disabled(session.next == nil).opacity(session.next == nil ? 0.35 : 1)
                .accessibilityLabel("下一集")
        }.shadow(radius: 4)
    }

    private var footer: some View {
        VStack(spacing: 6) {
            if session.ready, duration > 0 {
                HStack(spacing: 12) {
                    Text(clock(seconds))
                    Slider(value: $seconds, in: 0...duration, onEditingChanged: scrub)
                        .tint(.coral).accessibilityLabel("播放进度")
                    Text(clock(duration))
                }.font(.caption.monospacedDigit())
            }
            HStack(spacing: 6) {
                Menu {
                    Toggle("显示弹幕", isOn: $danmaku)
                    Divider()
                    Picker("字号", selection: $danmakuSize) {
                        Text("小").tag(15)
                        Text("中").tag(19)
                        Text("大").tag(24)
                    }
                    Picker("区域", selection: $danmakuArea) {
                        Text("顶部").tag(25)
                        Text("半屏").tag(50)
                        Text("全屏").tag(100)
                    }
                    Divider()
                    Button("更多弹幕设置…") { showingDanmakuSettings = true }
                } label: {
                    Label("弹幕", systemImage: danmaku ? "text.bubble.fill" : "text.bubble")
                        .foregroundStyle(danmaku ? Color.white : Color.secondary)
                }
                .accessibilityLabel("弹幕设置")
                .accessibilityValue(danmaku ? "已开启" : "已关闭")
                Spacer(minLength: 0)
                Menu {
                    Picker("清晰度", selection: $quality) {
                        Text("最高").tag(0)
                        ForEach(session.resolutions, id: \.self) { value in Text("\(String(value))p").tag(value) }
                    }
                } label: { Text(session.movie?.definition ?? "清晰度") }
                .accessibilityLabel("清晰度")
                Spacer(minLength: 0)
                Menu {
                    Picker("播放速度", selection: $rate) {
                        ForEach(PlaybackRate.allCases, id: \.rawValue) { value in Text(value.label).tag(value.rawValue) }
                    }
                } label: { Text(speed.label) }
                .accessibilityLabel("播放速度")
                Spacer(minLength: 0)
                Button("选集", systemImage: "square.grid.2x2") { choosingEpisode = true }
                    .disabled(session.episodes.isEmpty)
            }.font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
                .frame(minHeight: 44)
        }.padding(.horizontal, 22).padding(.bottom, 6)
    }

    private var episodeSheet: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 50), spacing: 9)], spacing: 10) {
                        ForEach(session.episodes, id: \.id) { episode in
                            let selected = episode.id == session.current?.id
                            Button {
                                choosingEpisode = false
                                if !selected || failure != nil { select(episode) }
                            } label: {
                                Text("\(episode.number)").font(.body.monospacedDigit())
                                    .frame(maxWidth: .infinity, minHeight: 44)
                                    .background(selected ? Color.coral : .white.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
                            }
                            .buttonStyle(.plain).disabled(!episode.playable).id(episode.id)
                            .accessibilityLabel("第 \(episode.number) 集")
                        }
                    }.padding()
                }.onAppear { if let id = session.current?.id { proxy.scrollTo(id, anchor: .center) } }
            }
            .navigationTitle("选集 · 共 \(session.episodes.count) 集").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("完成") { choosingEpisode = false } }
        }
        .presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
    }

    private func clock(_ value: Double) -> String {
        String(format: "%02d:%02d", Int(value) / 60, Int(value) % 60)
    }

    private func showControls() {
        controls = true
        hideToken = UUID()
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
            hideToken = UUID()
        } catch {
            if request == id && !Task.isCancelled && !(error is CancellationError) { fail(error) }
        }
    }

    private func fail(_ error: Error) {
        session.stop()
        failure = (error as? PlayerError)?.localizedDescription ?? "播放中断，请检查网络或尝试其他分集"
        showControls()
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
        showControls()
    }

    private func scrub(_ editing: Bool) {
        seeking = editing
        showControls()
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
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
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
            .navigationTitle("弹幕设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}

private struct PhoneVideoSurface: UIViewRepresentable {
    final class Surface: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
    }

    let player: AVPlayer
    func makeUIView(context: Context) -> Surface { Surface() }
    func updateUIView(_ view: Surface, context: Context) {
        guard let layer = view.layer as? AVPlayerLayer, layer.player !== player else { return }
        layer.videoGravity = .resizeAspect
        layer.player = player
    }
    static func dismantleUIView(_ view: Surface, coordinator: ()) {
        (view.layer as? AVPlayerLayer)?.player = nil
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
    let action: () -> Void
    @State private var offset: CGFloat = 0
    @State private var dismissing = false
    @State private var width: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .offset(x: offset)
            .simultaneousGesture(edgeGesture)
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.width
            } action: { newWidth in
                width = newWidth
            }
    }

    private var edgeGesture: some Gesture {
        DragGesture(minimumDistance: 8, coordinateSpace: .local)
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
    func phoneEdgeSwipeBack(action: @escaping () -> Void) -> some View {
        modifier(PhoneEdgeSwipeBackModifier(action: action))
    }
}
