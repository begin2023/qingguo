import SwiftUI

struct LocalBrowser: View {
    let playlist: LocalPlaylist
    let openFiles: () -> Void
    let openFolder: () -> Void
    let isActive: Bool
    @ViewState private var confirmingClear = false

    var body: some View {
        VStack(spacing: 16) {
            if playlist.files.isEmpty {
                Spacer()
                if playlist.isLoading {
                    ProgressView("正在查找视频…")
                    Button("取消") { playlist.clear() }.buttonStyle(.appSecondary)
                } else {
                    Image(systemName: "film.stack").font(.system(size: 44)).foregroundStyle(.secondary)
                    if playlist.skipped {
                        Text("无法读取部分文件，请检查文件夹权限")
                    } else if playlist.folder != nil {
                        Text("这个文件夹中没有找到支持的视频")
                    } else {
                        Text("支持 MP4、MOV、M4V 等系统可播放的视频").foregroundStyle(.secondary)
                    }
                    importButtons
                }
                Spacer()
            } else {
                if confirmingClear {
                    HStack(spacing: 10) {
                        Text("确定清空本地播放列表？").font(.system(size: 14, weight: .semibold))
                        Spacer()
                        Button("取消") { confirmingClear = false }.buttonStyle(.appSecondary)
                        Button {
                            playlist.clear()
                            confirmingClear = false
                        } label: {
                            Text("清空").font(.system(size: 13, weight: .semibold))
                                .padding(.horizontal, 14).frame(height: 34)
                                .foregroundStyle(.white).background(Color.coral, in: Capsule())
                        }
                    }
                    .padding(.horizontal, 12)
                    .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12))
                } else {
                    HStack(spacing: 12) {
                        Text(playlist.folder?.lastPathComponent ?? "播放列表").font(.title3.bold()).lineLimit(1)
                        if playlist.isLoading {
                            ProgressView().controlSize(.small)
                                .help("正在更新视频列表")
                                .accessibilityLabel("正在更新视频列表")
                        }
                        Text("共 \(playlist.files.count) 个")
                            .foregroundStyle(.secondary).fixedSize()
                        Spacer()
                        if let index = playlist.lastPlayedIndex {
                            let completed = playlist.progress(for: playlist.files[index].url)?.completed == true
                            Button { playlist.current = index } label: {
                                Label(completed ? "重新播放" : "继续播放", systemImage: "play.fill")
                                    .font(.system(size: 13, weight: .semibold))
                                    .padding(.horizontal, 12).frame(height: 34)
                                    .foregroundStyle(.white).background(Color.coral, in: Capsule())
                            }.help(completed ? "从头播放上次的视频" : "继续播放上次的视频")
                        }
                        importButtons
                        Button { confirmingClear = true } label: {
                            Image(systemName: "xmark.circle.fill").font(.title3).foregroundStyle(.secondary)
                        }.help("清空播放列表")
                            .accessibilityLabel("清空播放列表")
                    }
                }
                LocalVideoList(playlist: playlist, loadsThumbnails: isActive)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 30).padding(.bottom, 24)
        .onChange(of: playlist.session) { confirmingClear = false }
    }

    private var importButtons: some View {
        HStack(spacing: 10) {
            Button(action: openFiles) {
                Label("打开视频", systemImage: "play.fill").padding(.horizontal, 16).frame(height: 36)
                    .foregroundStyle(.white).background(Color.coral, in: Capsule())
            }.help("打开一个或多个视频（⌘O）")
            Button(action: openFolder) {
                Label("打开文件夹", systemImage: "folder").padding(.horizontal, 16).frame(height: 36)
                    .background(.primary.opacity(0.07), in: Capsule())
            }.help("包含子文件夹（⇧⌘O）")
        }.font(.headline).fixedSize()
    }
}

struct LocalVideoList: View {
    let playlist: LocalPlaylist
    var loadsThumbnails = true
    var minimumCardWidth: CGFloat = 158

    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: minimumCardWidth), spacing: 14, alignment: .top)]
    }

    var body: some View {
        let currentID = playlist.current.flatMap { index in
            playlist.files.indices.contains(index) ? playlist.files[index].id : nil
        }
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 16) {
                        ForEach(playlist.files) { file in
                            card(file: file, active: file.id == currentID)
                                .id(file.id)
                        }
                    }
                    if playlist.skipped {
                        Text("已跳过无法读取的项目").foregroundStyle(.secondary)
                            .padding(.vertical, 6)
                    }
                }
            }
            .onChange(of: playlist.current, initial: true) {
                if let current = playlist.current, playlist.files.indices.contains(current) {
                    proxy.scrollTo(playlist.files[current].id, anchor: .center)
                }
            }
        }
    }

    private func card(file: LocalVideo, active: Bool) -> some View {
        let progress = playlist.progress(for: file.url)
        let status: String = {
            if progress?.completed == true { return "已看完" }
            if let progress, progress.seconds > 1 {
                return String(format: "看到 %02d:%02d", Int(progress.seconds) / 60, Int(progress.seconds) % 60)
            }
            return file.identity.size.formatted(.byteCount(style: .file))
        }()
        return Button {
            guard let index = playlist.files.firstIndex(where: { $0.id == file.id }) else { return }
            playlist.current = index
        } label: {
            VStack(alignment: .leading, spacing: 7) {
                LocalVideoThumbnail(video: file, active: active, progress: progress,
                                    loadsImage: loadsThumbnails)
                Text(file.url.lastPathComponent)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, minHeight: 34, alignment: .topLeading)
                Text(status)
                    .font(.caption)
                    .foregroundStyle(active ? Color.coral : Color.secondary)
                    .lineLimit(1)
            }
            .padding(8)
            .foregroundStyle(active ? Color.coral : Color.primary)
            .background(active ? Color.coral.opacity(0.11) : .clear, in: RoundedRectangle(cornerRadius: 12))
            .contentShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(HoverStyle())
        .help(file.url.path)
        .accessibilityLabel(file.url.lastPathComponent)
        .accessibilityValue(status)
    }
}
