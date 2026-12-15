import AVFoundation
import Observation
import UniformTypeIdentifiers

@MainActor @Observable
final class LocalPlaylist {
    nonisolated static let videoTypes: [UTType] = {
        let types: [UTType]
        if #available(macOS 27, *) {
            types = AVURLAsset.audiovisualContentTypes
        } else {
            types = AVURLAsset.audiovisualTypes().compactMap { UTType($0.rawValue) }
        }
        return types.filter { $0.conforms(to: .movie) }
    }()

    nonisolated static func supports(_ url: URL) -> Bool {
        guard let type = UTType(filenameExtension: url.pathExtension) else { return false }
        return type.conforms(to: .movie)
    }

    private let store: LocalPlaybackStore
    private var state: LocalPlaybackState
    private var directory: VideoDirectory?
    private var loading: Task<Void, Never>?
    private var restoreTask: Task<Void, Never>?
    private(set) var folder: URL?
    private(set) var files: [URL] = []
    private(set) var skipped = false
    private(set) var lastPlayedPath: String?
    private(set) var session = UUID()
    var current: Int? {
        didSet {
            guard let current, files.indices.contains(current) else { return }
            lastPlayedPath = files[current].path
            persistPlaylist()
        }
    }
    var hasMore: Bool { directory != nil }
    var isLoading: Bool { loading != nil }
    var lastPlayedIndex: Int? {
        guard let lastPlayedPath else { return nil }
        return files.firstIndex { $0.path == lastPlayedPath }
    }

    init() {
        let store = LocalPlaybackStore()
        let state = store.load()
        self.store = store
        self.state = state
        if let snapshot = state.playlist {
            restoreTask = Task { [weak self] in
                await self?.restore(snapshot)
            }
        }
    }

    func open(files: [URL] = [], folder: URL? = nil) {
        restoreTask?.cancel()
        restoreTask = nil
        loading?.cancel()
        loading = nil
        skipped = false
        session = UUID()
        self.folder = folder
        directory = folder.map(VideoDirectory.init)
        var seen = Set<String>()
        self.files = files.filter { seen.insert($0.standardizedFileURL.path).inserted }
            .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        current = self.files.indices.first
        lastPlayedPath = current.map { self.files[$0].path }
        persistPlaylist()
        loadMore()
    }

    func clear() {
        restoreTask?.cancel()
        restoreTask = nil
        loading?.cancel()
        loading = nil
        directory = nil
        session = UUID()
        folder = nil
        files = []
        current = nil
        skipped = false
        lastPlayedPath = nil
        persistPlaylist()
    }

    func loadMore() {
        guard let directory, loading == nil else { return }
        loading = Task { [weak self] in
            do {
                let page = try await directory.nextPage()
                guard let self, !Task.isCancelled else { return }
                var seen = Set(files.map(\.standardizedFileURL.path))
                files.append(contentsOf: page.files.filter {
                    seen.insert($0.standardizedFileURL.path).inserted && FileManager.default.fileExists(atPath: $0.path)
                })
                skipped = skipped || page.skipped
                if !page.more { self.directory = nil }
                persistPlaylist()
            } catch {
                guard let self, !Task.isCancelled else { return }
                skipped = true
                self.directory = nil
            }
            self?.loading = nil
        }
    }

    func progress(for url: URL) -> LocalVideoProgress? {
        state.progress[url.standardizedFileURL.path]
    }

    private func validatedProgress(for url: URL) -> LocalVideoProgress? {
        let key = url.standardizedFileURL.path
        guard let saved = state.progress[key], let identity = LocalFileIdentity.read(url) else { return nil }
        guard saved.size == identity.size, abs(saved.modifiedAt - identity.modifiedAt) < 0.001 else {
            state.progress.removeValue(forKey: key)
            store.save(state)
            return nil
        }
        return saved
    }

    func resumePosition(for url: URL, duration: Double) -> Double? {
        guard duration > 5, let progress = validatedProgress(for: url), !progress.completed,
              progress.seconds > 1, progress.seconds + 5 < duration else { return nil }
        return progress.seconds
    }

    func record(_ url: URL, seconds: Double, duration: Double, completed: Bool = false) {
        guard let identity = LocalFileIdentity.read(url) else { return }
        let key = url.standardizedFileURL.path
        let previous = validatedProgress(for: url)
        let position = max(0, seconds)
        let total = max(0, duration)
        var isCompleted = completed || (previous?.completed ?? false)
        if total > 0 {
            if completed || position >= total - 2 { isCompleted = true }
            else if position > 1 && position < total - 2 { isCompleted = false }
        }
        state.progress[key] = LocalVideoProgress(
            path: key, size: identity.size, modifiedAt: identity.modifiedAt,
            seconds: position, duration: total, completed: isCompleted, updatedAt: .now
        )
        if state.progress.count > 500 {
            let keep = state.progress.sorted { $0.value.updatedAt > $1.value.updatedAt }.prefix(500)
            state.progress = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
        }
        store.save(state)
    }

    private func persistPlaylist() {
        state.playlist = LocalPlaylistSnapshot(
            folderPath: folder?.path,
            filePaths: files.map(\.path),
            lastPlayedPath: lastPlayedPath
        )
        store.save(state)
    }

    private struct RestoredPlaylist: Sendable {
        let folder: URL?
        let files: [URL]
        let lastPlayedPath: String?
        let progress: [String: LocalVideoProgress]
        let progressChanged: Bool
        let cleaned: Bool
    }

    private func restore(_ snapshot: LocalPlaylistSnapshot) async {
        let savedProgress = state.progress
        let restored = await Task.detached(priority: .utility) {
            let manager = FileManager.default
            var folder: URL?
            if let path = snapshot.folderPath {
                var isDirectory: ObjCBool = false
                if manager.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue {
                    folder = URL(filePath: path, directoryHint: .isDirectory)
                }
            }
            var seen = Set<String>()
            var files: [URL] = []
            for path in snapshot.filePaths {
                var isDirectory: ObjCBool = false
                guard manager.fileExists(atPath: path, isDirectory: &isDirectory), !isDirectory.boolValue else { continue }
                let url = URL(filePath: path, directoryHint: .notDirectory)
                if seen.insert(url.standardizedFileURL.path).inserted { files.append(url) }
            }
            let lastPlayed = snapshot.lastPlayedPath.flatMap { path in files.first { $0.path == path }?.path }
            let cleaned = folder?.path != snapshot.folderPath
                || files.count != snapshot.filePaths.count
                || lastPlayed != snapshot.lastPlayedPath
            var progress: [String: LocalVideoProgress] = [:]
            for (key, saved) in savedProgress {
                let url = URL(filePath: key, directoryHint: .notDirectory)
                if let identity = LocalFileIdentity.read(url),
                   identity.size == saved.size,
                   abs(identity.modifiedAt - saved.modifiedAt) < 0.001 {
                    progress[key] = saved
                }
            }
            return RestoredPlaylist(
                folder: folder, files: files, lastPlayedPath: lastPlayed, progress: progress,
                progressChanged: progress.count != savedProgress.count, cleaned: cleaned
            )
        }.value
        guard !Task.isCancelled else { return }
        restoreTask = nil
        folder = restored.folder
        files = restored.files
        lastPlayedPath = restored.lastPlayedPath
        if restored.progressChanged { state.progress = restored.progress }
        if let folder { directory = VideoDirectory(root: folder) }
        if restored.cleaned { persistPlaylist() }
        else if restored.progressChanged { store.save(state) }
        if folder != nil { loadMore() }
    }

}
