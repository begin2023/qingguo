import SwiftUI

struct LocalBrowser: View {
    let playlist: LocalPlaylist
    @Environment(WindowState.self) private var window

    var body: some View {
        VStack(spacing: 16) {
            if playlist.files.isEmpty {
                Spacer()
                if playlist.isLoading {
                    ProgressView("正在查找视频…")
                    Button("取消") { playlist.open() }.buttonStyle(.appSecondary)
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
                HStack(spacing: 12) {
                    Text(playlist.folder?.lastPathComponent ?? "播放列表").font(.title3.bold()).lineLimit(1)
                    Text(playlist.hasMore ? "已载入 \(playlist.files.count) 个" : "共 \(playlist.files.count) 个")
                        .foregroundStyle(.secondary).fixedSize()
                    Spacer()
                    importButtons
                    Button { playlist.open() } label: {
                        Image(systemName: "xmark.circle.fill").font(.title3).foregroundStyle(.secondary)
                    }.help("清空播放列表")
                }
                LocalVideoList(playlist: playlist)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 30).padding(.bottom, 24)
    }

    private var importButtons: some View {
        HStack(spacing: 10) {
            Button { choose(folder: false) } label: {
                Label("打开视频", systemImage: "play.fill").padding(.horizontal, 16).frame(height: 36)
                    .foregroundStyle(.white).background(Color.coral, in: Capsule())
            }.keyboardShortcut("o").help("打开一个或多个视频（⌘O）")
            Button { choose(folder: true) } label: {
                Label("打开文件夹", systemImage: "folder").padding(.horizontal, 16).frame(height: 36)
                    .background(.primary.opacity(0.07), in: Capsule())
            }.keyboardShortcut("o", modifiers: [.command, .shift]).help("包含子文件夹（⇧⌘O）")
        }.font(.headline).fixedSize()
    }

    private func choose(folder: Bool) {
        guard let window = window.window else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = folder
        panel.canChooseFiles = !folder
        panel.allowsMultipleSelection = !folder
        if !folder { panel.allowedContentTypes = LocalPlaylist.videoTypes }
        panel.beginSheetModal(for: window) { result in
            guard result == .OK else { return }
            if folder { playlist.open(folder: panel.url) }
            else { playlist.open(files: panel.urls) }
        }
    }
}

struct LocalVideoList: View {
    let playlist: LocalPlaylist

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 4) {
                    ForEach(playlist.files.indices, id: \.self) { index in
                        row(index: index, file: playlist.files[index])
                    }
                    if playlist.isLoading {
                        ProgressView().controlSize(.small).padding()
                    } else if playlist.hasMore {
                        Button("载入更多") { playlist.loadMore() }.padding()
                            .onScrollVisibilityChange { visible in
                                if visible { playlist.loadMore() }
                            }
                    }
                    if playlist.skipped {
                        Text("已跳过无法读取的项目").foregroundStyle(.secondary)
                    }
                }
            }
            .onChange(of: playlist.current, initial: true) {
                if let current = playlist.current { proxy.scrollTo(current, anchor: .center) }
            }
        }
    }

    private func row(index: Int, file: URL) -> some View {
        let active = playlist.current == index
        return Button { playlist.current = index } label: {
            HStack(spacing: 12) {
                Image(systemName: active ? "play.fill" : "film").frame(width: 18)
                VStack(alignment: .leading, spacing: 4) {
                    Text(file.lastPathComponent).font(.headline)
                    Text(file.deletingLastPathComponent().lastPathComponent).font(.caption).foregroundStyle(.secondary)
                }.lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12).frame(height: 56)
            .foregroundStyle(active ? Color.coral : Color.primary)
            .background(active ? Color.coral.opacity(0.1) : .clear, in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
        }.buttonStyle(HoverStyle()).help(file.path)
    }
}
