import Openhongguo
import SwiftUI

struct PhoneHome: View {
    @Environment(Library.self) private var library
    @State private var text = ""
    @State private var search = ""
    @FocusState private var searchFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            if !search.isEmpty {
                HStack {
                    Text("搜索结果").font(.headline)
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 2)
                .accessibilityIdentifier("searchResultsTitle")
            }
            PhoneFeed(feed: search.isEmpty ? .chart(.picks) : .search(search), featured: search.isEmpty)
                .id(search)
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            searchHeader
        }
        .toolbar(.hidden, for: .navigationBar)
        .onChange(of: text) {
            if text.isEmpty {
                search = ""
            }
        }
    }

    private var searchHeader: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                PhoneSearchBar(
                    text: $text,
                    prompt: "搜索短剧",
                    focus: $searchFocused,
                    onSubmit: submitSearch
                )
                if searchFocused || !search.isEmpty {
                    Button("取消") { cancelSearch() }
                        .buttonStyle(.plain)
                        .foregroundStyle(Color.coral)
                        .accessibilityIdentifier("cancelSearch")
                }
            }
            if searchFocused, text.isEmpty, !library.searchHistory.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        Text("最近搜索")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        ForEach(library.searchHistory, id: \.self) { term in
                            Button(term) {
                                text = term
                                search = term
                                searchFocused = false
                                library.recordSearch(term)
                            }
                            .buttonStyle(.bordered)
                            .buttonBorderShape(.capsule)
                            .controlSize(.small)
                            .accessibilityIdentifier("recentSearchTerm")
                        }
                        Button("清空搜索历史") {
                            library.clearSearchHistory()
                        }
                        .buttonStyle(.plain)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .padding(.bottom, 8)
        .background(Color(.systemBackground).ignoresSafeArea(edges: .top))
    }

    private func submitSearch() {
        let term = text.trimmingCharacters(in: .whitespacesAndNewlines)
        search = term
        if !term.isEmpty {
            library.recordSearch(term)
        }
        searchFocused = false
    }

    private func cancelSearch() {
        text = ""
        search = ""
        searchFocused = false
    }
}

struct PhoneSearchBar: View {
    @Binding var text: String
    let prompt: String
    let focus: FocusState<Bool>.Binding
    let onSubmit: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField(prompt, text: $text)
                .focused(focus)
                .submitLabel(.search)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .onSubmit(onSubmit)
                .accessibilityIdentifier("phoneSearchField")
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清空搜索")
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 46)
        .background(Color(.secondarySystemBackground), in: Capsule())
        .overlay {
            Capsule().stroke(Color(.separator).opacity(0.24), lineWidth: 0.5)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("phoneSearchBar")
    }
}

struct PhoneFeed: View {
    let feed: Feed
    var featured = false
    @State private var catalog = Catalog()
    @State private var reachedEnd = false
    @Environment(Library.self) private var library

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                if featured, let first = catalog.items.first {
                    hero(first)
                    Text("为你推荐").font(.title2.bold())
                }
                PhoneGrid(dramas: Array(catalog.items.dropFirst(featured ? 1 : 0)))
                if let message = catalog.failure {
                    ContentUnavailableView {
                        Label("加载失败", systemImage: "wifi.exclamationmark")
                    } description: { Text(message) } actions: {
                        Button("重试") { Task { await load() } }
                    }
                } else if let cursor = catalog.cursor {
                    // Keep this view alive throughout loading. Replacing it with
                    // a different progress view cancels and restarts the request.
                    ProgressView().frame(maxWidth: .infinity)
                        .onScrollVisibilityChange { reachedEnd = $0 }
                        .task(id: reachedEnd ? cursor : nil) {
                            guard reachedEnd, !Task.isCancelled else { return }
                            await load()
                        }
                } else if catalog.loading {
                    ProgressView().frame(maxWidth: .infinity).padding()
                } else if catalog.items.isEmpty {
                    ContentUnavailableView("没有找到剧集", systemImage: "film")
                }
            }.padding(.horizontal, 16).padding(.vertical, 12)
        }
        .task { if catalog.items.isEmpty { await load() } }
        .refreshable {
            let updated = Catalog()
            await updated.load(feed, from: library.client)
            if !Task.isCancelled { catalog = updated }
        }
    }

    private func load() async { await catalog.load(feed, from: library.client) }

    private func hero(_ drama: Drama) -> some View {
        Button { library.selected = drama } label: {
            ZStack(alignment: .bottomLeading) {
                PhoneCover(drama: drama, alignment: .top)
                LinearGradient(colors: [.clear, .black.opacity(0.14), .black.opacity(0.9)], startPoint: .top, endPoint: .bottom)
                VStack(alignment: .leading, spacing: 9) {
                    Label("今日精选", systemImage: "sparkles").font(.subheadline.bold())
                    Text(drama.title).font(.title.bold()).lineLimit(2)
                    HStack {
                        Label("立即播放", systemImage: "play.fill")
                            .font(.subheadline.bold()).padding(.horizontal, 17).frame(height: 40)
                            .background(Color.coral, in: Capsule())
                        if drama.count > 0 { Text("全 \(drama.count) 集").font(.subheadline) }
                    }
                }.padding(20).foregroundStyle(.white)
            }
            .frame(height: 302)
            .clipShape(RoundedRectangle(cornerRadius: 23))
        }.buttonStyle(.plain).accessibilityIdentifier("featuredDrama")
    }
}

struct PhoneGrid: View {
    let dramas: [Drama]
    var history = false
    @Environment(Library.self) private var library

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 100, maximum: 160), spacing: 10)], alignment: .leading, spacing: 18) {
            ForEach(dramas) { drama in
                Button { library.selected = drama } label: {
                    VStack(alignment: .leading, spacing: 7) {
                        Color.clear.aspectRatio(0.72, contentMode: .fit)
                            .overlay { PhoneCover(drama: drama) }
                            .overlay(alignment: .bottomLeading) {
                                if history, let record = library.progress(drama) {
                                    badge("看到第 \(record.episode) 集")
                                } else if drama.count > 0 { badge("\(drama.count) 集") }
                            }
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                        Text(drama.title).lineLimit(2, reservesSpace: true).font(.subheadline.weight(.medium))
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
                .accessibilityIdentifier("dramaCard")
                .contextMenu {
                    Button(library.isSaved(drama) ? "取消收藏" : "收藏", systemImage: "bookmark") { library.toggle(drama) }
                }
            }
        }
    }

    private func badge(_ label: String) -> some View {
        Text(label).font(.caption2.bold()).foregroundStyle(.white)
            .padding(.horizontal, 7).padding(.vertical, 4).background(.black.opacity(0.62), in: Capsule()).padding(6)
    }
}

private struct PhoneCover: View {
    let drama: Drama
    var alignment: Alignment = .center
    @State private var replacement: String?
    @Environment(Library.self) private var library

    var body: some View {
        GeometryReader { proxy in
            AsyncImage(url: URL(string: replacement ?? drama.cover)) { phase in
                if let image = phase.image {
                    image.resizable().scaledToFill()
                } else {
                    Color.secondary.opacity(0.13).overlay { Image(systemName: "film").foregroundStyle(.secondary) }
                        .task(id: phase.error != nil || drama.cover.isEmpty) {
                            guard replacement == nil, phase.error != nil || drama.cover.isEmpty else { return }
                            let fresh = try? await library.client.getSeries(drama.id)
                            if !Task.isCancelled { replacement = fresh?.coverUrl }
                        }
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: alignment).clipped()
        }
    }
}
