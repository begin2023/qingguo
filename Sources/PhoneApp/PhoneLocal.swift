import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

// Keep the original picker URLs alive throughout scanning and playback. A
// normalized path alone cannot reopen a directory granted by the Files app.
private final class PhoneLocalAccess {
    private struct Selection: Codable {
        let folder: Bool
        let bookmarks: [Data]
    }

    private static let file = URL.applicationSupportDirectory.appending(path: PhoneTestEnvironment.localAccessFile)
    private let scoped: [URL]
    let urls: [URL]
    let folder: Bool

    init(urls: [URL], folder: Bool) {
        self.folder = folder
        self.urls = urls
        scoped = urls.filter { $0.startAccessingSecurityScopedResource() }
    }

    deinit { scoped.forEach { $0.stopAccessingSecurityScopedResource() } }

    static func restore() throws -> PhoneLocalAccess? {
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        let selection = try PropertyListDecoder().decode(Selection.self, from: Data(contentsOf: file))
        let urls = try selection.bookmarks.map { data in
            var stale = false
            return try URL(resolvingBookmarkData: data, options: .withoutUI, relativeTo: nil, bookmarkDataIsStale: &stale)
        }
        guard !urls.isEmpty else { return nil }
        return PhoneLocalAccess(urls: urls, folder: selection.folder)
    }

    func save() throws {
        let bookmarks = try urls.map { try $0.bookmarkData(options: .minimalBookmark) }
        let data = try PropertyListEncoder().encode(Selection(folder: folder, bookmarks: bookmarks))
        try FileManager.default.createDirectory(at: Self.file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: Self.file, options: .atomic)
    }

    static func clear() {
        do { try FileManager.default.removeItem(at: file) }
        catch CocoaError.fileNoSuchFile { }
        catch { Diagnostics.record("local.access.clear.failed", error: error) }
    }
}

struct PhoneLocal: View {
    // Freeze the visible order while a directory refresh may still be running.
    private struct Queue: Identifiable {
        let id = UUID()
        let videos: [LocalVideo]
        let first: LocalVideo
    }

    let sync: PhoneSyncCoordinator
    @State private var library = LocalPlaylist(restorePaths: false)
    @State private var access: PhoneLocalAccess?
    @State private var restored = false
    @State private var importing = false
    @State private var folderMode = false
    @State private var message: String?
    @State private var search = ""
    @FocusState private var searchFocused: Bool
    @State private var sort = LocalSortOrder.name
    @State private var playing: Queue?
    @State private var showingMac = false

    var body: some View {
        NavigationStack {
            ZStack {
                if !library.files.isEmpty {
                    listing
                } else if library.isLoading {
                    ProgressView("正在扫描视频")
                } else {
                    empty
                }
            }
            .navigationDestination(isPresented: $showingMac) { PhoneLANView(client: sync.client) }
            .safeAreaInset(edge: .top, spacing: 0) {
                VStack(alignment: .center, spacing: 8) {
                    ZStack {
                        Text("本地视频")
                            .font(.title.bold())
                            .frame(maxWidth: .infinity, alignment: .center)
                            .accessibilityAddTraits(.isHeader)
                            .accessibilityIdentifier("localTitle")
                        HStack {
                            Spacer()
                            if access != nil {
                                Menu {
                                    importButtons
                                    Button("来自 Mac", systemImage: "macbook.and.iphone") {
                                        showingMac = true
                                    }
                                    if library.folder != nil {
                                        Button("重新扫描", systemImage: "arrow.clockwise") { library.refresh() }
                                    }
                                    Button("移除列表", systemImage: "xmark.circle", role: .destructive) {
                                        library.clear()
                                        access = nil
                                        search = ""
                                        PhoneLocalAccess.clear()
                                    }
                                } label: {
                                    Label("管理本地视频", systemImage: "ellipsis.circle")
                                }
                            }
                        }
                    }
                    if !library.files.isEmpty {
                        PhoneSearchBar(
                            text: $search,
                            prompt: "搜索视频或子文件夹",
                            focus: $searchFocused,
                            onSubmit: { searchFocused = false }
                        )
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 4)
                .padding(.bottom, 8)
                .background(Color(.systemBackground).ignoresSafeArea(edges: .top))
            }
            .toolbar(.hidden, for: .navigationBar)
        }
        .task {
            guard !restored else { return }
            restored = true
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-GuoguoUITestLocalFiles") {
                let documents = URL.documentsDirectory
                let files = ((try? FileManager.default.contentsOfDirectory(
                    at: documents, includingPropertiesForKeys: nil
                )) ?? [])
                    .filter(LocalPlaylist.supports)
                    .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
                if !files.isEmpty {
                    open(PhoneLocalAccess(urls: files, folder: false), restoring: false)
                    return
                }
            }
            #endif
            do {
                if let selection = try PhoneLocalAccess.restore() { open(selection, restoring: true) }
            } catch {
                message = "上次的文件无法访问，请重新选择文件夹或视频。"
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: folderMode ? [.folder] : [.movie],
                      allowsMultipleSelection: !folderMode) { result in
            switch result {
            case .success(let urls):
                if !urls.isEmpty { open(PhoneLocalAccess(urls: urls, folder: folderMode), restoring: false) }
            case .failure(let error):
                if (error as? CocoaError)?.code != .userCancelled { message = error.localizedDescription }
            }
        }
        .alert("本地视频", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("知道了", role: .cancel) {}
        } message: { Text(message ?? "") }
        .phonePlayerCover(item: $playing) { queue in
            PhoneLocalPlayer(library: library, videos: queue.videos, first: queue.first)
        }
    }

    private func open(_ selection: PhoneLocalAccess, restoring: Bool) {
        access = selection
        search = ""
        if selection.folder {
            library.open(folder: selection.urls.first, restoring: restoring)
        } else {
            library.open(files: selection.urls, restoring: restoring || selection.urls.count > 1)
        }
        do { try selection.save() }
        catch {
            if !restoring { PhoneLocalAccess.clear() }
            Diagnostics.record("local.access.save.failed", error: error)
        }
        if !selection.folder, !restoring, library.files.count == 1, let video = library.files.first {
            playing = Queue(videos: [video], first: video)
        }
    }

    private var empty: some View {
        ContentUnavailableView {
            Label(access == nil ? "打开本地视频" : "没有可播放的视频", systemImage: "folder.fill")
        } description: {
            Text(library.skipped ? "部分文件无法访问，请重新选择文件夹。" : "从「文件」中选取视频，或打开文件夹连续播放。")
        } actions: {
            VStack(spacing: 12) {
                localAction("打开文件夹", systemImage: "folder",
                            identifier: "localOpenFolder", prominent: true) {
                    folderMode = true
                    importing = true
                }
                localAction("选择视频", systemImage: "film", identifier: "localPickVideo") {
                    folderMode = false
                    importing = true
                }
                localAction("来自 Mac", systemImage: "macbook.and.iphone",
                            identifier: "localFromMac") {
                    showingMac = true
                }
            }
        }
    }

    private func localAction(
        _ title: String,
        systemImage: String,
        identifier: String,
        prominent: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.headline)
                .frame(width: 210, height: 46)
                .foregroundStyle(prominent ? Color.white : Color.coral)
                .background(
                    prominent ? Color.coral : Color.coral.opacity(0.16),
                    in: Capsule()
                )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier)
    }

    @ViewBuilder private var importButtons: some View {
        Button("打开文件夹", systemImage: "folder") { folderMode = true; importing = true }
        Button("选择视频", systemImage: "film") { folderMode = false; importing = true }
    }

    private var listing: some View {
        let videos = library.files(matching: search, sortedBy: sort)
        return List {
            if library.skipped { Text("已跳过部分无法访问的文件").font(.footnote).foregroundStyle(.secondary) }
            if search.isEmpty, let index = library.lastPlayedIndex,
               let progress = library.progress(for: library.files[index].url), !progress.completed, progress.seconds > 1 {
                let video = library.files[index]
                Button { playing = Queue(videos: videos, first: video) } label: {
                    Label("继续播放 · \(video.url.lastPathComponent)", systemImage: "play.circle.fill")
                        .lineLimit(1).truncationMode(.middle)
                }
            }
            Section {
                ForEach(videos) { video in
                    Button { playing = Queue(videos: videos, first: video) } label: {
                        HStack(spacing: 14) {
                            PhoneLocalPoster(video: video)
                            VStack(alignment: .leading, spacing: 6) {
                                Text(video.url.deletingPathExtension().lastPathComponent)
                                    .font(.headline).lineLimit(2).truncationMode(.middle)
                                let path = library.relativePath(for: video)
                                if path.contains("/") {
                                    Text((path as NSString).deletingLastPathComponent)
                                        .lineLimit(1).truncationMode(.middle).font(.caption).foregroundStyle(.secondary)
                                }
                                HStack {
                                    Text(ByteCountFormatter.string(fromByteCount: video.identity.size, countStyle: .file))
                                    if let p = library.progress(for: video.url), p.duration > 0 {
                                        Text(p.completed ? "已看完" : "已看 \(min(100, Int(p.seconds / p.duration * 100)))%")
                                            .foregroundStyle(.tint)
                                    }
                                }
                                .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("localVideoRow")
                }
            } header: {
                HStack {
                    Text("\(library.folder?.lastPathComponent ?? "播放列表") · \(videos.count)")
                        .lineLimit(1).truncationMode(.middle)
                    if library.isLoading { ProgressView().controlSize(.small) }
                    Spacer()
                    Menu {
                        Picker("排序", selection: $sort) {
                            ForEach(LocalSortOrder.allCases) { Text($0.label).tag($0) }
                        }
                    } label: { Label(sort.label, systemImage: "arrow.up.arrow.down") }
                }
                .textCase(nil)
            }
        }
        .listStyle(.plain)
        .scrollDismissesKeyboard(.interactively)
        .overlay { if videos.isEmpty { ContentUnavailableView.search(text: search) } }
    }
}

private struct PhoneLocalPoster: View {
    let video: LocalVideo
    @State private var image: UIImage?
    private static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.totalCostLimit = 8_000_000
        return cache
    }()

    var body: some View {
        ZStack {
            Rectangle().fill(Color.secondary.opacity(0.1))
            if let image {
                Image(uiImage: image).resizable().scaledToFit()
            } else {
                Image(systemName: "play.rectangle").font(.title2).foregroundStyle(.secondary)
            }
        }
        .frame(width: 104, height: 68)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .task(id: video.thumbnailID) {
            let key = video.thumbnailID as NSString
            image = Self.cache.object(forKey: key)
            guard image == nil else { return }
            // Scrolling the library should never download an entire iCloud directory.
            if let state = try? video.url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]),
               state.ubiquitousItemDownloadingStatus == .notDownloaded { return }
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: video.url))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 312, height: 204)
            guard let (cg, _) = try? await generator.image(at: CMTime(seconds: 0.3, preferredTimescale: 600)),
                  !Task.isCancelled else { return }
            let poster = UIImage(cgImage: cg)
            Self.cache.setObject(poster, forKey: key, cost: cg.bytesPerRow * cg.height)
            image = poster
        }
    }
}
