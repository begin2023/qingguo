import SwiftUI
import Openhongguo
import UIKit

struct PhoneLibrary: View {
    @Environment(Library.self) private var library
    @State private var clear = false
    @State private var undo: [ProgressRecord] = []
    @State private var selectingHistory = false
    @State private var selectedHistory = Set<String>()
    @State private var expandedHistory = Set<String>()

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
                    ForEach(library.historyGroups) { group in
                        historyGroup(group)
                    }
                    if library.history.isEmpty {
                        ContentUnavailableView("还没有观看记录", systemImage: "clock.arrow.circlepath")
                    }
                } header: {
                    HStack {
                        Text("观看历史")
                        Spacer()
                        if selectingHistory {
                            Button("取消") { selectingHistory = false; selectedHistory.removeAll() }
                            Button("删除(\(selectedHistory.count))", role: .destructive) {
                                undo = library.removeHistory(ids: selectedHistory)
                                selectedHistory.removeAll()
                                selectingHistory = false
                            }.disabled(selectedHistory.isEmpty)
                        } else {
                            if !undo.isEmpty {
                                Button("撤销删除") { library.restoreHistory(undo); undo = [] }
                            }
                            if !library.history.isEmpty {
                                Button("多选") { selectingHistory = true }
                                Button("清空") { clear = true }
                            }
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
                Button("清空历史", role: .destructive) {
                    undo = library.clearHistory()
                    expandedHistory.removeAll()
                    selectedHistory.removeAll()
                }
            }
            .task(id: library.history.map(\.drama.id).joined(separator: "|")) {
                await library.discoverHistoryAlbums()
            }
        }
    }

    @ViewBuilder
    private func historyGroup(_ group: HistorySeasonGroup) -> some View {
        let expanded = expandedHistory.contains(group.id)
        let allSelected = group.recordIDs.isSubset(of: selectedHistory)
        let someSelected = !group.recordIDs.isDisjoint(with: selectedHistory)
        VStack(spacing: 0) {
            PhoneHistorySwipeRow(enabled: !selectingHistory) {
                undo = library.removeHistory(ids: group.recordIDs)
                expandedHistory.remove(group.id)
            } content: {
                let toggleExpanded = {
                    withAnimation(.snappy(duration: 0.22)) {
                        if expanded { expandedHistory.remove(group.id) }
                        else { expandedHistory.insert(group.id) }
                    }
                }
                let activate = {
                    if selectingHistory {
                        if allSelected { selectedHistory.subtract(group.recordIDs) }
                        else { selectedHistory.formUnion(group.recordIDs) }
                    } else if group.canExpand {
                        toggleExpanded()
                    } else {
                        library.selected = group.latest.drama
                    }
                }
                HStack(spacing: 0) {
                    HStack(spacing: 14) {
                        if selectingHistory {
                            Image(systemName: allSelected ? "checkmark.circle.fill"
                                  : someSelected ? "minus.circle.fill" : "circle")
                                .foregroundStyle(someSelected ? Color.coral : .secondary)
                        }
                        PhoneHistoryCover(drama: group.latest.drama)
                        VStack(alignment: .leading, spacing: 6) {
                            Text(group.title).font(.headline).lineLimit(2)
                            if group.canExpand {
                                Text("最新 \(group.latestSeasonTitle) · 看到第 \(group.latest.episode) 集")
                                    .font(.subheadline).foregroundStyle(.secondary)
                                    .lineLimit(1).minimumScaleFactor(0.84)
                                Text("已记录 \(group.records.count) 季")
                                    .font(.caption).foregroundStyle(.tertiary)
                            } else {
                                Text("看到第 \(group.latest.episode) 集")
                                    .font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                        Spacer(minLength: 6)
                        if !group.canExpand {
                            Image(systemName: "play.circle.fill").font(.title2).foregroundStyle(Color.coral)
                        }
                    }
                    .padding(.trailing, group.canExpand ? 4 : 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture(perform: activate)
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { activate() }
                    .accessibilityIdentifier(group.canExpand ? "historyGroup" : "historyRow")
                    if group.canExpand {
                        Button(action: toggleExpanded) {
                            Image(systemName: expanded ? "chevron.up" : "chevron.down")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .frame(width: 40, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(expanded ? "收起各季记录" : "展开各季记录")
                        .accessibilityIdentifier("historyGroupToggle-\(group.id)")
                    }
                }
                .padding(.vertical, 6)
            }
            if expanded, group.canExpand {
                Divider().padding(.leading, selectingHistory ? 70 : 64)
                ScrollView(.vertical) {
                    LazyVStack(spacing: 0) {
                        ForEach(group.records, id: \.drama.id) { record in
                            historySeason(group: group, record: record)
                        }
                    }
                }
                .frame(height: min(CGFloat(group.records.count) * 64, 256))
                .scrollBounceBehavior(.basedOnSize)
                .accessibilityIdentifier("historySeasonScroller")
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    private func historySeason(group: HistorySeasonGroup, record: ProgressRecord) -> some View {
        let selected = selectedHistory.contains(record.drama.id)
        return PhoneHistorySwipeRow(enabled: !selectingHistory) {
            undo = library.removeHistory(ids: [record.drama.id])
        } content: {
            let activate = {
                if selectingHistory {
                    if selected { selectedHistory.remove(record.drama.id) }
                    else { selectedHistory.insert(record.drama.id) }
                } else {
                    library.selected = record.drama
                }
            }
            HStack(spacing: 11) {
                if selectingHistory {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(selected ? Color.coral : .secondary)
                }
                PhoneHistoryCover(drama: record.drama, width: 38, height: 52)
                VStack(alignment: .leading, spacing: 4) {
                    Text(group.seasonTitle(for: record)).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Text("看到第 \(record.episode) 集").font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                Image(systemName: "play.circle.fill").font(.title3).foregroundStyle(Color.coral)
            }
            .padding(.leading, 16)
            .padding(.trailing, 12)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
            .onTapGesture(perform: activate)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { activate() }
            .accessibilityIdentifier("historySeasonRow-\(record.drama.id)")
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
    var width: CGFloat = 50
    var height: CGFloat = 68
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
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: 7))
    }
}

private struct PhoneHistorySwipeRow<Content: View>: View {
    let enabled: Bool
    let delete: () -> Void
    let content: Content

    @State private var revealed = false
    @State private var offset: CGFloat = 0
    private let actionWidth: CGFloat = 82

    init(enabled: Bool, delete: @escaping () -> Void, @ViewBuilder content: () -> Content) {
        self.enabled = enabled
        self.delete = delete
        self.content = content()
    }

    var body: some View {
        ZStack(alignment: .trailing) {
            content
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(.secondarySystemGroupedBackground))
                .offset(x: offset)
                .overlay {
                    if revealed {
                        Color.clear.contentShape(Rectangle()).onTapGesture { close() }
                    }
                }
            if enabled, offset < 0 {
                Button {
                    close()
                    delete()
                } label: {
                    Label("删除", systemImage: "trash")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: actionWidth)
                        .frame(maxHeight: .infinity)
                        .background(Color.red)
                }
                .buttonStyle(.plain)
                .contentShape(Rectangle())
                .zIndex(1)
            }
        }
        .clipped()
        .gesture(HorizontalSwipeGesture(
            changed: { translation in
                guard enabled else { return }
                let start = revealed ? -actionWidth : 0
                offset = max(-actionWidth, min(0, start + translation))
            },
            ended: { translation in
                guard enabled else { return }
                let start = revealed ? -actionWidth : 0
                revealed = start + translation < -actionWidth * 0.45
                snap()
            },
            cancelled: snap
        ))
        .onChange(of: enabled) {
            if !enabled { close() }
        }
        .accessibilityAction(named: "删除") {
            if enabled { delete() }
        }
    }

    private func snap() {
        withAnimation(.snappy(duration: 0.2)) {
            offset = revealed ? -actionWidth : 0
        }
    }

    private func close() {
        revealed = false
        withAnimation(.snappy(duration: 0.2)) { offset = 0 }
    }
}

private struct HorizontalSwipeGesture: UIGestureRecognizerRepresentable {
    let changed: (CGFloat) -> Void
    let ended: (CGFloat) -> Void
    let cancelled: () -> Void

    @MainActor final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer, let view = pan.view else {
                return false
            }
            let velocity = pan.velocity(in: view)
            return abs(velocity.x) > abs(velocity.y) * 1.2
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            true
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
        Coordinator()
    }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let recognizer = UIPanGestureRecognizer()
        recognizer.delegate = context.coordinator
        recognizer.maximumNumberOfTouches = 1
        recognizer.cancelsTouchesInView = true
        recognizer.delaysTouchesBegan = true
        return recognizer
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        let translation = recognizer.translation(in: recognizer.view).x
        switch recognizer.state {
        case .began, .changed: changed(translation)
        case .ended: ended(translation)
        case .cancelled, .failed: cancelled()
        default: break
        }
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
            if let result { library.rememberHistoryAlbum(result) }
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
