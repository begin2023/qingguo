import Openhongguo
import SwiftUI

extension Album {
    var libraryID: String { id.isEmpty ? seasons.first?.seriesId ?? title : id }
}

private extension Season {
    var drama: Drama { Drama(id: seriesId, title: title, cover: coverUrl, count: episodeCount) }
}

struct SeasonMenu: View {
    let seriesID: String
    @Environment(Library.self) private var library
    @ViewState private var presented = false
    @ViewState private var album: Album?
    @ViewState private var failed = false
    @ViewState private var refresh = UUID()

    var body: some View {
        Button { presented.toggle() } label: {
            Label("系列", systemImage: "rectangle.stack").font(.system(size: 13, weight: .medium))
                .padding(.horizontal, 12).frame(height: 34).background(.primary.opacity(0.06), in: Capsule())
        }.buttonStyle(HoverStyle()).help("查看本系列全部作品并追更")
        .popover(isPresented: $presented) {
            Group {
                if let album {
                    let followed = library.follows.contains { $0.libraryID == album.libraryID }
                    VStack(spacing: 12) {
                        HStack {
                            Text(album.title).font(.title3.bold()).lineLimit(1)
                            Text("\(album.seasons.count) 部").foregroundStyle(.secondary)
                            Spacer()
                            Button {
                                library.setFollowed(album, enabled: !followed)
                            } label: {
                                Label(followed ? "已追更" : "追系列", systemImage: followed ? "checkmark" : "plus")
                                    .font(.headline).padding(.horizontal, 12).frame(height: 30)
                                    .background(followed ? Color.primary.opacity(0.1) : Color.coral, in: Capsule())
                                    .foregroundStyle(followed ? Color.primary : .white)
                            }.help(followed ? "取消追更" : "添加到我的系列")
                        }
                        ScrollViewReader { proxy in
                            ScrollView {
                                VStack(spacing: 5) {
                                    ForEach(album.seasons, id: \.seriesId) { season in
                                        SeasonRow(season: season, active: season.seriesId == seriesID, updated: false) {
                                            presented = false
                                        }.id(season.seriesId)
                                    }
                                }
                            }.onAppear { proxy.scrollTo(seriesID, anchor: .center) }
                        }
                    }
                } else if failed {
                    Retry(message: "暂时无法获取系列") { refresh = UUID() }
                } else { ProgressView("正在加载系列") }
            }.frame(width: 360, height: 380).padding(16).buttonStyle(.plain)
            .background(Color(nsColor: .windowBackgroundColor))
            .task(id: refresh) {
                failed = false
                do {
                    let result = try await library.client.seasons(seriesID)
                    try Task.checkCancellation()
                    guard !result.seasons.isEmpty else { throw PlayerError.unavailable }
                    album = result
                    Diagnostics.record("seasons.loaded", ["series": seriesID, "count": String(result.seasons.count)])
                } catch {
                    guard !Task.isCancelled else { return }
                    failed = true
                    Diagnostics.record("seasons.failed", ["series": seriesID], error: error)
                }
            }
        }
    }
}

private struct SeasonRow: View {
    let season: Season
    let active: Bool
    let updated: Bool
    let onSelect: () -> Void
    @Environment(Library.self) private var library

    var body: some View {
        let record = library.progress(season.drama)
        let playable = season.episodeCount > 0 && !season.seriesId.isEmpty
        Button {
            onSelect()
            if !active { library.selected = season.drama }
        } label: {
            HStack(spacing: 9) {
                if active { Image(systemName: "play.fill").foregroundStyle(Color.coral) }
                VStack(alignment: .leading, spacing: 4) {
                    Text(season.title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                    if let record { Text("看到第 \(record.episode) 集").font(.caption).foregroundStyle(.secondary) }
                }
                Spacer(minLength: 4)
                if updated { Text("有更新").font(.caption.bold()).foregroundStyle(Color.coral) }
                Text(playable ? "\(season.episodeCount) 集" : "待更新").foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12).frame(height: 50)
            .background(active ? Color.coral.opacity(0.14) : Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
        }.buttonStyle(HoverStyle()).disabled(!playable).help(season.title)
    }
}

struct FollowedAlbums: View {
    @Environment(Library.self) private var library
    @ViewState private var latest: [String: Album] = [:]
    @ViewState private var failed: Set<String> = []
    @ViewState private var refresh = UUID()
    @ViewState private var checking = false

    var body: some View {
        if library.follows.isEmpty {
            ContentUnavailableView("还没有追更的系列", systemImage: "rectangle.stack",
                description: Text("在多季短剧的播放页打开「系列」，点击「追系列」。")).frame(height: 340)
        } else {
            HStack {
                Spacer()
                if checking { ProgressView().controlSize(.small) }
                Button { refresh = UUID() } label: { Label("检查更新", systemImage: "arrow.clockwise") }.disabled(checking)
            }.task(id: refresh) { await checkUpdates() }
            ForEach(library.follows, id: \.libraryID) { saved in
                let album = latest[saved.libraryID] ?? saved
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text(album.title).font(.title2.bold())
                        Text("\(album.seasons.count) 部").foregroundStyle(.secondary)
                        if failed.contains(saved.libraryID) { Text("更新失败，显示上次记录").font(.caption).foregroundStyle(.secondary) }
                        Spacer()
                        Button("取消追更") { library.setFollowed(saved, enabled: false) }.foregroundStyle(.secondary)
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 12)], spacing: 10) {
                        ForEach(album.seasons, id: \.seriesId) { season in
                            let old = saved.seasons.first { $0.seriesId == season.seriesId }
                            let updated = old == nil || season.episodeCount > (old?.episodeCount ?? 0)
                            SeasonRow(season: season, active: false, updated: updated) {
                                if updated {
                                    var seen = saved
                                    seen.seasons.removeAll { $0.seriesId == season.seriesId }
                                    seen.seasons.append(season)
                                    seen.seasons.sort { $0.index < $1.index }
                                    library.setFollowed(seen, enabled: true)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func checkUpdates() async {
        checking = true
        defer { checking = false }
        for saved in library.follows {
            guard let first = saved.seasons.first(where: { $0.episodeCount > 0 }) else { continue }
            do {
                let album = try await library.client.seasons(first.seriesId)
                try Task.checkCancellation()
                guard !album.seasons.isEmpty, album.libraryID == saved.libraryID else { throw PlayerError.unavailable }
                latest[saved.libraryID] = album
                failed.remove(saved.libraryID)
                Diagnostics.record("albums.checked", ["series": first.seriesId, "count": String(album.seasons.count)])
            } catch {
                if Task.isCancelled { return }
                failed.insert(saved.libraryID)
                Diagnostics.record("albums.failed", ["series": first.seriesId], error: error)
            }
        }
    }
}
