import AppKit
import SwiftUI
import Openhongguo

// Select the property wrapper on Command Line Tools installations without SwiftUIMacros.
typealias ViewState<Value> = SwiftUI.State<Value>

extension Color {
    static let canvas = Color(red: 0.065, green: 0.067, blue: 0.083)
    static let coral = Color(red: 1, green: 0.31, blue: 0.32)
}

@main
struct HongguoApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @AppStorage("appearance") private var appearance = Appearance.system
    @AppStorage("memoryMB") private var memory = Limits.memory
    @ViewState private var library: Library?
    @ViewState private var failed = false

    var body: some Scene {
        Window("轻果", id: "main") {
            Group {
                if let library {
                    Browser().environment(library).focusEffectDisabled()
                } else if failed {
                    Retry(message: "红果 SDK 初始化失败", action: start)
                } else {
                    ProgressView().onAppear(perform: start)
                }
            }
            .frame(minWidth: 920, minHeight: 640)
            .background(Color(nsColor: .windowBackgroundColor).ignoresSafeArea())
            .preferredColorScheme(appearance.scheme)
            .tint(.coral)
            .task(id: memory) {
                let budget = CoverMemoryBudget.split(totalMB: memory)
                await PosterCache.shared.resize(megabytes: budget.poster)
                await LocalThumbnailStore.shared.resize(megabytes: budget.local)
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                Diagnostics.record("app.terminate")
                Diagnostics.flush()
            }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1180, height: 812)
        .windowResizability(.contentMinSize)
        .commands {
            PlaybackCommands()
            OpenCommands()
        }
        Settings { Preferences().focusEffectDisabled() }
    }

    private func start() {
        if let icon = BrandIcon.image { NSApp.applicationIconImage = icon }
        Diagnostics.record("app.start", ["os": ProcessInfo.processInfo.operatingSystemVersionString,
                                         "build": Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "dev"])
        do { try FileManager.default.removeItem(at: Media.cache) }
        catch CocoaError.fileNoSuchFile { }
        catch { Diagnostics.record("cache.cleanup.failed", error: error) }
        URLCache.shared.removeAllCachedResponses()
        URLCache.shared = URLCache(memoryCapacity: 0, diskCapacity: 0)
        Task(priority: .utility) { await LocalThumbnailStore.shared.trimDisk() }
        do {
            let options = ClientOptions(logger: { Diagnostics.record("sdk", ["message": $0]) })
            library = Library(client: try .create(options: options))
            Diagnostics.record("sdk.ready")
        } catch {
            Diagnostics.record("sdk.init.failed", error: error)
            failed = true
        }
    }
}

struct Browser: View {
    @ViewState private var window = WindowState()
    @ViewState private var local = LocalPlaylist()
    @ViewState private var lanShare = LANShareModel()
    @ViewState private var lanCoordinator = LANShareCoordinator()
    @ViewState private var opener = OpenCoordinator.shared
    @Environment(\.colorScheme) private var scheme
    @Environment(Library.self) private var library
    @ViewState private var section = SectionID.home
    @ViewState private var chart = Chart.hot
    @ViewState private var input = ""
    @ViewState private var query = ""
    @ViewState private var refreshID = UUID()
    @ViewState private var confirmingHistoryClear = false
    @ViewState private var historyUndo: [ProgressRecord]?
    @ViewState private var historyUndoToken = UUID()
    @ViewState private var selectingHistory = false
    @ViewState private var selectedHistory = Set<String>()
    @ViewState private var dropTargeted = false
    @AppStorage("localSort") private var localSort = LocalSortOrder.name.rawValue
    @FocusState private var searching: Bool

    var body: some View {
        let watching = library.selected != nil || local.current != nil
        let localQueue = local.current == nil ? [] : localPlaybackQueue
        ZStack {
            HStack(spacing: 0) {
                navigation
                VStack(spacing: 0) {
                    header
                    if section != .local, searching, input.isEmpty, query.isEmpty,
                       !library.searchHistory.isEmpty {
                        recentSearches
                    }
                    if section == .local {
                        LocalBrowser(playlist: local,
                                     openFiles: { chooseLocal(folder: false) },
                                     openFolder: { chooseLocal(folder: true) },
                                     query: query,
                                     sortOrder: localSortOrder,
                                     onSortChange: { localSort = $0.rawValue },
                                     isActive: !watching,
                                     lanShare: lanShare,
                                     deleteVideo: { video in
                                         try lanCoordinator.deleteLocalFile(video, from: local)
                                     })
                    } else {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 22) {
                                content
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 30).padding(.top, 2).padding(.bottom, 40)
                        }
                        .id(refreshID)
                    }
                }
            }
            .opacity(watching ? 0 : 1)
            .disabled(watching)
            .accessibilityHidden(watching)
            if let drama = library.selected {
                WatchView(drama: drama).id(drama.id)
            } else if let index = local.current {
                LocalWatchView(playlist: local, index: index, queue: localQueue)
                    .id(local.session)
            }
        }
        .background((scheme == .dark ? Color.canvas : Color(white: 0.995)).ignoresSafeArea())
        .background(WindowReader(state: window))
        .environment(window)
        .ignoresSafeArea(.container, edges: .top)
        .buttonStyle(.plain)
        .overlay(alignment: .top) {
            if !watching { LANTrustRequestBanner(model: lanShare) }
        }
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 22).strokeBorder(Color.coral, lineWidth: 3).padding(10)
                    .overlay {
                        Label("松开以打开视频", systemImage: "play.rectangle.fill")
                            .font(.headline).padding(.horizontal, 18).frame(height: 42)
                            .background(.ultraThinMaterial, in: Capsule())
                    }
                    .allowsHitTesting(false)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard !urls.isEmpty else { return false }
            openLocal(urls)
            return true
        } isTargeted: { dropTargeted = $0 }
        .onAppear { consumeOpenRequest() }
        .onAppear {
            lanCoordinator.bind(library: library, playlist: local)
            lanShare.setBackend(lanCoordinator.backend())
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
            lanCoordinator.stop()
        }
        .onChange(of: opener.requestID) { consumeOpenRequest() }
        .onReceive(NotificationCenter.default.publisher(for: .chooseLocalFiles)) { _ in chooseLocal(folder: false) }
        .onReceive(NotificationCenter.default.publisher(for: .chooseLocalFolder)) { _ in chooseLocal(folder: true) }
        .onExitCommand {
            if window.fullscreen { window.toggleFullscreen() }
            else if local.current != nil { local.current = nil }
            else if library.selected != nil { library.selected = nil }
            else { resetSearch() }
        }
    }

    private var navigation: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                BrandIcon().frame(width: 46, height: 46)
                Text("轻果").font(.system(size: 23, weight: .heavy))
            }.padding(.leading, 6).padding(.bottom, 21)
            ForEach(SectionID.allCases, id: \.self) { item in
                let active = item == section && (item == .local || query.isEmpty)
                if item == .saved { Divider().padding(.vertical, 12).padding(.horizontal, 12) }
                Button {
                    resetSearch()
                    section = item
                    refreshID = UUID()
                } label: {
                    HStack(spacing: 13) {
                        Image(systemName: item.symbol).font(.system(size: 16, weight: .medium)).frame(width: 21)
                        Text(item.rawValue).font(.system(size: 14, weight: active ? .bold : .medium))
                        Spacer()
                    }
                    .padding(.horizontal, 14).frame(height: 43)
                    .foregroundStyle(active ? Color.coral : Color.primary.opacity(0.75))
                    .background(active ? Color.coral.opacity(0.105) : Color.clear, in: RoundedRectangle(cornerRadius: 12))
                    .contentShape(Rectangle())
                }.buttonStyle(HoverStyle()).help(item.rawValue)
            }
            Spacer()
            if let record = library.history.first {
                Button { library.selected = record.drama } label: {
                    HStack(spacing: 9) {
                        Cover(drama: record.drama).frame(width: 37, height: 49).clipShape(RoundedRectangle(cornerRadius: 6))
                        VStack(alignment: .leading, spacing: 5) {
                            Text(record.drama.title).lineLimit(1).font(.system(size: 13, weight: .semibold))
                            Text("续看第 \(record.episode) 集").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                    }.padding(8).background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 12))
                }.buttonStyle(HoverStyle()).help("继续播放" + record.drama.title)
            }
            SettingsLink {
                HStack(spacing: 13) {
                    Image(systemName: "gearshape").font(.title3)
                    Text("设置").font(.system(size: 14, weight: .medium))
                    Spacer()
                }.padding(14).contentShape(Rectangle())
            }.buttonStyle(HoverStyle()).help("外观、播放与缓存设置")
        }
        .padding(.horizontal, 14).padding(.top, 44).padding(.bottom, 14)
        .frame(width: 186).background(.primary.opacity(0.028))
        .overlay(alignment: .trailing) { Rectangle().fill(.primary.opacity(0.06)).frame(width: 1) }
        .background(WindowDragSurface())
    }

    private var header: some View {
        HStack(spacing: 22) {
            Text(section == .local || query.isEmpty ? section.rawValue : "搜索")
                .font(.system(size: 24, weight: .bold))
            Spacer()
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(section == .local ? "搜索文件名或文件夹" : "搜索短剧", text: $input)
                    .textFieldStyle(.plain).focused($searching)
                    .onChange(of: input) {
                        if section == .local {
                            query = input.trimmingCharacters(in: .whitespacesAndNewlines)
                        }
                    }
                    .onSubmit {
                        let term = input.trimmingCharacters(in: .whitespacesAndNewlines)
                        query = term
                        if section != .local { library.recordSearch(term) }
                        searching = false
                        refreshID = UUID()
                    }
                if !input.isEmpty || !query.isEmpty {
                    Button(action: resetSearch) { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }.help("清空搜索")
                }
            }
            .padding(.horizontal, 14).frame(width: 290, height: 38)
            .background(.primary.opacity(0.055), in: Capsule())
            .background {
                Button("聚焦搜索") { searching = true }
                    .keyboardShortcut("f")
                    .buttonStyle(.plain)
                    .frame(width: 0, height: 0)
                    .opacity(0)
                    .accessibilityHidden(true)
            }
            .overlay(Capsule().stroke(searching ? Color.coral : Color.primary.opacity(0.06)))
        }
        .padding(.horizontal, 30).frame(height: 78)
        .background(WindowDragSurface())
    }

    private var recentSearches: some View {
        HStack(spacing: 8) {
            Text("最近搜索").font(.caption).foregroundStyle(.secondary)
            ForEach(library.searchHistory, id: \.self) { term in
                Button {
                    input = term
                    query = term
                    searching = false
                    library.recordSearch(term)
                    refreshID = UUID()
                } label: {
                    Text(term)
                        .font(.system(size: 12.5, weight: .medium))
                        .padding(.horizontal, 11).frame(height: 28)
                        .background(.primary.opacity(0.06), in: Capsule())
                }
                .buttonStyle(HoverStyle())
            }
            Spacer(minLength: 0)
            Button("清空") { library.clearSearchHistory() }
                .font(.caption).foregroundStyle(.secondary)
                .buttonStyle(.plain)
        }
        .padding(.horizontal, 30).padding(.bottom, 12)
    }

    private func resetSearch() {
        input = ""
        query = ""
        searching = false
    }

    private var localSortOrder: LocalSortOrder {
        LocalSortOrder(rawValue: localSort) ?? .name
    }

    private var localPlaybackQueue: [LocalVideo] {
        let displayed = local.files(matching: query, sortedBy: localSortOrder)
        if let current = local.current, local.files.indices.contains(current) {
            let active = local.files[current]
            if !displayed.contains(where: { $0.id == active.id }) {
                return local.files(matching: "", sortedBy: localSortOrder)
            }
        }
        return displayed
    }

    @ViewBuilder private var content: some View {
        if !query.isEmpty {
            Text("“\(query)” 的搜索结果").font(.title.bold()).lineLimit(1)
            FeedView(feed: .search(query))
        } else {
            switch section {
            case .home:
                Spotlight()
                HStack {
                    Text("正在热播").font(.system(size: 23, weight: .bold))
                    Spacer()
                    Button { chart = .hot; section = .charts; refreshID = UUID() } label: {
                        HStack(spacing: 5) { Text("查看榜单"); Image(systemName: "chevron.right").font(.caption) }
                    }.foregroundStyle(.secondary)
                }.padding(.top, 6)
                FeedView(feed: .chart(.hot))
            case .charts:
                HStack(spacing: 12) {
                    ForEach(Chart.allCases, id: \.self) { item in
                        Button { chart = item } label: {
                            Text(item.rawValue).font(.headline).padding(.horizontal, 18).padding(.vertical, 9)
                                .foregroundStyle(chart == item ? Color.white : .primary)
                                .background(chart == item ? .coral : Color.primary.opacity(0.08), in: Capsule())
                        }
                    }
                }
                FeedView(feed: .chart(chart)).id(chart)
            case .collections:
                FollowedAlbums()
            case .local:
                EmptyView()
            case .saved, .recent:
                let saved = section == .saved
                HStack {
                    if !saved && selectingHistory {
                        Button("取消") { selectingHistory = false; selectedHistory.removeAll() }.buttonStyle(.appSecondary)
                        Button("删除已选 (\(selectedHistory.count))") {
                            rememberHistoryUndo(library.removeHistory(ids: selectedHistory))
                            selectedHistory.removeAll()
                            selectingHistory = false
                        }.disabled(selectedHistory.isEmpty)
                        Spacer()
                    } else if !saved && confirmingHistoryClear {
                        Text("确定清空全部观看记录？").font(.system(size: 13, weight: .semibold))
                        Spacer()
                        Button("取消") { confirmingHistoryClear = false }.buttonStyle(.appSecondary)
                        Button { clearHistory() } label: {
                            Text("清空").font(.system(size: 13, weight: .semibold))
                                .padding(.horizontal, 14).frame(height: 34)
                                .foregroundStyle(.white).background(Color.coral, in: Capsule())
                        }
                    } else {
                        if !saved, historyUndo != nil {
                            Button {
                                if let snapshot = historyUndo { library.restoreHistory(snapshot) }
                                historyUndo = nil
                            } label: {
                                Label("撤销删除", systemImage: "arrow.uturn.backward")
                            }.foregroundStyle(Color.coral)
                        }
                        Spacer()
                        if !saved && !library.history.isEmpty {
                            Button("多选") { selectingHistory = true }.foregroundStyle(.secondary)
                            Button("清空历史") { confirmingHistoryClear = true }.foregroundStyle(.secondary)
                        }
                    }
                }
                if saved {
                    if library.favorites.isEmpty {
                        ContentUnavailableView("还没有收藏的短剧", systemImage: "bookmark").frame(height: 340)
                    } else {
                        DramaGrid(items: library.favorites)
                    }
                } else if library.history.isEmpty {
                    ContentUnavailableView("还没有观看记录", systemImage: "clock").frame(height: 340)
                } else {
                    HistoryBrowser(selecting: selectingHistory, selectedIDs: selectedHistory,
                                   toggleSelection: { ids in
                        let allSelected = ids.isSubset(of: selectedHistory)
                        if allSelected { selectedHistory.subtract(ids) }
                        else { selectedHistory.formUnion(ids) }
                    }, removeHistory: { ids in
                        rememberHistoryUndo(library.removeHistory(ids: ids))
                    })
                }
            }
        }
    }

    private func clearHistory() {
        let snapshot = library.clearHistory()
        confirmingHistoryClear = false
        rememberHistoryUndo(snapshot)
    }

    private func rememberHistoryUndo(_ snapshot: [ProgressRecord]) {
        guard !snapshot.isEmpty else { return }
        historyUndo = snapshot
        let token = UUID()
        historyUndoToken = token
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(10))
            if historyUndoToken == token { historyUndo = nil }
        }
    }

    private func consumeOpenRequest() {
        guard let urls = opener.take() else { return }
        openLocal(urls)
    }

    private func openLocal(_ urls: [URL]) {
        let existing = urls.filter { FileManager.default.fileExists(atPath: $0.path) }
        let folders = existing.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
        let files = existing.filter { !folders.contains($0) && LocalPlaylist.supports($0) }
        if let folder = folders.first {
            local.open(folder: folder)
        } else if !files.isEmpty {
            local.open(files: files)
        } else {
            return
        }
        library.selected = nil
        resetSearch()
        section = .local
    }

    private func chooseLocal(folder: Bool) {
        guard let window = window.window else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = folder
        panel.canChooseFiles = !folder
        panel.allowsMultipleSelection = !folder
        if !folder { panel.allowedContentTypes = LocalPlaylist.videoTypes }
        panel.beginSheetModal(for: window) { result in
            guard result == .OK else { return }
            let urls = panel.urls
            Task { @MainActor in
                if folder, let url = urls.first { openLocal([url]) }
                else { openLocal(urls) }
            }
        }
    }
}

struct WindowDragSurface: View {
    @Environment(WindowState.self) private var window
    var body: some View {
        Color.clear.contentShape(Rectangle())
            .onTapGesture(count: 2) { window.maximize() }
            .simultaneousGesture(WindowDragGesture())
    }
}

struct Retry: View {
    let message: String
    let action: () -> Void
    var body: some View {
        VStack(spacing: 14) {
            Text(message).foregroundStyle(.secondary)
            Button("重试", action: action).buttonStyle(.appSecondary).keyboardShortcut(.defaultAction)
        }.frame(maxWidth: .infinity, minHeight: 155)
    }
}
