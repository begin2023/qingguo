import AVFoundation
import Combine
import Observation
import SwiftUI

struct PhoneLANView: View {
    @State private var client = LANPhoneClient()
    @State private var code = ""
    @State private var playing: LANRemoteMedia?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                statusSection
                if !client.servers.isEmpty && client.state != .connected {
                    serverSection
                }
                switch client.state {
                case .found:
                    pairingSection
                case .awaitingApproval:
                    waitingSection
                case .connecting:
                    connectingSection
                case .connected:
                    librarySection
                case .unavailable(let message):
                    unavailableSection(message)
                case .idle, .searching:
                    if client.servers.isEmpty { searchingSection }
                }
                if let message = client.message, client.state != .unavailable(message) {
                    Label(message, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote).foregroundStyle(.orange)
                        .padding(.horizontal, 4)
                }
            }
            .padding(16)
        }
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
            }
        }
        .task { client.start() }
        .onDisappear { client.stop() }
        .fullScreenCover(item: $playing, onDismiss: { client.refresh() }) { media in
            LANRemotePlayer(client: client, media: media)
        }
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
        case .awaitingApproval, .connecting: "hourglass.circle.fill"
        case .unavailable: "wifi.exclamationmark"
        case .idle, .searching, .found: "wifi"
        }
    }

    private var statusColor: Color {
        switch client.state {
        case .connected: .green
        case .awaitingApproval, .connecting: .orange
        case .unavailable: .orange
        case .idle, .searching, .found: .coral
        }
    }

    private var statusTitle: String {
        switch client.state {
        case .idle: "正在准备搜索"
        case .searching: "正在查找同一局域网内的 Mac"
        case .found: "找到 Mac，等待配对"
        case .connecting: "正在连接 Mac"
        case .awaitingApproval: "请在 Mac 上确认配对"
        case .connected: "已连接到 \(client.selectedServer?.name ?? "Mac")"
        case .unavailable: "暂时无法连接"
        }
    }

    private var statusDetail: String {
        switch client.state {
        case .connected:
            "\(client.media.count) 个共享视频 · 仅限当前局域网"
        case .awaitingApproval:
            "在 Mac 果果的「局域网共享」中点击「允许」"
        case .unavailable:
            "检查电脑是否唤醒、果果是否打开并开启共享"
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
                Text("请先在 Mac 果果的「本地播放」中打开「局域网共享」，并添加至少一个共享文件夹或视频。")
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
            }
        }
    }

    private var pairingSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("首次连接").font(.headline)
            Text("输入 Mac 果果「局域网共享」中显示的 6 位配对码。配对成功后，这台手机会记住授权并自动连接。")
                .font(.footnote).foregroundStyle(.secondary)
            TextField("6 位配对码", text: $code)
                .keyboardType(.numberPad)
                .textContentType(.oneTimeCode)
                .font(.system(size: 26, weight: .bold, design: .monospaced))
                .multilineTextAlignment(.center)
                .padding(.vertical, 12)
                .background(Color.secondary.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
                .onChange(of: code) {
                    let filtered = String(code.filter(\.isNumber).prefix(6))
                    if filtered != code { code = filtered }
                }
            Button("连接这台 Mac") { client.pair(code: code) }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .frame(maxWidth: .infinity)
                .disabled(code.count != 6)
        }
        .padding(16)
        .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 16))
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
                Text("\(server.host):\(server.port)")
                    .font(.caption.monospacedDigit())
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

    private var waitingSection: some View {
        VStack(spacing: 14) {
            ProgressView().scaleEffect(1.2)
            Text("已把配对请求发送到 Mac").font(.headline)
            Text("请查看 Mac 果果窗口，在「局域网共享」里确认设备名称并点击「允许」。")
                .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Button("取消配对") { client.cancelPairing() }
                .buttonStyle(.bordered).buttonBorderShape(.capsule)
        }
        .frame(maxWidth: .infinity).padding(24)
        .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 16))
    }

    private var connectingSection: some View {
        VStack(spacing: 12) {
            ProgressView()
            Text("正在连接 Mac…").font(.subheadline).foregroundStyle(.secondary)
            Button("取消") { client.cancelPairing() }
                .buttonStyle(.bordered).buttonBorderShape(.capsule)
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

    private var librarySection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("共享的视频").font(.headline)
                Spacer()
                if client.isDiscovering {
                    ProgressView().controlSize(.small)
                }
            }
            if client.media.isEmpty {
                ContentUnavailableView(
                    "Mac 上没有共享视频",
                    systemImage: "folder.badge.questionmark",
                    description: Text("请在 Mac 果果的「局域网共享」中添加允许访问的文件夹或视频。")
                )
                .frame(maxWidth: .infinity, minHeight: 180)
            } else {
                LazyVStack(spacing: 10) {
                    ForEach(client.media) { media in
                        Button { playing = media } label: {
                            LANMediaRow(media: media, progress: client.progress(for: media.id))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .refreshable { client.refresh() }
    }
}

private struct LANMediaRow: View {
    let media: LANRemoteMedia
    let progress: LANRemoteProgress?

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
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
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

private struct LANRemotePlayer: View {
    let client: LANPhoneClient
    let media: LANRemoteMedia
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var player = AVPlayer()
    @State private var ready = false
    @State private var failed: String?
    @State private var playing = false
    @State private var seconds = 0.0
    @State private var duration = 0.0
    @State private var ended = false
    @State private var scrubbing = false
    @State private var resumeAfterScrub = false
    @State private var controlsVisible = true
    @State private var hideToken = UUID()
    @State private var saving = false
    @State private var lastSaved = Date()
    @State private var syncBlocked = false
    @State private var conflict: LANRemoteProgress?
    @State private var conflictSaving = false
    @State private var notice: String?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            LANVideoSurface(player: player).ignoresSafeArea().allowsHitTesting(false)
            if controlsVisible || conflict != nil || !ready || failed != nil {
                controls
                    .transition(.opacity)
            }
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
        .preferredColorScheme(.dark)
        .statusBarHidden(!controlsVisible && conflict == nil && ready)
        .task(id: hideToken) {
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            guard playing, !scrubbing, conflict == nil, failed == nil else { return }
            withAnimation(.easeOut(duration: 0.2)) { controlsVisible = false }
        }
        .onAppear { load() }
        .onDisappear {
            saveOnExit()
            player.pause()
            player.replaceCurrentItem(with: nil)
        }
        .onChange(of: phase) {
            if phase != .active {
                player.pause()
                save()
            }
        }
        .onReceive(Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()) { _ in
            tick()
        }
        .onReceive(player.publisher(for: \.timeControlStatus).receive(on: RunLoop.main)) { status in
            playing = status == .playing
            if playing { showControls() }
        }
        .onReceive(player.publisher(for: \.currentItem?.status).receive(on: RunLoop.main)) { status in
            guard let status else { return }
            if status == .failed {
                failed = player.currentItem?.error?.localizedDescription ?? "无法播放这个视频。"
                showControls()
            }
            if status == .readyToPlay, !ready, failed == nil {
                ready = true
                let total = player.currentItem?.duration.seconds ?? 0
                if total.isFinite, total > 0 { duration = total }
                if let record = client.progress(for: media.id), !record.completed,
                   record.seconds > 1, duration > 0, record.seconds + 5 < duration {
                    player.seek(to: CMTime(seconds: record.seconds, preferredTimescale: 600),
                                toleranceBefore: .zero, toleranceAfter: .zero)
                }
                player.applyPlaybackRate(.normal)
                if phase == .active && !syncBlocked { player.play() }
                showControls()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVPlayerItem.failedToPlayToEndTimeNotification)) { event in
            guard let item = event.object as? AVPlayerItem, item === player.currentItem else { return }
            failed = item.error?.localizedDescription ?? "播放中断，请检查局域网连接。"
            showControls()
        }
        .onReceive(NotificationCenter.default.publisher(for: AVPlayerItem.didPlayToEndTimeNotification)) { event in
            guard let item = event.object as? AVPlayerItem, item === player.currentItem else { return }
            ended = true
            playing = false
            seconds = duration
            save(completed: true)
            showControls()
        }
    }

    private var controls: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button { dismiss() } label: {
                    Image(systemName: "chevron.down").font(.title3.weight(.semibold))
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("关闭")
                VStack(alignment: .leading, spacing: 2) {
                    Text(media.name).font(.headline).lineLimit(1).truncationMode(.middle)
                    Text(ready ? (syncBlocked ? "进度冲突" : "来自 Mac · 局域网") : "正在连接视频")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            Spacer()
            Button { togglePlay() } label: {
                Image(systemName: ended ? "arrow.counterclockwise" : (playing ? "pause.fill" : "play.fill"))
                    .font(.title.weight(.semibold))
                    .frame(width: 66, height: 66)
                    .background(.black.opacity(0.42), in: Circle())
            }
            .disabled(!ready || syncBlocked)
            .accessibilityLabel(ended ? "重播" : (playing ? "暂停" : "播放"))
            Spacer()
            VStack(spacing: 8) {
                HStack(spacing: 10) {
                    Text(clock(seconds)).font(.caption.monospacedDigit()).frame(width: 42, alignment: .leading)
                    Slider(value: $seconds, in: 0...max(duration, 1), onEditingChanged: scrub)
                        .tint(.coral)
                        .disabled(!ready || duration <= 0 || syncBlocked)
                        .accessibilityLabel("播放进度")
                    Text(clock(duration)).font(.caption.monospacedDigit()).frame(width: 42, alignment: .trailing)
                }
                HStack {
                    Label("来自 Mac", systemImage: "wifi")
                    Spacer()
                    Text(media.relativePath).lineLimit(1).truncationMode(.middle)
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 10)
        }
        .background(
            LinearGradient(colors: [.black.opacity(0.75), .clear, .clear, .black.opacity(0.82)],
                           startPoint: .top, endPoint: .bottom)
            .ignoresSafeArea()
        )
        .contentShape(Rectangle())
        .onTapGesture { showControls() }
    }

    private func conflictCard(_ record: LANRemoteProgress) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "arrow.triangle.2.circlepath").font(.title2).foregroundStyle(.orange)
            Text("另一台设备更新了观看进度").font(.headline)
            Text("Mac 上的位置是 \(clock(record.seconds))。要使用哪一个位置继续？")
                .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
            HStack {
                Button("使用 Mac 进度") {
                    useRemote(record)
                }
                .buttonStyle(.bordered).disabled(conflictSaving)
                Button("保留手机进度") {
                    keepLocal(record)
                }
                .buttonStyle(.borderedProminent).tint(.coral).disabled(conflictSaving)
            }
        }
        .padding(20)
        .background(.black.opacity(0.86), in: RoundedRectangle(cornerRadius: 18))
        .padding(.horizontal, 24)
    }

    private func load() {
        ready = false
        failed = nil
        ended = false
        seconds = 0
        duration = 0
        syncBlocked = false
        conflict = nil
        notice = nil
        guard let url = client.streamURL(for: media), let authorization = client.authorizationHeader else {
            failed = "这台 Mac 的连接信息已失效，请返回重新连接。"
            return
        }
        let asset = AVURLAsset(url: url, options: [
            "AVURLAssetHTTPHeaderFieldsKey": ["Authorization": authorization]
        ])
        player.pause()
        player.replaceCurrentItem(with: AVPlayerItem(asset: asset))
        lastSaved = Date()
        showControls()
    }

    private func togglePlay() {
        if ended {
            ended = false
            player.seek(to: .zero)
            player.play()
        } else if playing {
            player.pause()
            save()
        } else if !syncBlocked {
            player.play()
        }
        showControls()
    }

    private func scrub(_ editing: Bool) {
        if editing {
            resumeAfterScrub = playing
            scrubbing = true
            player.pause()
        } else {
            scrubbing = false
            let target = CMTime(seconds: seconds, preferredTimescale: 600)
            player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero) { _ in
                if resumeAfterScrub && !syncBlocked { player.play() }
            }
            save()
        }
        showControls()
    }

    private func tick() {
        guard ready, let item = player.currentItem else { return }
        if player.status == .failed || item.status == .failed {
            failed = item.error?.localizedDescription ?? "播放中断，请检查局域网连接。"
            return
        }
        let position = player.currentTime().seconds
        let total = item.duration.seconds
        if !scrubbing, position.isFinite { seconds = max(0, position) }
        if total.isFinite, total > 0 { duration = total }
        if playing, Date().timeIntervalSince(lastSaved) >= 5 {
            save()
        }
    }

    private func save(completed: Bool = false) {
        guard ready, failed == nil, !syncBlocked, !saving, duration > 0 else { return }
        let position = completed ? duration : seconds
        let total = duration
        let mediaID = media.id
        saving = true
        lastSaved = Date()
        Task {
            let result = await client.saveProgress(
                mediaID: mediaID, seconds: position, duration: total, completed: completed
            )
            saving = false
            switch result {
            case .success:
                notice = nil
                if completed { ended = true }
            case .failure(.conflict(let current)):
                syncBlocked = true
                conflict = current
                player.pause()
                showControls()
            case .failure(.unauthorized):
                failed = LANClientError.unauthorized.localizedDescription
            case .failure(let error):
                notice = "暂时无法保存进度，播放不受影响。\(error.localizedDescription)"
            }
        }
    }

    private func saveOnExit() {
        guard ready, failed == nil, !syncBlocked, duration > 0 else { return }
        let position = ended ? duration : seconds
        let total = duration
        let mediaID = media.id
        Task {
            _ = await client.saveProgress(
                mediaID: mediaID, seconds: position, duration: total, completed: ended
            )
        }
    }

    private func useRemote(_ record: LANRemoteProgress) {
        client.adopt(record)
        syncBlocked = false
        conflict = nil
        seconds = record.seconds
        player.seek(to: CMTime(seconds: record.seconds, preferredTimescale: 600),
                    toleranceBefore: .zero, toleranceAfter: .zero)
        if phase == .active { player.play() }
        showControls()
    }

    private func keepLocal(_ record: LANRemoteProgress) {
        guard !conflictSaving else { return }
        conflictSaving = true
        let position = seconds
        let total = duration
        let completed = ended
        let mediaID = media.id
        Task {
            let result = await client.forceSaveProgress(
                mediaID: mediaID, seconds: position, duration: total,
                completed: completed, revision: record.revision
            )
            conflictSaving = false
            if case .success = result {
                syncBlocked = false
                conflict = nil
                if phase == .active && !completed { player.play() }
                showControls()
            } else if case .failure(let error) = result {
                clientMessage(error.localizedDescription)
            }
        }
    }

    private func clientMessage(_ text: String) {
        notice = text
    }

    private func showControls() {
        controlsVisible = true
        hideToken = UUID()
    }

    private func clock(_ value: Double) -> String {
        let total = max(0, Int(value.isFinite ? value : 0))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}

private struct LANVideoSurface: UIViewRepresentable {
    final class Surface: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
    }

    let player: AVPlayer

    func makeUIView(context: Context) -> Surface {
        Surface()
    }

    func updateUIView(_ view: Surface, context: Context) {
        guard let layer = view.layer as? AVPlayerLayer, layer.player !== player else { return }
        layer.videoGravity = .resizeAspect
        layer.player = player
    }

    static func dismantleUIView(_ view: Surface, coordinator: ()) {
        (view.layer as? AVPlayerLayer)?.player = nil
    }
}
