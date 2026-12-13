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
        .task(id: drama.id) {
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

struct DramaGrid: View {
    @Environment(Library.self) private var library
    let items: [Drama]
    var showProgress = false
    @ViewState private var hovered: String?

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 148, maximum: 210), spacing: 18)], spacing: 24) {
            ForEach(items) { drama in
                Button { library.selected = drama } label: {
                    VStack(alignment: .leading, spacing: 9) {
                        Cover(drama: drama).aspectRatio(0.75, contentMode: .fit)
                            .overlay(alignment: .bottomTrailing) {
                                if drama.count > 0 {
                                    Text("\(drama.count) 集").font(.system(size: 11, weight: .semibold)).foregroundStyle(.white)
                                        .padding(.horizontal, 7).padding(.vertical, 4)
                                        .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 5)).padding(8)
                                }
                            }
                            .overlay {
                                if hovered == drama.id {
                                    ZStack {
                                        Color.black.opacity(0.24)
                                        Image(systemName: "play.fill").font(.title3).foregroundStyle(.white).frame(width: 44, height: 44).background(Color.coral, in: Circle())
                                    }
                                }
                            }
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                        Text(drama.title).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                        if showProgress, let record = library.progress(drama) {
                            Text("看到第 \(record.episode) 集").foregroundStyle(.secondary)
                        } else if !drama.score.isEmpty {
                            Text(drama.score).font(.system(size: 12)).foregroundStyle(.secondary)
                        }
                    }.contentShape(Rectangle())
                }
                .onHover { inside in hovered = inside ? drama.id : nil }
                .help(drama.title)
                .contextMenu {
                    Button(library.isSaved(drama) ? "取消收藏" : "收藏短剧") { library.toggle(drama) }
                }
            }
        }
    }
}
