import SwiftUI
import Openhongguo

struct Cover: View {
    let drama: Drama
    var alignment: Alignment = .center
    @Environment(Library.self) private var library
    @ViewState private var poster: CGImage?

    var body: some View {
        GeometryReader { proxy in
            Group {
                if let poster {
                    Image(decorative: poster, scale: 2).resizable().scaledToFill()
                } else {
                    ZStack {
                        Color(white: 0.15)
                        Image(systemName: "film").font(.title).foregroundStyle(.tertiary)
                    }
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: alignment).clipped()
        }
        .task(id: [drama.id, drama.cover]) {
            poster = nil
            do {
                let image = try await PosterCache.shared.image(for: drama.id, address: drama.cover)
                if !Task.isCancelled { poster = image }
            } catch {
                guard !Task.isCancelled else { return }
                Diagnostics.record("poster.failed", ["series": drama.id], error: error)
                do {
                    let fresh = try await library.client.getSeries(drama.id)
                    let image = try await PosterCache.shared.image(for: drama.id, address: fresh.coverUrl)
                    if !Task.isCancelled { poster = image }
                } catch {
                    if !Task.isCancelled { Diagnostics.record("poster.refresh.failed", ["series": drama.id], error: error) }
                }
            }
        }
        .onDisappear { poster = nil }
    }
}

struct Bookmark: View {
    @Environment(Library.self) private var library
    let drama: Drama
    var body: some View {
        let saved = library.isSaved(drama)
        Button { library.toggle(drama) } label: {
            Image(systemName: saved ? "bookmark.fill" : "bookmark")
                .font(.system(size: 17, weight: .medium)).frame(width: 42, height: 42)
                .foregroundStyle(saved ? Color.coral : .primary)
                .background(.primary.opacity(0.13), in: Circle())
        }.help(saved ? "取消收藏" : "收藏短剧")
    }
}

struct Spotlight: View {
    @Environment(Library.self) private var library
    @ViewState private var picks = Catalog()
    @ViewState private var index = 0
    @ViewState private var detail: Series?
    @ViewState private var reload = UUID()

    var body: some View {
        ZStack {
            Color(white: 0.12)
            if let failure = picks.failure {
                Retry(message: failure) { reload = UUID() }
            } else if picks.items.isEmpty && !picks.loading {
                Retry(message: "暂时没有推荐剧集") { reload = UUID() }
            } else if picks.items.isEmpty {
                ProgressView()
            } else {
                let drama = picks.items[index]
                Cover(drama: drama).id(drama.id).scaleEffect(1.2).blur(radius: 36).saturation(1.5)
                GeometryReader { proxy in
                    Cover(drama: drama, alignment: .top).id(drama.id)
                        .frame(width: proxy.size.width * 0.60, height: proxy.size.height)
                        .mask(LinearGradient(colors: [.clear, .black, .black], startPoint: .leading, endPoint: .trailing))
                        .frame(width: proxy.size.width, alignment: .trailing)
                }
                LinearGradient(colors: [.black.opacity(0.78), .black.opacity(0.55), .clear], startPoint: .leading, endPoint: .trailing)
                LinearGradient(colors: [.clear, .black.opacity(0.58)], startPoint: .center, endPoint: .bottom)
                GeometryReader { proxy in
                    intro(drama).frame(width: proxy.size.width * 0.48, height: proxy.size.height, alignment: .leading)
                        .padding(.leading, 32)
                    posters.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                        .padding(.trailing, 24).padding(.bottom, 18)
                }
            }
        }
        .frame(height: 316).clipShape(RoundedRectangle(cornerRadius: 22))
        .environment(\.colorScheme, .dark)
        .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(.white.opacity(0.1)))
        .task(id: reload) { await picks.load(.chart(.picks), from: library.client) }
        .task(id: picks.items.isEmpty ? nil : index) {
            guard !picks.items.isEmpty else { return }
            detail = nil
            let id = picks.items[index].id
            do {
                let series = try await library.client.getSeries(id)
                if !Task.isCancelled { detail = series }
            } catch { Diagnostics.record("spotlight.failed", ["series": id], error: error) }
        }
    }

    private func intro(_ drama: Drama) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Label("今日精选", systemImage: "sparkles").foregroundStyle(Color(red: 1, green: 0.75, blue: 0.55))
                if !drama.score.isEmpty { Text("·  " + drama.score) }
                if drama.count > 0 { Text("·  \(drama.count) 集") }
            }.font(.system(size: 13, weight: .semibold)).foregroundStyle(.white.opacity(0.77))
            Text(drama.title).font(.system(size: 34, weight: .heavy)).lineLimit(2).minimumScaleFactor(0.72)
            Text(detail?.description ?? drama.synopsis)
                .font(.system(size: 14)).lineSpacing(5).lineLimit(3, reservesSpace: true)
                .foregroundStyle(.white.opacity(0.76))
            HStack(spacing: 14) {
                Button { library.selected = drama } label: {
                    Label(library.progress(drama) == nil ? "立即播放" : "继续播放", systemImage: "play.fill")
                        .font(.system(size: 15, weight: .bold)).padding(.horizontal, 23).frame(height: 42)
                        .background(Color.coral, in: Capsule())
                }
                Bookmark(drama: drama)
            }.padding(.top, 8)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private var posters: some View {
        HStack(spacing: 9) {
            ForEach(0..<min(5, picks.items.count), id: \.self) { position in
                let item = picks.items[position]
                Button { withAnimation(.easeInOut(duration: 0.24)) { index = position } } label: {
                    Cover(drama: item).frame(width: 42, height: 56)
                        .clipShape(RoundedRectangle(cornerRadius: 7))
                        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(.white.opacity(position == index ? 1 : 0.18), lineWidth: 2))
                        .opacity(position == index ? 1 : 0.78)
                        .offset(y: position == index ? -5 : 0)
                }.help(item.title)
            }
        }
    }
}

struct FeedView: View {
    let feed: Feed
    @Environment(Library.self) private var library
    @ViewState private var catalog = Catalog()
    @ViewState private var request = UUID()

    var body: some View {
        VStack(spacing: 24) {
            DramaGrid(items: catalog.items)
            if catalog.loading {
                ProgressView().frame(maxWidth: .infinity).padding()
            } else if let message = catalog.failure {
                Retry(message: message) { request = UUID() }
            } else if catalog.cursor != nil {
                Color.clear.frame(height: 12).id(catalog.cursor)
                    .onScrollVisibilityChange(threshold: 0.1) { visible in
                        if visible && !catalog.loading { request = UUID() }
                    }
            } else if catalog.items.isEmpty {
                ContentUnavailableView("没有找到相关短剧", systemImage: "magnifyingglass")
            }
        }.task(id: request) { await catalog.load(feed, from: library.client) }
    }
}

struct DramaPoster: View {
    let drama: Drama
    let badge: String
    var playable = true
    @ViewState private var hovered = false

    var body: some View {
        Cover(drama: drama).aspectRatio(0.75, contentMode: .fit)
            .overlay(alignment: .bottomTrailing) {
                if !badge.isEmpty {
                    Text(badge).font(.system(size: 11, weight: .semibold)).foregroundStyle(.white)
                        .padding(.horizontal, 7).padding(.vertical, 4)
                        .background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 5)).padding(8)
                }
            }
            .overlay {
                if hovered && playable {
                    ZStack {
                        Color.black.opacity(0.24)
                        Image(systemName: "play.fill").font(.title3).foregroundStyle(.white)
                            .frame(width: 44, height: 44).background(Color.coral, in: Circle())
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .onHover { hovered = $0 }
    }
}

struct DramaGrid: View {
    @Environment(Library.self) private var library
    let items: [Drama]
    var showProgress = false
    var selecting = false
    var selectedIDs: Set<String> = []
    var toggleSelection: ((String) -> Void)? = nil
    var removeHistory: ((String) -> Void)? = nil

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 148, maximum: 210), spacing: 18)], spacing: 24) {
            ForEach(items) { drama in
                Button {
                    if selecting { toggleSelection?(drama.id) }
                    else { library.selected = drama }
                } label: {
                    VStack(alignment: .leading, spacing: 9) {
                        DramaPoster(drama: drama, badge: drama.count > 0 ? "\(drama.count) 集" : "")
                            .overlay(alignment: .topTrailing) {
                                if selecting {
                                    Image(systemName: selectedIDs.contains(drama.id) ? "checkmark.circle.fill" : "circle")
                                        .font(.title2).foregroundStyle(selectedIDs.contains(drama.id) ? Color.coral : .white)
                                        .padding(8).shadow(radius: 3)
                                }
                            }
                        Text(drama.title).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                        if showProgress, let record = library.progress(drama) {
                            Text("看到第 \(record.episode) 集").foregroundStyle(.secondary)
                        } else if !drama.score.isEmpty {
                            Text(drama.score).font(.system(size: 12)).foregroundStyle(.secondary)
                        }
                    }.contentShape(Rectangle())
                }
                .help(drama.title)
                .contextMenu {
                    Button(library.isSaved(drama) ? "取消收藏" : "收藏短剧") { library.toggle(drama) }
                    if showProgress {
                        Button("删除观看记录", role: .destructive) { removeHistory?(drama.id) }
                    }
                }
            }
        }
    }
}

struct HistoryBrowser: View {
    @Environment(Library.self) private var library
    let selecting: Bool
    let selectedIDs: Set<String>
    let toggleSelection: (Set<String>) -> Void
    let removeHistory: (Set<String>) -> Void

    var body: some View {
        LazyVStack(spacing: 12) {
            ForEach(library.historyGroups) { group in
                HistoryGroupCard(group: group, selecting: selecting, selectedIDs: selectedIDs,
                                 toggleSelection: toggleSelection, removeHistory: removeHistory)
            }
        }
        .task(id: library.history.map(\.drama.id).joined(separator: "|")) {
            await library.discoverHistoryAlbums()
        }
    }
}

private struct HistoryGroupCard: View {
    let group: HistorySeasonGroup
    let selecting: Bool
    let selectedIDs: Set<String>
    let toggleSelection: (Set<String>) -> Void
    let removeHistory: (Set<String>) -> Void
    @Environment(Library.self) private var library
    @ViewState private var expanded = false

    var body: some View {
        let allSelected = group.recordIDs.isSubset(of: selectedIDs)
        let someSelected = !group.recordIDs.isDisjoint(with: selectedIDs)
        VStack(spacing: 12) {
            HStack(spacing: 0) {
                Button {
                    if selecting {
                        toggleSelection(group.recordIDs)
                    } else if group.canExpand {
                        withAnimation(.easeInOut(duration: 0.2)) { expanded.toggle() }
                    } else {
                        library.selected = group.latest.drama
                    }
                } label: {
                    HStack(spacing: 16) {
                        if selecting {
                            Image(systemName: allSelected ? "checkmark.circle.fill"
                                  : someSelected ? "minus.circle.fill" : "circle")
                                .font(.title2).foregroundStyle(someSelected ? Color.coral : .secondary)
                        }
                        Cover(drama: group.latest.drama)
                            .frame(width: 72, height: 96)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                        VStack(alignment: .leading, spacing: 7) {
                            Text(group.title).font(.system(size: 17, weight: .bold)).lineLimit(2)
                            if group.canExpand {
                                Text("最新 \(group.latestSeasonTitle) · 看到第 \(group.latest.episode) 集")
                                    .font(.system(size: 13)).foregroundStyle(.secondary).lineLimit(1)
                                Text("已记录 \(group.records.count) 季").font(.caption).foregroundStyle(.tertiary)
                            } else {
                                Text("看到第 \(group.latest.episode) 集")
                                    .font(.system(size: 13)).foregroundStyle(.secondary)
                            }
                        }
                        Spacer(minLength: 12)
                        if !group.canExpand {
                            Image(systemName: "play.circle.fill").font(.title).foregroundStyle(Color.coral)
                        }
                    }
                    .padding(14)
                    .contentShape(Rectangle())
                }
                .buttonStyle(HoverStyle())
                .help(group.canExpand ? (expanded ? "收起各季观看记录" : "展开各季观看记录") : "继续播放" + group.latest.drama.title)
                if group.canExpand {
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) { expanded.toggle() }
                    } label: {
                        Image(systemName: expanded ? "chevron.up" : "chevron.down")
                            .font(.headline).foregroundStyle(.secondary)
                            .frame(width: 44, height: 96)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(HoverStyle())
                    .help(expanded ? "收起各季观看记录" : "展开各季观看记录")
                    .accessibilityLabel(expanded ? "收起各季记录" : "展开各季记录")
                }
            }
            .contextMenu {
                Button("删除本系列观看记录", role: .destructive) {
                    removeHistory(group.recordIDs)
                }
            }
            if expanded, group.canExpand {
                Divider().padding(.horizontal, 14)
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(group.records, id: \.drama.id) { record in
                            seasonRow(record)
                        }
                    }
                    .padding(.horizontal, 14)
                }
                .frame(height: min(CGFloat(group.records.count) * 58, 232))
                .padding(.bottom, 12)
            }
        }
        .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 15))
        .overlay {
            RoundedRectangle(cornerRadius: 15).strokeBorder(.primary.opacity(0.06), lineWidth: 1)
        }
    }

    private func seasonRow(_ record: ProgressRecord) -> some View {
        let selected = selectedIDs.contains(record.drama.id)
        return Button {
            if selecting { toggleSelection([record.drama.id]) }
            else { library.selected = record.drama }
        } label: {
            HStack(spacing: 11) {
                if selecting {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.title3).foregroundStyle(selected ? Color.coral : .secondary)
                }
                Cover(drama: record.drama)
                    .frame(width: 36, height: 48)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                VStack(alignment: .leading, spacing: 3) {
                    Text(group.seasonTitle(for: record)).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                    Text("看到第 \(record.episode) 集").font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Image(systemName: "play.circle.fill").font(.title3).foregroundStyle(Color.coral)
            }
            .padding(.horizontal, 8)
            .frame(height: 52)
            .background(.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 9))
            .contentShape(Rectangle())
        }
        .buttonStyle(HoverStyle())
        .contextMenu {
            Button("删除这条观看记录", role: .destructive) {
                removeHistory([record.drama.id])
            }
        }
    }
}
