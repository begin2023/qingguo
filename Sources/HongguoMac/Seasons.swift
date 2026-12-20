import Openhongguo
import SwiftUI

private extension Season {
    var drama: Drama { Drama(id: seriesId, title: title, cover: coverUrl, count: episodeCount) }
    var playable: Bool { episodeCount > 0 && !seriesId.isEmpty }

    func displayTitle(in album: Album) -> String {
        guard title.hasPrefix(album.title) else { return title }
        let suffix = title.dropFirst(album.title.count).trimmingCharacters(in: .whitespaces)
        if suffix.isEmpty && index == 1 { return "第一部" }
        return suffix.hasPrefix("第") ? suffix : title
    }
}

struct SeasonMenu: View {
    let seriesID: String
    @Environment(Library.self) private var library
    @ViewState private var presented = false
    @ViewState private var album: Album?
    @ViewState private var failed = false
    @ViewState private var refresh = UUID()
    @Environment(\.colorScheme) private var scheme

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
                                        SeasonRow(season: season, active: season.seriesId == seriesID) {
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
            .appPanelSurface(scheme: scheme, cornerRadius: 16)
            .padding(8)
            .presentationBackground(.clear)
            .task(id: refresh) {
                failed = false
                do {
                    let result = try await library.client.seasons(seriesID)
                    try Task.checkCancellation()
                    guard !result.seasons.isEmpty else { throw PlayerError.unavailable }
                    album = result
                    library.rememberHistoryAlbum(result)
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
    let onSelect: () -> Void
    @Environment(Library.self) private var library

    var body: some View {
        let record = library.progress(season.drama)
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
                Text(season.playable ? "\(season.episodeCount) 集" : "待更新").foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12).frame(height: 50)
            .background(active ? Color.coral.opacity(0.14) : Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
        }.buttonStyle(HoverStyle()).disabled(!season.playable).help(season.title)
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
                FollowedAlbumCard(saved: saved, album: latest[saved.libraryID] ?? saved,
                                  failed: failed.contains(saved.libraryID))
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
                library.rememberHistoryAlbum(album)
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

private struct FollowedAlbumCard: View {
    let saved: Album
    let album: Album
    let failed: Bool
    @Environment(Library.self) private var library
    @ViewState private var expanded = false

    private var playbackSeason: Season? {
        for record in library.history {
            if let season = album.seasons.first(where: { $0.seriesId == record.drama.id && $0.playable }) {
                return season
            }
        }
        return album.seasons.first(where: \.playable)
    }

    var body: some View {
        let current = playbackSeason
        let poster = current.flatMap { $0.coverUrl.isEmpty ? nil : $0 }
            ?? album.seasons.first { !$0.coverUrl.isEmpty } ?? current
        VStack(spacing: 18) {
            HStack(spacing: 18) {
                Button { expanded.toggle() } label: {
                    HStack(spacing: 18) {
                        if let poster {
                            Cover(drama: poster.drama).frame(width: 96, height: 128)
                                .clipShape(RoundedRectangle(cornerRadius: 11))
                        }
                        VStack(alignment: .leading, spacing: 10) {
                            Text(album.title).font(.system(size: 19, weight: .bold)).lineLimit(2)
                            HStack(spacing: 10) {
                                Text("共 \(album.seasons.count) 部")
                                if album.seasons.contains(where: hasUpdate) {
                                    Text("有更新").fontWeight(.semibold).foregroundStyle(Color.coral)
                                }
                                if failed { Text("更新失败，显示上次记录") }
                            }.foregroundStyle(.secondary)
                            if let current, let record = library.progress(current.drama) {
                                Text("看到\(current.displayTitle(in: album)) · 第 \(record.episode) 集")
                                    .lineLimit(1).truncationMode(.middle)
                            }
                        }
                        Spacer(minLength: 0)
                        HStack(spacing: 6) {
                            Text(expanded ? "收起" : "展开")
                            Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        }.font(.headline).fixedSize().padding(.trailing, 8)
                    }.contentShape(Rectangle())
                }.buttonStyle(HoverStyle()).help(expanded ? "收起系列" : "展开全部作品")
                if let current {
                    Button { play(current) } label: {
                        Label(library.progress(current.drama) == nil ? "立即播放" : "继续播放", systemImage: "play.fill")
                            .font(.headline).foregroundStyle(.white).padding(.horizontal, 16).frame(height: 36)
                            .background(Color.coral, in: Capsule()).fixedSize()
                    }.help("播放\(current.title)")
                }
                Menu {
                    Button("取消追更", role: .destructive) { library.setFollowed(saved, enabled: false) }
                } label: {
                    Image(systemName: "ellipsis").font(.headline).frame(width: 32, height: 32)
                }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("更多操作")
            }
            if expanded {
                Divider()
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 140, maximum: 196), spacing: 16, alignment: .top)], spacing: 20) {
                    ForEach(album.seasons, id: \.seriesId) { season in
                        seasonButton(season)
                    }
                }
            }
        }
        .padding(16)
        .background(.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 18))
    }

    private func seasonButton(_ season: Season) -> some View {
        Button { play(season) } label: {
            VStack(alignment: .leading, spacing: 8) {
                DramaPoster(drama: season.drama, badge: season.playable ? "\(season.episodeCount) 集" : "待更新",
                            playable: season.playable)
                    .overlay(alignment: .topLeading) {
                        if hasUpdate(season) {
                            Text("有更新").font(.caption.bold()).foregroundStyle(.white)
                                .padding(.horizontal, 8).padding(.vertical, 4).background(Color.coral, in: Capsule()).padding(8)
                        }
                    }
                Text(season.displayTitle(in: album)).font(.system(size: 15, weight: .semibold)).lineLimit(2)
                if let record = library.progress(season.drama) {
                    Text("看到第 \(record.episode) 集").foregroundStyle(.secondary)
                }
            }.contentShape(Rectangle())
        }.disabled(!season.playable).help(season.title)
    }

    private func hasUpdate(_ season: Season) -> Bool {
        guard let old = saved.seasons.first(where: { $0.seriesId == season.seriesId }) else { return true }
        return season.episodeCount > old.episodeCount
    }

    private func play(_ season: Season) {
        if hasUpdate(season) {
            var seen = saved
            seen.seasons.removeAll { $0.seriesId == season.seriesId }
            seen.seasons.append(season)
            seen.seasons.sort { $0.index < $1.index }
            library.setFollowed(seen, enabled: true)
        }
        library.selected = season.drama
    }
}
