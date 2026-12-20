import AVFoundation
import Combine
import Observation
import SwiftUI

struct PhoneLANView: View {
    private enum DeleteAlert: Identifiable {
        case confirm(LANRemoteMedia)
        case error(String)

        var id: String {
            switch self {
            case .confirm(let media): "confirm-\(media.id)"
            case .error(let message): "error-\(message)"
            }
        }
    }

    let client: LANPhoneClient
    @State private var playing: LANRemoteMedia?
    @State private var deleteAlert: DeleteAlert?
    @State private var deletingID: String?

    var body: some View {
        List {
            statusSection
                .phoneLANListRow()
            if !client.servers.isEmpty && client.state != .connected && !waitingForTrust {
                serverSection
                    .phoneLANListRow()
            }
            switch client.state {
            case .awaitingTrust(let confirmation):
                trustSection(confirmation)
                    .phoneLANListRow()
            case .connecting:
                connectingSection
                    .phoneLANListRow()
            case .connected:
                libraryHeader
                    .phoneLANListRow()
                if client.media.isEmpty {
                    emptyLibrary
                        .phoneLANListRow()
                } else {
                    ForEach(client.media) { media in
                        mediaRow(media)
                    }
                }
            case .unavailable(let message):
                unavailableSection(message)
                    .phoneLANListRow()
            case .idle, .searching:
                if client.servers.isEmpty {
                    searchingSection
                        .phoneLANListRow()
                }
            }
            if let message = client.message, client.state != .unavailable(message) {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote).foregroundStyle(.orange)
                    .padding(.horizontal, 4)
                    .phoneLANListRow()
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Color(.systemBackground))
        .refreshable {
            if client.state == .connected, deletingID == nil {
                client.refresh()
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("来自 Mac")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("刷新", systemImage: "arrow.clockwise") {
                    if client.state == .connected {
                        client.refresh()
                    } else {
                        client.retryDiscovery()
                    }
                }
                .accessibilityLabel("刷新局域网视频")
                .disabled(deletingID != nil || waitingForTrust)
            }
        }
        .task {
            #if DEBUG && targetEnvironment(simulator)
            if PhoneTestEnvironment.enabled,
               let value = ProcessInfo.processInfo.environment["GUOGUO_LAN_TEST_PORT"],
               let port = UInt16(value), port > 0 {
                client.start()
                return
            }
            #endif
            if PhoneTestEnvironment.lanEnabled {
                client.start()
                if client.state == .connected { client.refresh() }
            }
        }
        .phonePlayerCover(item: $playing, onDismiss: { client.refresh() }) { media in
            LANRemotePlayer(client: client, videos: client.media, first: media)
        }
        .alert(item: $deleteAlert) { alert in
            switch alert {
            case .confirm(let media):
                Alert(
                    title: Text("永久删除这个视频？"),
                    message: Text("“\(media.name)”将从 Mac 上彻底删除，不会进入废纸篓，删除后无法恢复。"),
                    primaryButton: .destructive(Text("永久删除")) {
                        delete(media)
                    },
                    secondaryButton: .cancel(Text("取消"))
                )
            case .error(let message):
                Alert(
                    title: Text("删除失败"),
                    message: Text(message),
                    dismissButton: .default(Text("知道了"))
                )
            }
        }
    }

    private var waitingForTrust: Bool {
        if case .awaitingTrust = client.state { return true }
        return false
    }

    private func trustSection(_ confirmation: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "macbook.and.iphone").font(.largeTitle).foregroundStyle(Color.coral)
            Text("在 Mac 上点「信任」").font(.headline)
            Text(confirmation).font(.system(size: 34, weight: .semibold, design: .rounded))
                .monospacedDigit().tracking(5).accessibilityIdentifier("lanConfirmation")
            Text("核对两端数字即可，无需输入。信任后会自动同步观看历史和收藏，并能播放或永久删除已共享的视频。")
                .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .padding(.horizontal, 16).padding(.vertical, 28).frame(maxWidth: .infinity)
    }

    private var statusSection: some View {
        HStack(spacing: 12) {
            Image(systemName: statusIcon)
                .font(.title2)
                .foregroundStyle(statusColor)
                .frame(width: 38, height: 38)
                .background(statusColor.opacity(0.12), in: Circle())
            VStack(alignment: .leading, spacing: 3) {
                Text(statusTitle).font(.headline)
                Text(statusDetail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 16))
    }

    private var statusIcon: String {
        switch client.state {
        case .connected: "wifi.circle.fill"
        case .connecting, .awaitingTrust: "hourglass.circle.fill"
        case .unavailable: "wifi.exclamationmark"
        case .idle, .searching: "wifi"
        }
    }

    private var statusColor: Color {
        switch client.state {
        case .connected: .green
        case .connecting, .awaitingTrust: .orange
        case .unavailable: .orange
        case .idle, .searching: .coral
        }
    }

    private var statusTitle: String {
        switch client.state {
        case .idle: "正在准备搜索"
        case .searching: client.servers.isEmpty ? "正在查找同一局域网内的 Mac" : "选择要连接的 Mac"
        case .connecting: "正在连接 Mac"
        case .awaitingTrust: "等待 Mac 确认"
        case .connected: "已连接到 \(client.selectedServer?.name ?? "Mac")"
        case .unavailable: "暂时无法连接"
        }
    }

    private var statusDetail: String {
        switch client.state {
        case .connected:
            if let lastSync = client.lastSync {
                "最近同步 \(lastSync.formatted(date: .omitted, time: .standard)) · \(client.media.count) 个共享视频"
            } else {
                "已连接 · \(client.media.count) 个共享视频"
            }
        case .awaitingTrust:
            client.selectedServer?.name ?? "首次连接需要信任"
        case .searching where !client.servers.isEmpty:
            "首次连接需在 Mac 上确认，以后自动同步"
        case .unavailable:
            "检查电脑是否唤醒、轻果是否打开并开启共享"
        default:
            "手机和 Mac 需要连接同一个 Wi-Fi 或局域网"
        }
    }

    private var searchingSection: some View {
        VStack(spacing: 12) {
            if client.isDiscovering || client.state == .searching {
                ProgressView()
                Text("正在搜索 Mac…").font(.subheadline).foregroundStyle(.secondary)
            } else {
                Image(systemName: "macbook.and.iphone").font(.largeTitle).foregroundStyle(.secondary)
                Text("没有发现 Mac").font(.headline)
                Text("请确认电脑已唤醒，且 Mac 轻果「本地播放」中的局域网共享已开启。")
                    .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                Button("重新搜索", systemImage: "arrow.clockwise") { client.retryDiscovery() }
                    .buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
            }
        }
        .frame(maxWidth: .infinity).padding(.vertical, 32).padding(.horizontal, 12)
    }

    private var serverSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("附近的 Mac").font(.headline)
            ForEach(client.servers) { server in
                Button {
                    client.select(server)
                } label: {
                    serverRow(server)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("lanServerRow")
            }
        }
    }

    private func serverRow(_ server: LANRemoteServer) -> some View {
        let selected = server.id == client.selectedServerID
        return HStack(spacing: 12) {
            Image(systemName: "laptopcomputer")
                .font(.title3)
                .foregroundStyle(Color.coral)
            VStack(alignment: .leading, spacing: 2) {
                Text(server.name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                Text("轻点连接 · 首次需在 Mac 上信任")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if selected {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            }
        }
        .padding(12)
        .background(
            selected ? Color.coral.opacity(0.10) : Color.secondary.opacity(0.07),
            in: RoundedRectangle(cornerRadius: 14)
        )
    }

    private var connectingSection: some View {
        VStack(spacing: 12) {
            ProgressView()
            Text("正在连接 Mac…").font(.subheadline).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity).padding(28)
    }

    private func unavailableSection(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("连接中断", systemImage: "wifi.exclamationmark")
                .font(.headline).foregroundStyle(.orange)
            Text(message).font(.footnote).foregroundStyle(.secondary)
            HStack {
                Button("重试", systemImage: "arrow.clockwise") {
                    if client.selectedServer != nil {
                        client.connectToSelected()
                    } else {
                        client.retryDiscovery()
                    }
                }
                .buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
                Button("重新搜索") { client.retryDiscovery() }
                    .buttonStyle(.bordered).buttonBorderShape(.capsule)
            }
        }
        .padding(16)
        .background(Color.orange.opacity(0.09), in: RoundedRectangle(cornerRadius: 16))
    }

    private var libraryHeader: some View {
        HStack {
            Text("共享的视频").font(.headline)
            Spacer()
            if !client.media.isEmpty {
                Text("左滑可永久删除 Mac 原文件").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var emptyLibrary: some View {
        ContentUnavailableView(
            "Mac 上没有共享视频",
            systemImage: "folder.badge.questionmark",
            description: Text("无需添加视频也能同步历史和收藏。要播放本地视频，请在 Mac 端「共享」中添加。")
        )
        .frame(maxWidth: .infinity, minHeight: 180)
    }

    private func mediaRow(_ media: LANRemoteMedia) -> some View {
        Button {
            guard deletingID == nil else { return }
            playing = media
        } label: {
            LANMediaRow(
                media: media,
                progress: client.progress(for: media.id),
                isDeleting: deletingID == media.id
            )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("lanMediaRow")
        .accessibilityHint("左滑可以永久删除 Mac 上的原文件")
        .accessibilityValue(deletingID == media.id ? "正在删除" : "")
        .disabled(deletingID == media.id)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                guard deletingID == nil else { return }
                deleteAlert = .confirm(media)
            } label: {
                Label("删除", systemImage: "trash")
            }
            .tint(.red)
            .disabled(deletingID != nil)
            .accessibilityIdentifier("lanDeleteAction")
        }
        .phoneLANListRow()
    }

    private func delete(_ media: LANRemoteMedia) {
        guard deletingID == nil else { return }
        deleteAlert = nil
        deletingID = media.id
        Task { @MainActor in
            let result = await client.deleteMedia(media)
            deletingID = nil
            if case .failure(let error) = result {
                deleteAlert = .error(error.localizedDescription)
            }
        }
    }
}

private struct LANMediaRow: View {
    let media: LANRemoteMedia
    let progress: LANRemoteProgress?
    let isDeleting: Bool

    var body: some View {
        HStack(spacing: 13) {
            ZStack {
                RoundedRectangle(cornerRadius: 10).fill(Color.coral.opacity(0.10))
                Image(systemName: "play.rectangle.fill")
                    .font(.title2).foregroundStyle(Color.coral)
            }
            .frame(width: 64, height: 48)
            VStack(alignment: .leading, spacing: 5) {
                Text(media.name).font(.subheadline.weight(.semibold))
                    .lineLimit(2).truncationMode(.middle).foregroundStyle(.primary)
                if let folder = folderName {
                    Text(folder).font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                }
                if let progress, progress.duration > 0 {
                    ProgressView(value: min(1, max(0, progress.seconds / progress.duration)))
                        .tint(.coral)
                    Text(progress.completed ? "已看完" : "继续观看 \(clock(progress.seconds))")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text(ByteCountFormatter.string(fromByteCount: media.size, countStyle: .file))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            if isDeleting {
                ProgressView()
                    .controlSize(.small)
                    .tint(.coral)
                    .accessibilityLabel("正在删除")
            } else {
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
            }
        }
        .padding(12)
        .background(Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 14))
    }

    private var folderName: String? {
        let parent = (media.relativePath as NSString).deletingLastPathComponent
        return parent.isEmpty ? nil : parent
    }

    private func clock(_ seconds: Double) -> String {
        let value = max(0, Int(seconds))
        return String(format: "%02d:%02d", value / 60, value % 60)
    }
}

private extension View {
    func phoneLANListRow() -> some View {
        listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
    }
}

private struct LANRemotePlayer: View {
    let client: LANPhoneClient
    private let videos: [LANRemoteMedia]
    @State private var index: Int
    @Environment(\.scenePhase) private var phase
    @State private var player = AVPlayer()
    @State private var ready = false
    @State private var failed: String?
    @State private var seconds = 0.0
    @State private var duration = 0.0
    @State private var ended = false
    @State private var scrubbing = false
    @State private var resumeAfterScrub = false
    @State private var panel: PhonePlayerPanel?
    @AppStorage("playbackRate", store: PhoneTestEnvironment.store) private var rate = 1.0
    @State private var playbackPosition: LANPlaybackPosition?
    @State private var lastHeartbeat: Date?
    @State private var lastSaved = Date()
    @State private var conflict: LANRemoteProgress?
    @State private var conflictSaving = false
    @State private var notice: String?
    @State private var requestToken = UUID()
    @State private var interruption = PhonePlaybackInterruption()
    @State private var isSceneActive = true

    init(client: LANPhoneClient, videos: [LANRemoteMedia], first: LANRemoteMedia) {
        self.client = client
        if let index = videos.firstIndex(where: { $0.id == first.id }) {
            self.videos = videos
            _index = State(initialValue: index)
        } else {
            self.videos = [first]
            _index = State(initialValue: 0)
        }
    }

    private var media: LANRemoteMedia { videos[index] }
    private var multipleVideos: Bool { videos.count > 1 }
    private var syncBlocked: Bool { conflict != nil }

    var body: some View {
        PhonePlayerStage(
            player: player, title: media.name,
            subtitle: ready
                ? (syncBlocked ? "进度冲突"
                    : multipleVideos ? "来自 Mac · \(index + 1) / \(videos.count)" : "来自 Mac · 局域网")
                : "正在连接视频",
            closeLabel: "关闭", ready: ready && !syncBlocked && failed == nil, ended: ended,
            showsCloseFallback: failed != nil || syncBlocked, transitionID: requestToken,
            seconds: $seconds, duration: duration, panel: $panel,
            togglePlay: togglePlay, scrub: scrub,
            previous: multipleVideos ? PhonePlayerStep(label: "上一个", enabled: index > 0) {
                jump(to: index - 1)
            } : nil,
            next: multipleVideos ? PhonePlayerStep(label: "下一个", enabled: index + 1 < videos.count) {
                jump(to: index + 1)
            } : nil,
            toolsWidth: multipleVideos ? 260 : 116
        ) {
            EmptyView()
        } header: {
            EmptyView()
        } tools: {
            if multipleVideos {
                PhonePlayerTool(title: "选集", symbol: "list.bullet") { panel = .episodes(videos.count) }
                    .accessibilityLabel("选集 \(index + 1) / \(videos.count)")
                    .accessibilityIdentifier("lanPlaylist")
            }
        } panelContent: {
            if multipleVideos {
                ScrollViewReader { proxy in
                    List(Array(videos.enumerated()), id: \.element.id) { offset, entry in
                        Button {
                            panel = nil
                            if offset != index { jump(to: offset) }
                        } label: {
                            HStack {
                                Text(entry.name).lineLimit(2).truncationMode(.middle)
                                Spacer()
                                if offset == index {
                                    Image(systemName: "speaker.wave.2.fill")
                                        .foregroundStyle(Color.coral)
                                }
                            }.contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .id(offset)
                        .accessibilityIdentifier("remoteQueueButton")
                    }
                    .onAppear { proxy.scrollTo(index, anchor: .center) }
                }
            }
        }
        .overlay {
            if let failed {
                VStack(spacing: 14) {
                    Image(systemName: "exclamationmark.triangle").font(.largeTitle)
                    Text(failed).font(.callout).multilineTextAlignment(.center)
                    Button("重试", systemImage: "arrow.clockwise") { load() }
                        .buttonStyle(.borderedProminent).tint(.coral)
                }
                .padding(24)
                .background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 18))
                .padding(.horizontal, 24)
            }
            if let conflict {
                conflictCard(conflict)
            }
            if let notice, failed == nil, conflict == nil {
                VStack {
                    Label(notice, systemImage: "exclamationmark.circle")
                        .font(.caption)
                        .padding(.horizontal, 12).padding(.vertical, 7)
                        .background(.black.opacity(0.72), in: Capsule())
                        .padding(.top, 62)
                    Spacer()
                }
                .allowsHitTesting(false)
            }
        }
        .foregroundStyle(.white)
        .onAppear { isSceneActive = phase == .active }
        .task(id: requestToken) { await preparePlayback(requestToken) }
        .onDisappear {
            updatePlayback(false)
            save(completed: ended)
            ready = false
            interruption.reset()
            player.pause()
            player.replaceCurrentItem(with: nil)
        }
        .onChange(of: phase) {
            switch phase {
            case .active:
                isSceneActive = true
                guard interruption.sceneChanged(to: .active), ready, failed == nil, !ended, !syncBlocked,
                      player.currentItem?.status == .readyToPlay else { return }
                player.applyPlaybackRate(PlaybackRate.resolve(rate))
                player.play()
                interruption.observePlayback(true, whileActive: true)
            case .inactive:
                isSceneActive = false
                _ = interruption.sceneChanged(to: .inactive)
                updatePlayback(false)
                if player.timeControlStatus != .paused {
                    player.pause()
                    save()
                }
            case .background:
                isSceneActive = false
                _ = interruption.sceneChanged(to: .background)
                updatePlayback(false)
                player.pause()
                save()
            @unknown default:
                isSceneActive = false
                _ = interruption.sceneChanged(to: .background)
                updatePlayback(false)
                player.pause()
                save()
            }
        }
        .onReceive(Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()) { _ in
            tick()
        }
        .onReceive(player.publisher(for: \.timeControlStatus).receive(on: RunLoop.main)) { _ in
            if player.timeControlStatus == .playing {
                interruption.observePlayback(true, whileActive: isSceneActive)
            }
            updatePlayback(player.timeControlStatus == .playing)
        }
        .onReceive(player.publisher(for: \.currentItem?.status).receive(on: RunLoop.main)) { status in
            guard let status, status == player.currentItem?.status else { return }
            if status == .failed {
                failed = player.currentItem?.error?.localizedDescription ?? "无法播放这个视频。"
                interruption.reset()
            }
            if status == .readyToPlay { startIfReady() }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVPlayerItem.failedToPlayToEndTimeNotification)) { event in
            guard let item = event.object as? AVPlayerItem, item === player.currentItem else { return }
            failed = item.error?.localizedDescription ?? "播放中断，请检查局域网连接。"
        }
        .onReceive(NotificationCenter.default.publisher(for: AVPlayerItem.didPlayToEndTimeNotification)) { event in
            guard let item = event.object as? AVPlayerItem, item === player.currentItem else { return }
            ended = true
            seconds = duration
            interruption.reset()
            save(completed: true)
        }
    }

    private func conflictCard(_ record: LANRemoteProgress) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "arrow.triangle.2.circlepath").font(.title2).foregroundStyle(.orange)
            Text("另一台设备更新了观看进度").font(.headline)
            Text("Mac 上的位置是 \(clock(record.seconds))。要使用哪一个位置继续？")
                .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
            if let notice {
                Text(notice).font(.footnote).foregroundStyle(.orange)
            }
            HStack {
                Button("使用 Mac 进度") {
                    useRemote(record)
                }
                .buttonStyle(.bordered).disabled(conflictSaving)
                Button("保留手机进度") {
                    save(completed: ended, replacing: record)
                }
                .buttonStyle(.borderedProminent).tint(.coral).disabled(conflictSaving)
            }
        }
        .padding(20)
        .background(.black.opacity(0.86), in: RoundedRectangle(cornerRadius: 18))
        .padding(.horizontal, 24)
    }

    private func load() {
        updatePlayback(false)
        player.pause()
        player.replaceCurrentItem(with: nil)
        requestToken = UUID()
        ready = false
        failed = nil
        ended = false
        seconds = 0
        duration = 0
        scrubbing = false
        resumeAfterScrub = false
        playbackPosition = nil
        conflictSaving = false
        conflict = nil
        notice = nil
        interruption.reset()
        interruption.observePlayback(true, whileActive: isSceneActive)
    }

    private func preparePlayback(_ token: UUID) async {
        guard let url = client.streamURL(for: media), let authorization = client.authorizationHeader else {
            failed = "这台 Mac 的连接信息已失效，请返回重新连接。"
            interruption.reset()
            return
        }
        #if DEBUG
        player.isMuted = ProcessInfo.processInfo.arguments.contains("-GuoguoMuted")
        #endif
        interruption.observePlayback(true, whileActive: isSceneActive)
        let asset = AVURLAsset(url: url, options: [
            "AVURLAssetHTTPHeaderFieldsKey": ["Authorization": authorization]
        ])
        player.replaceCurrentItem(with: AVPlayerItem(asset: asset))
        do {
            let position = try await client.playbackPosition(for: media.id)
            guard requestToken == token, !Task.isCancelled else { return }
            playbackPosition = position
            startIfReady()
        } catch {
            guard requestToken == token, !Task.isCancelled else { return }
            failed = "无法获取最新进度，请检查 Mac 连接后重试。"
            interruption.reset()
        }
    }

    private func startIfReady() {
        guard let playbackPosition, let item = player.currentItem, item.status == .readyToPlay,
              !ready, failed == nil else { return }
        ready = true
        let total = item.duration.seconds
        if total.isFinite, total > 0 { duration = total }
        if let record = playbackPosition.record, !record.completed,
           record.seconds > 1, record.seconds + 5 < duration {
            seconds = record.seconds
            player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600),
                        toleranceBefore: .zero, toleranceAfter: .zero)
        }
        player.applyPlaybackRate(PlaybackRate.resolve(rate))
        lastSaved = Date()
        if isSceneActive {
            player.play()
            interruption.observePlayback(true, whileActive: true)
        }
    }

    private func jump(to target: Int) {
        guard videos.indices.contains(target) else { return }
        save(completed: ended)
        index = target
        load()
    }

    private func togglePlay() {
        if ended {
            ended = false
            player.seek(to: .zero)
            player.play()
            interruption.observePlayback(true, whileActive: isSceneActive)
        } else if player.timeControlStatus != .paused {
            player.pause()
            interruption.observePlayback(false, whileActive: isSceneActive)
            save()
        } else if ready, !syncBlocked, let position = playbackPosition {
            let item = player.currentItem
            let pausedAt = player.currentTime()
            Task {
                let latest = try? await client.playbackPosition(for: position.mediaID)
                guard ready, player.currentItem === item, player.timeControlStatus == .paused,
                      isSceneActive, !scrubbing, !syncBlocked, player.currentTime() == pausedAt else { return }
                if latest?.serverID == position.serverID, let record = latest?.record,
                   record.revision > (position.record?.revision ?? 0) {
                    useRemote(record)
                } else {
                    player.play()
                    interruption.observePlayback(true, whileActive: isSceneActive)
                }
            }
        }
    }

    private func scrub(_ editing: Bool) {
        if editing {
            resumeAfterScrub = player.timeControlStatus != .paused
            scrubbing = true
            player.pause()
        } else {
            scrubbing = false
            ended = false
            let item = player.currentItem
            let target = CMTime(seconds: seconds, preferredTimescale: 600)
            player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero) { finished in
                Task { @MainActor in
                    guard finished, item === player.currentItem, isSceneActive,
                          resumeAfterScrub, !scrubbing, !syncBlocked else { return }
                    player.play()
                }
            }
            save(seekTarget: seconds)
        }
    }

    private func updatePlayback(_ playing: Bool) {
        guard let playbackPosition else { return }
        if playing, ready, isSceneActive, failed == nil, !ended {
            if let lastHeartbeat, Date().timeIntervalSince(lastHeartbeat) < 15 { return }
            lastHeartbeat = Date()
            client.reportPlayback(playbackPosition, playing: true)
        } else if lastHeartbeat != nil {
            lastHeartbeat = nil
            client.reportPlayback(playbackPosition, playing: false)
        }
    }

    private func tick() {
        guard ready, let item = player.currentItem else { return }
        updatePlayback(player.timeControlStatus == .playing)
        if player.status == .failed || item.status == .failed {
            failed = item.error?.localizedDescription ?? "播放中断，请检查局域网连接。"
            return
        }
        let position = player.currentTime().seconds
        let total = item.duration.seconds
        if !scrubbing, position.isFinite { seconds = max(0, position) }
        if total.isFinite, total > 0 { duration = total }
        if player.timeControlStatus == .playing, Date().timeIntervalSince(lastSaved) >= 5 {
            save()
        }
    }

    private func save(completed: Bool = false, replacing record: LANRemoteProgress? = nil, seekTarget: Double? = nil) {
        guard ready, let playbackPosition, failed == nil, !conflictSaving, duration > 0,
              !syncBlocked || record != nil else { return }
        let token = requestToken
        conflictSaving = record != nil
        lastSaved = Date()
        let position = seekTarget ?? player.currentTime().seconds
        let write = client.saveProgress(
            playbackPosition, seconds: completed ? duration : (position.isFinite ? max(0, position) : seconds),
            duration: duration, completed: completed, replacing: record
        )
        Task {
            let result = await write.value
            guard token == requestToken, ready else { return }
            conflictSaving = false
            switch result {
            case .success:
                notice = nil
                if record != nil {
                    conflict = nil
                    if isSceneActive && !completed { player.play() }
                }
            case .failure(.conflict(let current)):
                panel = nil
                notice = nil
                conflict = current
                player.pause()
            case .failure(.unauthorized):
                conflict = nil
                failed = LANClientError.unauthorized.localizedDescription
            case .failure(let error):
                notice = "暂时无法保存进度。\(error.localizedDescription)"
            }
        }
    }

    private func useRemote(_ record: LANRemoteProgress) {
        playbackPosition?.record = record
        conflict = nil
        notice = nil
        lastSaved = Date()
        ended = record.completed
        seconds = record.seconds
        player.seek(to: CMTime(seconds: record.seconds, preferredTimescale: 600),
                    toleranceBefore: .zero, toleranceAfter: .zero)
        if isSceneActive && !ended { player.play() }
    }

    private func clock(_ value: Double) -> String {
        let total = max(0, Int(value.isFinite ? value : 0))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}
