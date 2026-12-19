import SwiftUI
import Openhongguo

struct PhoneLibrary: View {
    @Environment(Library.self) private var library
    @State private var clear = false
    @State private var undo: [ProgressRecord] = []

    var body: some View {
        NavigationStack {
            List {
                Section {
                    NavigationLink {
                        grid(library.favorites, title: "我的收藏", icon: "bookmark")
                    } label: { Label("我的收藏", systemImage: "bookmark.fill") }
                    NavigationLink {
                        List(library.follows, id: \.libraryID) { album in
                            if let season = album.seasons.first {
                                NavigationLink(album.title) {
                                    PhoneSeasons(seriesID: season.seriesId)
                                        .navigationBarTitleDisplayMode(.inline)
                                }
                                .accessibilityIdentifier("followedAlbum")
                            }
                        }
                        .navigationTitle("我的系列")
                        .navigationBarTitleDisplayMode(.inline)
                        .overlay {
                            if library.follows.isEmpty {
                                ContentUnavailableView("还没有追更的系列", systemImage: "rectangle.stack")
                            }
                        }
                    } label: { Label("我的系列", systemImage: "rectangle.stack.fill") }
                    NavigationLink {
                        PhoneSettings()
                    } label: { Label("播放设置", systemImage: "gearshape.fill") }
                }
                Section {
                    ForEach(library.history, id: \.drama.id) { record in
                        Button {
                            library.selected = record.drama
                        } label: {
                            HStack(spacing: 14) {
                                PhoneHistoryCover(drama: record.drama)
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(record.drama.title).font(.headline).lineLimit(2)
                                    Text("看到第 \(record.episode) 集").font(.subheadline).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "play.circle.fill").font(.title2).foregroundStyle(Color.coral)
                            }.contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("historyRow")
                    }
                    if library.history.isEmpty {
                        ContentUnavailableView("还没有观看记录", systemImage: "clock.arrow.circlepath")
                    }
                } header: {
                    HStack {
                        Text("观看历史")
                        Spacer()
                        if !undo.isEmpty {
                            Button("撤销清空") { library.restoreHistory(undo); undo = [] }
                        } else if !library.history.isEmpty {
                            Button("清空") { clear = true }
                        }
                    }
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                Text("我的")
                    .font(.title.bold())
                    .frame(maxWidth: .infinity, alignment: .center)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("myTitle")
                    .padding(.horizontal, 20)
                    .padding(.top, 4)
                    .padding(.bottom, 8)
                    .background(Color(.systemGroupedBackground).ignoresSafeArea(edges: .top))
            }
            .toolbar(.hidden, for: .navigationBar)
            .confirmationDialog("确定清空全部观看记录？", isPresented: $clear, titleVisibility: .visible) {
                Button("清空历史", role: .destructive) { undo = library.clearHistory() }
            }
        }
    }

    private func grid(_ dramas: [Drama], title: String, icon: String) -> some View {
        ScrollView { PhoneGrid(dramas: dramas).padding(.horizontal, 20).padding(.vertical, 12) }
            .overlay { if dramas.isEmpty { ContentUnavailableView("还没有收藏的剧集", systemImage: icon) } }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
    }
}

private struct PhoneHistoryCover: View {
    let drama: Drama
    @Environment(Library.self) private var library
    @State private var replacement: String?

    var body: some View {
        AsyncImage(url: URL(string: replacement ?? drama.cover)) { phase in
            if let image = phase.image {
                image.resizable().scaledToFill()
            } else {
                Color.secondary.opacity(0.15).overlay {
                    Image(systemName: "film").foregroundStyle(.secondary)
                }
                .task(id: phase.error != nil || drama.cover.isEmpty) {
                    guard replacement == nil,
                          phase.error != nil || drama.cover.isEmpty else { return }
                    let fresh = try? await library.client.getSeries(drama.id)
                    guard !Task.isCancelled, let cover = fresh?.coverUrl, !cover.isEmpty else { return }
                    replacement = cover
                    library.updateHistoryCover(id: drama.id, cover: cover)
                }
            }
        }
        .frame(width: 50, height: 68)
        .clipShape(RoundedRectangle(cornerRadius: 7))
    }
}

struct PhoneSeasons: View {
    let seriesID: String
    @Environment(Library.self) private var library
    var closePanel: (() -> Void)? = nil
    @State private var album: Album?
    @State private var failed = false
    @State private var loading = true
    @State private var attempt = 0

    var body: some View {
        Group {
            if let album, !album.seasons.isEmpty {
                let follows = library.follows.contains { $0.libraryID == album.libraryID }
                List {
                    Section {
                        Button(follows ? "取消追更" : "追系列", systemImage: follows ? "checkmark" : "plus") {
                            library.setFollowed(album, enabled: !follows)
                        }
                    } header: { Text(album.title).font(.headline) }
                    ForEach(album.seasons, id: \.self) { season in
                        Button {
                            closePanel?()
                            library.selected = Drama(id: season.seriesId, title: season.title, cover: season.coverUrl, count: season.episodeCount)
                        } label: {
                            HStack {
                                Text(season.title)
                                Spacer()
                                Text("\(season.episodeCount) 集").foregroundStyle(.secondary)
                            }
                        }
                        .disabled(season.seriesId.isEmpty || season.episodeCount <= 0)
                        .accessibilityIdentifier("seasonRow")
                    }
                }
            } else if failed, !loading {
                ContentUnavailableView {
                    Label("暂时无法获取系列", systemImage: "rectangle.stack")
                } actions: {
                    Button("重试") { attempt += 1 }
                        .buttonStyle(.borderedProminent)
                }
            } else { ProgressView() }
        }
        .navigationTitle("系列")
        .task(id: "\(seriesID)-\(attempt)") {
            loading = true
            failed = false
            let result = try? await library.client.seasons(seriesID)
            guard !Task.isCancelled else { return }
            album = result ?? library.follows.first { $0.seasons.contains { $0.seriesId == seriesID } }
            failed = album?.seasons.isEmpty ?? true
            loading = false
        }
    }
}

private struct PhoneSettings: View {
    @AppStorage("quality", store: PhoneTestEnvironment.store) private var quality = Limits.quality
    @AppStorage("playbackRate", store: PhoneTestEnvironment.store) private var rate = PlaybackRate.normal.rawValue
    @AppStorage("diskMB", store: PhoneTestEnvironment.store) private var disk = Limits.disk
    @AppStorage("autoplay", store: PhoneTestEnvironment.store) private var autoplay = true
    @AppStorage("preload", store: PhoneTestEnvironment.store) private var preload = true
    @AppStorage("appearance", store: PhoneTestEnvironment.store) private var appearance = Appearance.system
    @AppStorage("danmakuEnabled", store: PhoneTestEnvironment.store) private var enabled = true
    @AppStorage("danmakuSize", store: PhoneTestEnvironment.store) private var size = 19
    @AppStorage("danmakuArea", store: PhoneTestEnvironment.store) private var area = 25
    @AppStorage("danmakuOpacity", store: PhoneTestEnvironment.store) private var opacity = 0.9

    var body: some View {
        Form {
            Picker("外观", selection: $appearance) {
                ForEach(Appearance.allCases, id: \.self) { Text($0.rawValue) }
            }
            Section("播放") {
                Picker("首选清晰度", selection: $quality) {
                    ForEach([0, 1080, 720, 540, 480, 360], id: \.self) { value in
                        Text(value == 0 ? "最高" : "\(value)p")
                    }
                }
                Picker("默认速度", selection: $rate) {
                    ForEach(PlaybackRate.allCases, id: \.self) { Text($0.label).tag($0.rawValue) }
                }
                Toggle("自动连播", isOn: $autoplay)
                Toggle("预缓存下一集", isOn: $preload)
                Picker("临时文件上限", selection: $disk) {
                    ForEach([128, 256, 512, 1024, 2048], id: \.self) { Text("\(String($0)) MB") }
                }
            }
            Section("弹幕") {
                Toggle("显示弹幕", isOn: $enabled)
                Picker("字号", selection: $size) {
                    Text("小").tag(15)
                    Text("中").tag(19)
                    Text("大").tag(24)
                }
                Picker("区域", selection: $area) {
                    Text("顶部").tag(25)
                    Text("半屏").tag(50)
                    Text("全屏").tag(100)
                }
                LabeledContent("不透明度") { Slider(value: $opacity, in: 0.2...1) }
            }
        }
        .navigationTitle("播放设置")
        .navigationBarTitleDisplayMode(.inline)
    }
}
