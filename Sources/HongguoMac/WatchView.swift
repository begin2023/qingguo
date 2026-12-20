import SwiftUI
import Openhongguo
import AVKit

struct WatchView: View {
    let drama: Drama
    @Environment(WindowState.self) private var window
    @AppStorage("sidebar") private var showSidebar = true
    @ViewState private var mode = PictureMode.fit
    @Environment(Library.self) private var library
    @ViewState private var series: Series?
    @ViewState private var episodes: [Episode] = []
    @ViewState private var current: Episode?
    @ViewState private var player = AVPlayer()
    @ViewState private var movie: Movie?
    @ViewState private var download = 0.0
    @ViewState private var length = 0
    @ViewState private var failure: String?
    @ViewState private var request = UUID()
    @ViewState private var automatic = false
    @ViewState private var expanded = false
    @ViewState private var available: [Int] = []
    @ViewState private var resumePaused = false
    @AppStorage("quality") private var quality = Limits.quality
    @AppStorage("diskMB") private var disk = Limits.disk
    @AppStorage("autoplay") private var autoplay = true
    @AppStorage("playbackRate") private var playbackRate = PlaybackRate.normal.rawValue
    @AppStorage("volume") private var volume = 1.0
    @AppStorage("muted") private var muted = false

    @ViewState private var ended = false
    @ViewState private var ready = false
    @ViewState private var checkpoint = OnlinePlaybackCheckpoint()
    @ViewState private var upcoming: EpisodePreload?
    @AppStorage("preload") private var preload = true
    @ViewState private var buffering = false
    @ViewState private var lastProgress = ContinuousClock.now
    @ViewState private var lastPosition = 0.0
    @ViewState private var lastState: AVPlayer.TimeControlStatus?
    @ViewState private var showingHeaderQuality = false

    private var currentAvailableQuality: Int? {
        if quality <= 0 { return available.first }
        return available.first { $0 <= quality } ?? available.last
    }

    private var lowerQuality: Int? {
        guard let current = currentAvailableQuality else { return nil }
        return available.first { $0 < current }
    }

    private var previous: Episode? {
        guard let current else { return nil }
        return episodes.last { $0.number < current.number && $0.playable }
    }

    private var next: Episode? {
        guard let current else { return nil }
        return episodes.first { $0.number > current.number && $0.playable }
    }

    var body: some View {
        VStack(spacing: 0) {
            if !window.fullscreen { header }
            HStack(spacing: 0) {
                ZStack {
                    Color.black
                    NativeVideo(player: player, mode: mode).allowsHitTesting(false)
                    if let failure {
                        PlaybackFailure(message: failure, attempt: request, retry: { reload("retry") },
                                        lowerQuality: lowerQuality,
                                        switchQuality: { quality = $0 }, episodes: episodes, current: current,
                                        progress: library.progress(drama), select: select)
                    } else if let movie, ready {
                        let online = VideoControls.Online(seriesID: drama.id, preloadStatus: upcoming?.status ?? "",
                                                          definition: movie.definition, resolutions: available,
                                                          episodes: episodes, current: current,
                                                          progress: library.progress(drama), select: select,
                                                          resume: resumeTarget, quality: $quality)
                        VideoControls(player: player, attempt: request, automatic: automatic, online: online,
                                      previous: previous.map { episode in { select(episode) } },
                                      next: next.map { episode in { select(episode) } }, ended: $ended, mode: $mode,
                                      playbackRate: $playbackRate, volume: $volume, muted: $muted).id(request)
                        if buffering { ProgressView("正在缓冲").allowsHitTesting(false) }
                    } else {
                        PlaybackLoading(automatic: automatic) {
                            VStack(spacing: 16) {
                                ProgressView().controlSize(.small)
                                Text(current == nil ? "正在加载选集" : "正在准备第 \(current?.number ?? 1) 集")
                                if download > 0 {
                                    ProgressView(value: download).tint(.gray).frame(width: 208)
                                    Text("已缓存约 \(Int(download * Double(length))) 秒 · \(Int(download * 100))%")
                                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                }
                            }
                        }.id(request)
                    }
                }
                .environment(\.colorScheme, .dark)
                .clipShape(RoundedRectangle(cornerRadius: window.fullscreen ? 0 : 16))
                .overlay(alignment: .bottomTrailing) {
                    if window.fullscreen && !ready && (!automatic || failure != nil) {
                        Button { window.toggleFullscreen() } label: { Image(systemName: "arrow.down.right.and.arrow.up.left") }
                            .foregroundStyle(.white).help("退出全屏").padding(22)
                    }
                }
                if showSidebar && !window.fullscreen {
                    sidebar.padding(18).frame(width: 342)
                        .background(.primary.opacity(0.036), in: RoundedRectangle(cornerRadius: 18))
                        .padding(.leading, 16).transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }.padding([.horizontal, .bottom], window.fullscreen ? 0 : 24)
        }
        .ignoresSafeArea()
        .task {
            do { series = try await library.client.getSeries(drama.id) }
            catch { Diagnostics.record("series.failed", ["series": drama.id], error: error) }
        }
        .task(id: failure == nil ? request : nil) { [request] in
            if failure == nil { await play(attempt: request) }
        }
        .onChange(of: disk) { discardPreload() }
        .onChange(of: preload) { if !preload { discardPreload() } }
        .onChange(of: quality) {
            reload("quality", paused: ready && !ended && player.timeControlStatus == .paused)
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
        .onReceive(NotificationCenter.default.publisher(for: AVPlayerItem.didPlayToEndTimeNotification)) { notification in
            guard let item = notification.object as? AVPlayerItem, item === player.currentItem else { return }
            Diagnostics.record("player.ended", attempt: request)
            if let current {
                let duration = item.duration.seconds.isFinite ? item.duration.seconds : Double(length)
                library.markCompleted(drama, episode: current.number, duration: duration)
            }
            ended = true
            if autoplay, let next {
                Diagnostics.record("player.autoplay", attempt: request, ["next": String(next.number)])
                switchEpisode(to: next, automatically: true)
            } else if autoplay {
                playNextSeason(after: item)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVPlayerItem.failedToPlayToEndTimeNotification)) { notification in
            guard let item = notification.object as? AVPlayerItem, item === player.currentItem else { return }
            let error = notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
            fail(error ?? item.error ?? PlayerError.invalidVideo, stage: "interrupted")
        }
        .onReceive(NotificationCenter.default.publisher(for: AVPlayerItem.playbackStalledNotification)) { notification in
            guard let item = notification.object as? AVPlayerItem, item === player.currentItem else { return }
            Diagnostics.record("player.stalled", attempt: request, ["seconds": String(item.currentTime().seconds)])
        }
        .onReceive(NotificationCenter.default.publisher(for: AVPlayerItem.newErrorLogEntryNotification)) { notification in
            guard let item = notification.object as? AVPlayerItem, item === player.currentItem,
                  let event = item.errorLog()?.events.last else { return }
            Diagnostics.record("av.error", attempt: request, ["domain": event.errorDomain,
                "code": String(event.errorStatusCode), "message": event.errorComment ?? ""])
        }
        .onReceive(NotificationCenter.default.publisher(for: AVPlayerItem.newAccessLogEntryNotification)) { notification in
            guard let item = notification.object as? AVPlayerItem, item === player.currentItem,
                  let event = item.accessLog()?.events.last else { return }
            Diagnostics.record("av.access", attempt: request, ["bytes": String(event.numberOfBytesTransferred),
                "stalls": String(event.numberOfStalls), "bitrate": String(event.observedBitrate), "droppedFrames": String(event.numberOfDroppedVideoFrames)])
        }
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in monitor() }
        .task {
            for await _ in Timer.publish(every: 5, on: .main, in: .common).autoconnect().values {
                if player.timeControlStatus == .playing { save() }
            }
        }
        .onReceive(player.publisher(for: \.timeControlStatus, options: [.new]).receive(on: RunLoop.main)) { state in
            if state == .paused && player.timeControlStatus == .paused { save() }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVPlayerItem.timeJumpedNotification)
            .receive(on: RunLoop.main)) { event in
            guard let item = event.object as? AVPlayerItem, item === player.currentItem,
                  player.timeControlStatus == .paused else { return }
            save()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
            stop()
            Diagnostics.flush()
        }
        .onDisappear {
            stop()
            if library.autoplayStartFromBeginning == drama.id { library.autoplayStartFromBeginning = nil }
        }
    }

    private var header: some View {
        HStack(spacing: 14) {
            Button { library.selected = nil } label: {
                Image(systemName: "arrow.left").font(.system(size: 16, weight: .semibold))
                    .frame(width: 36, height: 36).background(.primary.opacity(0.065), in: Circle())
            }.buttonStyle(HoverStyle()).help("返回浏览页（Esc）").accessibilityLabel("返回")
            Text(drama.title).font(.system(size: 17, weight: .bold)).lineLimit(1)
            if let current {
                Text("第 \(current.number) 集").foregroundStyle(.secondary).fixedSize()
                    .padding(.horizontal, 10).padding(.vertical, 5).background(.primary.opacity(0.055), in: Capsule())
            }
            Spacer()
            if let series, series.isMultiSeason || !series.relatedAlbumId.isEmpty {
                SeasonMenu(seriesID: drama.id)
            }
            if movie == nil && !available.isEmpty {
                Button { showingHeaderQuality.toggle() } label: {
                    HStack(spacing: 4) {
                        Text(quality <= 0 ? "最高" : "\(quality)p")
                            .font(.system(size: 12, weight: .semibold).monospacedDigit())
                        Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold))
                    }
                    .padding(.horizontal, 10).frame(height: 34)
                    .background(.primary.opacity(0.06), in: Capsule())
                    .contentShape(Rectangle())
                }.buttonStyle(HoverStyle()).fixedSize().help("更换清晰度")
                    .popover(isPresented: $showingHeaderQuality, arrowEdge: .bottom) {
                        PlayerOptionPanel(
                            options: available,
                            selection: quality <= 0 ? available.first ?? 0 : quality,
                            title: { "\(String($0))p" },
                            help: { "切换到 \(String($0))p" }
                        ) { value in
                            showingHeaderQuality = false
                            quality = value
                        }
                        .padding(8)
                        .presentationBackground(.clear)
                        .preferredColorScheme(.dark)
                    }
                    .onDisappear { showingHeaderQuality = false }
            }
            SettingsLink { Image(systemName: "gearshape").font(.title3).frame(width: 32, height: 32) }
                .buttonStyle(HoverStyle()).help("播放与缓存设置")
            Button { withAnimation(.easeInOut(duration: 0.2)) { showSidebar.toggle() } } label: {
                Label(showSidebar ? "收起选集" : "展开选集", systemImage: "sidebar.right")
                    .font(.system(size: 13, weight: .medium)).padding(.horizontal, 12).frame(height: 34)
                    .background(.primary.opacity(0.06), in: Capsule())
            }.help(showSidebar ? "收起剧情和选集" : "展开剧情和选集")
        }
        .padding(.horizontal, 24).padding(.top, 22).frame(height: 82).background(WindowDragSurface())
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Cover(drama: drama).frame(width: 56, height: 76).clipShape(RoundedRectangle(cornerRadius: 9))
                VStack(alignment: .leading, spacing: 7) {
                    Text(drama.title).font(.system(size: 16, weight: .bold)).lineLimit(2)
                    Text(series?.subtitles.joined(separator: " · ") ?? drama.score).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                Bookmark(drama: drama)
            }
            let description = series?.description ?? drama.synopsis
            if !description.isEmpty {
                Button { expanded.toggle() } label: {
                    HStack(alignment: .bottom) {
                        Text(description).lineSpacing(4).lineLimit(expanded ? 10 : 3).multilineTextAlignment(.leading)
                        Image(systemName: expanded ? "chevron.up" : "chevron.down")
                    }.foregroundStyle(.secondary)
                }.help(expanded ? "收起剧情简介" : "展开剧情简介")
            }
            Divider()
            HStack {
                Text("选集").font(.title3.bold())
                Text("\(episodes.count) 集").font(.caption).foregroundStyle(.secondary)
                Spacer()
                HStack(spacing: 8) {
                    Text("自动连播").font(.caption).foregroundStyle(.secondary)
                    AppSwitch(isOn: $autoplay, label: "自动连播")
                }
            }
            EpisodePicker(episodes: episodes, current: current, progress: library.progress(drama), select: select)
        }
    }

    private func select(_ episode: Episode) {
        if episode.id != episodes.first(where: \.playable)?.id,
           library.autoplayStartFromBeginning == drama.id { library.autoplayStartFromBeginning = nil }
        if current?.id == episode.id {
            if failure != nil { reload("retry") }
            return
        }
        switchEpisode(to: episode, automatically: false)
    }

    private func playNextSeason(after item: AVPlayerItem) {
        let attempt = request
        Task {
            guard let album = try? await library.client.seasons(drama.id),
                  let next = album.nextPlayableSeason(after: drama.id),
                  request == attempt, ended, autoplay,
                  player.currentItem === item, library.selected?.id == drama.id else { return }
            library.rememberHistoryAlbum(album)
            library.autoplayStartFromBeginning = next.id
            library.selected = next
        }
    }

    private func switchEpisode(to episode: Episode, automatically: Bool) {
        reload("episode", keeping: episode.id)
        automatic = automatically
        current = episode
        available = []
    }

    private func reload(_ reason: String, paused: Bool = false, keeping episodeID: String? = nil) {
        let previousAttempt = request
        stop(keeping: episodeID)
        automatic = false
        failure = nil
        resumePaused = paused
        request = UUID()
        Diagnostics.record("playback.reload", attempt: request, ["previous": previousAttempt.uuidString, "reason": reason])
    }

    private func play(attempt: UUID) async {
        guard !Task.isCancelled, attempt == request else { return }
        let started = ContinuousClock.now
        lastProgress = started
        var stage = "episodes"
        Diagnostics.record("playback.start", attempt: attempt, ["series": drama.id, "quality": String(quality), "diskMB": String(disk)])
        do {
            let opening = current == nil
            let startFromBeginning = library.autoplayStartFromBeginning == drama.id &&
                (opening || current?.id == episodes.first(where: \.playable)?.id)
            if opening && startFromBeginning { automatic = true }
            if current == nil {
                let list = try await EpisodeList.all { cursor in
                    try await library.client.listEpisodes(drama.id, options: .init(cursor: cursor))
                }
                try check(attempt)
                episodes = list
                current = startFromBeginning ? episodes.first(where: \.playable) : library.resumeEpisode(in: episodes, for: drama)
                Diagnostics.record("episodes.loaded", attempt: attempt, ["count": String(episodes.count)])
            }
            guard let current else { throw PlayerError.unavailable }
            stage = "resolve"
            lastProgress = .now
            Diagnostics.record("playback.resolve", attempt: attempt, ["episode": current.id, "number": String(current.number)])
            var prepared: EpisodePreload.Prepared?
            if let preload = upcoming {
                upcoming = nil
                prepared = await preload.take()
                Diagnostics.record(prepared == nil ? "preload.fallback" : "preload.hit", attempt: attempt,
                                   ["preload": preload.attempt.uuidString])
            }
            let loaded: Movie
            if let prepared {
                available = prepared.resolutions
                length = prepared.duration
                loaded = prepared.movie
            } else {
                try check(attempt)
                let result = try await library.client.resolvePlayback(current.id)
                try check(attempt)
                available = result.playback.resolutions
                length = result.playback.durationSeconds
                stage = "load"
                lastProgress = .now
                Diagnostics.record("playback.resolved", attempt: attempt, ["available": String(describing: available), "duration": String(length)])
                loaded = try await Media.shared.load(result, quality: quality, budget: disk * Limits.mb, attempt: attempt) { fraction in
                    Task { @MainActor in
                        guard request == attempt, failure == nil, movie == nil else { return }
                        lastProgress = .now
                        download = fraction
                    }
                }
            }
            guard !Task.isCancelled, request == attempt, failure == nil else {
                loaded.removeTemporaryFile(attempt: attempt)
                throw CancellationError()
            }
            stage = "prepare"
            lastProgress = .now
            movie = loaded
            let item = AVPlayerItem(url: loaded.url)
            if player.status == .failed { player = AVPlayer() }
            player.replaceCurrentItem(with: item)
            while item.status == .unknown {
                try await Task.sleep(for: .milliseconds(25))
                try check(attempt)
            }
            guard item.status == .readyToPlay else { throw item.error ?? PlayerError.invalidVideo }
            let duration = item.duration.seconds.isFinite ? item.duration.seconds : Double(length)
            if opening, !startFromBeginning, let latest = library.resumeEpisode(in: episodes, for: drama), latest.id != current.id {
                switchEpisode(to: latest, automatically: false)
                return
            }
            let record = library.progress(drama)
            if !startFromBeginning, let record, record.episode == current.number, !record.completedEpisodes.contains(current.number),
               record.seconds > 1, record.seconds + 2 >= duration {
                library.markCompleted(drama, episode: current.number, duration: duration)
                if let next {
                    switchEpisode(to: next, automatically: true)
                    return
                }
            }
            if !startFromBeginning, let record, record.episode == current.number, !record.completedEpisodes.contains(current.number),
               record.seconds > 1, record.seconds + 2 < duration {
                stage = "resume"
                let completed = await player.seek(to: CMTime(seconds: record.seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
                try check(attempt)
                Diagnostics.record("player.resume", attempt: attempt, ["seconds": String(record.seconds), "completed": String(completed)])
            }
            ready = true
            if startFromBeginning, library.autoplayStartFromBeginning == drama.id { library.autoplayStartFromBeginning = nil }
            lastProgress = .now
            lastPosition = player.currentTime().seconds
            player.applyPlaybackRate(PlaybackRate.resolve(playbackRate))
            player.volume = Float(volume)
            player.isMuted = muted
            if !resumePaused { player.play() }
            Diagnostics.record("player.ready", attempt: attempt, ["elapsed": started.duration(to: .now).description,
                "duration": String(duration), "paused": String(resumePaused), "size": NSStringFromSize(item.presentationSize)])
            save()
        } catch {
            if Task.isCancelled || request != attempt || failure != nil {
                Diagnostics.record("playback.cancelled", attempt: attempt, ["stage": stage], error: error)
            } else { fail(error, stage: stage) }
        }
    }

    private func check(_ attempt: UUID) throws {
        try Task.checkCancellation()
        guard request == attempt, failure == nil else { throw CancellationError() }
    }

    private func monitor() {
        guard failure == nil else { return }
        if let item = player.currentItem, item.status == .failed || player.status == .failed {
            fail(item.error ?? player.error ?? PlayerError.invalidVideo, stage: "player")
            return
        }
        let now = ContinuousClock.now
        guard ready else {
            if now - lastProgress > .seconds(movie == nil ? 60 : 30) { fail(PlayerError.timeout, stage: "prepare") }
            return
        }
        let state = player.timeControlStatus
        let seconds = player.currentTime().seconds
        if preload, upcoming == nil, state == .playing, seconds >= 2, let next {
            upcoming = EpisodePreload(client: library.client, episode: next, quality: quality, disk: disk, parent: request)
        }
        if state != lastState {
            Diagnostics.record("player.state", attempt: request, ["state": String(state.rawValue), "seconds": String(seconds),
                "waiting": player.reasonForWaitingToPlay?.rawValue ?? ""])
            lastState = state
        }
        if state == .paused || ended || (seconds.isFinite && seconds != lastPosition) {
            lastProgress = now
            lastPosition = seconds
        }
        buffering = now - lastProgress > .seconds(2)
        if now - lastProgress > .seconds(30) { fail(PlayerError.stalled, stage: "buffering") }
    }

    private func fail(_ error: Error, stage: String) {
        guard failure == nil else { return }
        Diagnostics.record("playback.failed", attempt: request, ["stage": stage, "seconds": String(player.currentTime().seconds)], error: error)
        if ready, !ended, let current {
            let seconds = player.currentTime().seconds
            let position = seconds.isFinite && seconds > 0 ? seconds : lastPosition
            let duration = player.currentItem?.duration.seconds ?? Double(length)
            if position.isFinite && position > 0 {
                checkpoint.record(library, drama: drama, episode: current.number, seconds: position, duration: duration)
            }
            ready = false
        }
        stop()
        failure = PlaybackFailure.message(for: error)
    }

    private func resumeTarget() -> OnlinePlaybackCheckpoint.Resume? {
        checkpoint.resume(library, drama: drama, episodes: episodes, current: current, seconds: player.currentTime().seconds)
    }

    private func save() {
        guard ready, !ended, let current, let item = player.currentItem, item.status == .readyToPlay else { return }
        checkpoint.record(library, drama: drama, episode: current.number, seconds: player.currentTime().seconds,
                          duration: item.duration.seconds)
    }

    private func discardPreload() {
        upcoming?.discard()
        upcoming = nil
    }

    private func stop(keeping episodeID: String? = nil) {
        if let upcoming, upcoming.episode.id != episodeID || upcoming.quality != quality || upcoming.disk != disk {
            discardPreload()
        }
        save()
        checkpoint = OnlinePlaybackCheckpoint()
        if movie != nil { Diagnostics.record("player.stop", attempt: request, ["seconds": String(player.currentTime().seconds)]) }
        player.pause()
        player.currentItem?.cancelPendingSeeks()
        player.replaceCurrentItem(with: nil)
        movie?.removeTemporaryFile(attempt: request)
        movie = nil
        ready = false
        ended = false
        buffering = false
        lastPosition = 0
        lastState = nil
        download = 0
    }
}

struct NativeVideo: NSViewRepresentable {
    let player: AVPlayer
    let mode: PictureMode
    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .none
        attach(to: view)
        return view
    }
    func updateNSView(_ nsView: AVPlayerView, context: Context) {
        if nsView.player !== player { attach(to: nsView) }
        nsView.videoGravity = mode == .fit ? .resizeAspect : .resize
    }

    private func attach(to view: AVPlayerView) {
        // macOS defaults to false. AVPlayer releases the assertion on pause or end.
        player.preventsDisplaySleepDuringVideoPlayback = true
        view.player = player
    }
}
