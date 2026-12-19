import AppKit
import SwiftUI

struct LocalBrowser: View {
    let playlist: LocalPlaylist
    let openFiles: () -> Void
    let openFolder: () -> Void
    let query: String
    let sortOrder: LocalSortOrder
    let onSortChange: (LocalSortOrder) -> Void
    let isActive: Bool
    let lanShare: LANShareModel
    let deleteVideo: (LocalVideo) throws -> Void
    @ViewState private var confirmingClear = false

    private var displayedFiles: [LocalVideo] {
        playlist.files(matching: query, sortedBy: sortOrder)
    }

    var body: some View {
        let files = displayedFiles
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
                        Text(query.isEmpty ? "共 \(playlist.files.count) 个" : "找到 \(files.count) 个")
                            .foregroundStyle(.secondary).fixedSize()
                        Button { playlist.refresh() } label: {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 13, weight: .semibold))
                                .frame(width: 34, height: 34)
                                .background(.primary.opacity(0.07), in: Circle())
                        }
                        .disabled(playlist.folder == nil || playlist.isLoading || !isActive)
                        .help("刷新文件夹（⌘R）")
                        .accessibilityLabel("刷新文件夹")
                        .keyboardShortcut("r", modifiers: .command)
                        Spacer()
                        sortMenu
                        if let index = playlist.lastPlayedIndex {
                            let completed = playlist.progress(for: playlist.files[index].url)?.completed == true
                            Button { playlist.current = index } label: {
                                Label(completed ? "重新播放" : "继续播放", systemImage: "play.fill")
                                    .font(.system(size: 13, weight: .semibold))
                                    .padding(.horizontal, 12).frame(height: 34)
                                    .foregroundStyle(.white).background(Color.coral, in: Capsule())
                            }.help(completed ? "从头播放上次的视频" : "继续播放上次的视频")
                        }
                        openMenu
                        LANShareButton(model: lanShare)
                        Button { confirmingClear = true } label: {
                            Image(systemName: "xmark.circle.fill").font(.title3).foregroundStyle(.secondary)
                        }.help("清空播放列表")
                            .accessibilityLabel("清空播放列表")
                    }
                }
                if files.isEmpty {
                    ContentUnavailableView(
                        "没有找到匹配的视频",
                        systemImage: "magnifyingglass",
                        description: Text("试试文件名或子文件夹名")
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    LocalVideoList(
                        playlist: playlist,
                        files: files,
                        loadsThumbnails: isActive,
                        deleteVideo: deleteVideo
                    )
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 30).padding(.bottom, 24)
        .onChange(of: playlist.session) { confirmingClear = false }
    }

    private var sortMenu: some View {
        Menu {
            ForEach(LocalSortOrder.allCases) { order in
                Button {
                    onSortChange(order)
                } label: {
                    if order == sortOrder {
                        Label(order.label, systemImage: "checkmark")
                    } else {
                        Text(order.label)
                    }
                }
            }
        } label: {
            Label(sortOrder.label, systemImage: "arrow.up.arrow.down")
                .font(.system(size: 13, weight: .semibold))
                .padding(.horizontal, 11).frame(height: 34)
                .background(.primary.opacity(0.07), in: Capsule())
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("排序方式")
        .accessibilityLabel("排序方式：\(sortOrder.label)")
    }

    private var openMenu: some View {
        Menu {
            Button(action: openFiles) { Label("打开视频…", systemImage: "play.fill") }
            Button(action: openFolder) { Label("打开文件夹…", systemImage: "folder") }
        } label: {
            Label("打开", systemImage: "plus")
                .font(.system(size: 13, weight: .semibold))
                .padding(.horizontal, 11).frame(height: 34)
                .background(.primary.opacity(0.07), in: Capsule())
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("打开视频或文件夹")
        .accessibilityLabel("打开视频或文件夹")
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
            LANShareButton(model: lanShare)
        }.font(.headline).fixedSize()
    }
}

struct LocalVideoList: View {
    let playlist: LocalPlaylist
    var files: [LocalVideo]? = nil
    var loadsThumbnails = true
    var minimumCardWidth: CGFloat = 158
    var deleteVideo: ((LocalVideo) throws -> Void)? = nil
    @ViewState private var deletePrompt: LocalDeletePrompt?
    @ViewState private var hoveredID: String?

    private enum LocalDeletePrompt: Identifiable {
        case confirm(LocalVideo)
        case error(String)

        var id: String {
            switch self {
            case .confirm(let video): "confirm-\(video.id)"
            case .error(let message): "error-\(message)"
            }
        }
    }

    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: minimumCardWidth), spacing: 14, alignment: .top)]
    }
    private var visibleFiles: [LocalVideo] { files ?? playlist.files }

    private func fallbackStatus(for file: LocalVideo) -> String {
        let parent = (playlist.relativePath(for: file) as NSString).deletingLastPathComponent
        if !parent.isEmpty { return parent }
        return file.identity.size.formatted(.byteCount(style: .file))
    }

    private func displayName(for file: LocalVideo) -> String {
        file.url.lastPathComponent.replacingOccurrences(of: "_", with: " ")
    }

    var body: some View {
        let currentID = playlist.current.flatMap { index in
            playlist.files.indices.contains(index) ? playlist.files[index].id : nil
        }
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 16) {
                        ForEach(visibleFiles) { file in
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
                    let target = playlist.files[current].id
                    if visibleFiles.contains(where: { $0.id == target }) {
                        proxy.scrollTo(target, anchor: .center)
                    }
                }
            }
        }
        .alert(item: $deletePrompt) { prompt in
            switch prompt {
            case .confirm(let video):
                Alert(
                    title: Text("永久删除这个视频？"),
                    message: Text("“\(displayName(for: video))”将从 Mac 上彻底删除，不会进入废纸篓，删除后无法恢复。"),
                    primaryButton: .destructive(Text("永久删除")) {
                        delete(video)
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

    private func card(file: LocalVideo, active: Bool) -> some View {
        let progress = playlist.progress(for: file.url)
        let status: String = {
            if progress?.completed == true { return "已看完" }
            if let progress, progress.seconds > 1 {
                return String(format: "看到 %02d:%02d", Int(progress.seconds) / 60, Int(progress.seconds) % 60)
            }
            return fallbackStatus(for: file)
        }()
        return ZStack(alignment: .topTrailing) {
            Button {
                guard let index = playlist.files.firstIndex(where: { $0.id == file.id }) else { return }
                playlist.current = index
            } label: {
                VStack(alignment: .leading, spacing: 7) {
                    LocalVideoThumbnail(video: file, active: active, progress: progress,
                                        loadsImage: loadsThumbnails)
                    Text(displayName(for: file))
                        .font(.system(size: 12.5, weight: .semibold))
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, minHeight: 34, alignment: .topLeading)
                    Text(status)
                        .font(.caption)
                        .foregroundStyle(active ? Color.coral : Color.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .foregroundStyle(active ? Color.coral : Color.primary)
                .background(active ? Color.coral.opacity(0.11) : .clear, in: RoundedRectangle(cornerRadius: 12))
                .contentShape(RoundedRectangle(cornerRadius: 12))
            }
            .buttonStyle(HoverStyle())
            .accessibilityLabel(file.url.lastPathComponent)
            .accessibilityValue(status)

            if deleteVideo != nil, hoveredID == file.id {
                Button {
                    deletePrompt = .confirm(file)
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 28, height: 28)
                        .background(.black.opacity(0.72), in: Circle())
                        .overlay(Circle().strokeBorder(.white.opacity(0.16), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .padding(13)
                .help("永久删除…")
                .accessibilityLabel("永久删除 \(displayName(for: file))")
                .accessibilityIdentifier("localDeleteVideo")
                .transition(.opacity)
            }
        }
        .onHover { hovering in
            if hovering {
                hoveredID = file.id
            } else if hoveredID == file.id {
                hoveredID = nil
            }
        }
        .animation(.easeOut(duration: 0.12), value: hoveredID)
        .help(file.url.path)
        .contextMenu {
            Button("在 Finder 中显示") {
                NSWorkspace.shared.activateFileViewerSelecting([file.url])
            }
            Button("复制文件名") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(file.url.lastPathComponent, forType: .string)
            }
            Button("复制完整路径") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(file.url.path, forType: .string)
            }
            if deleteVideo != nil {
                Divider()
                Button("永久删除…", role: .destructive) {
                    deletePrompt = .confirm(file)
                }
            }
        }
    }

    private func delete(_ file: LocalVideo) {
        guard let deleteVideo else { return }
        do {
            try deleteVideo(file)
        } catch {
            let message = error.localizedDescription
            Task { @MainActor in
                deletePrompt = .error(message)
            }
        }
    }
}
