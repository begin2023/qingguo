import AVFoundation
import Observation
import UniformTypeIdentifiers

enum LocalSortOrder: String, CaseIterable, Identifiable {
    case name, modified, size

    var id: String { rawValue }

    var label: String {
        switch self {
        case .name: "名称"
        case .modified: "最近修改"
        case .size: "文件大小"
        }
    }
}

enum LocalVideoDeleteError: LocalizedError, Equatable {
    case missing
    case changed
    case notRegularFile

    var errorDescription: String? {
        switch self {
        case .missing: "这个视频已经不存在，请刷新列表。"
        case .changed: "文件在列表载入后发生了变化，请刷新后再试。"
        case .notRegularFile: "只能永久删除普通的本地视频文件。"
        }
    }
}

@MainActor @Observable
final class LocalPlaylist {
    nonisolated static let videoTypes: [UTType] = {
        let types: [UTType]
        if #available(macOS 27, iOS 26, *) {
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
    private var loading: Task<Void, Never>?
    private var scanToken: UUID?
    private var restoreTask: Task<Void, Never>?
    private(set) var folder: URL?
    private(set) var files: [LocalVideo] = []
    private(set) var skipped = false
    private(set) var lastPlayedPath: String?
    private(set) var session = UUID()
    var progressDidChange: ((URL, LocalVideoProgress) -> Void)?
    var current: Int? {
        didSet {
            guard let current, files.indices.contains(current) else { return }
            lastPlayedPath = files[current].url.path
            persistPlayback()
        }
    }
    var isLoading: Bool { loading != nil }
    var lastPlayedIndex: Int? {
        guard let lastPlayedPath else { return nil }
        return files.firstIndex { $0.url.path == lastPlayedPath }
    }

    init(store: LocalPlaybackStore = LocalPlaybackStore(), restorePaths: Bool = true) {
        let state = store.load()
        self.store = store
        self.state = state
        lastPlayedPath = state.lastPlayedPath ?? state.playlist?.lastPlayedPath
        // iOS restores security-scoped bookmarks before it can read the files.
        if restorePaths, let snapshot = state.playlist {
            restoreTask = Task { [weak self] in
                await self?.restore(snapshot)
            }
        }
    }

    func open(files: [URL] = [], folder: URL? = nil, restoring: Bool = false) {
        let folder = folder?.resolvingSymlinksInPath().standardizedFileURL
        restoreTask?.cancel()
        restoreTask = nil
        if let folder, Self.sameFolder(self.folder, folder) {
            skipped = false
            scan(folder)
            return
        }
        cancelScan()
        skipped = false
        session = UUID()
        self.folder = folder

        if let folder {
            self.files = []
            current = nil
            if !restoring { lastPlayedPath = nil }
            persistIndex()
            persistPlayback()
            scan(folder, restoring: restoring)
            return
        }

        var seen = Set<String>()
        let direct = files.compactMap { url -> LocalVideo? in
            let path = url.standardizedFileURL.path
            guard seen.insert(path).inserted, let identity = LocalFileIdentity.read(url) else { return nil }
            return LocalVideo(url: url, identity: identity)
        }.sorted { $0.url.path.localizedStandardCompare($1.url.path) == .orderedAscending }
        self.files = direct
        if restoring {
            current = nil
            restoreLastPlayedPath()
        } else {
            lastPlayedPath = direct.first?.url.path
            current = direct.indices.first
        }
        persistIndex()
        persistPlayback()
    }

    func refresh() {
        guard let folder else { return }
        skipped = false
        scan(folder)
    }

    func files(matching query: String, sortedBy order: LocalSortOrder) -> [LocalVideo] {
        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        let matched = terms.isEmpty ? files : files.filter { video in
            let searchable = searchableText(for: video)
            return terms.allSatisfy { searchable.localizedCaseInsensitiveContains($0) }
        }
        switch order {
        case .name:
            return matched
        case .modified:
            return matched.sorted {
                if $0.identity.modifiedAt != $1.identity.modifiedAt {
                    return $0.identity.modifiedAt > $1.identity.modifiedAt
                }
                return $0.url.path.localizedStandardCompare($1.url.path) == .orderedAscending
            }
        case .size:
            return matched.sorted {
                if $0.identity.size != $1.identity.size {
                    return $0.identity.size > $1.identity.size
                }
                return $0.url.path.localizedStandardCompare($1.url.path) == .orderedAscending
            }
        }
    }

    func relativePath(for video: LocalVideo) -> String {
        let path = video.url.path
        if let folder {
            let prefix = folder.path.hasSuffix("/") ? folder.path : folder.path + "/"
            if path.hasPrefix(prefix) {
                return String(path.dropFirst(prefix.count))
            }
            let folderParts = Array(folder.pathComponents.dropFirst())
            let fileParts = video.url.pathComponents
            if !folderParts.isEmpty, folderParts.count <= fileParts.count {
                for start in stride(from: fileParts.count - folderParts.count, through: 0, by: -1) {
                    if Array(fileParts[start..<(start + folderParts.count)]) == folderParts {
                        return fileParts[(start + folderParts.count)...].joined(separator: "/")
                    }
                }
            }
        }
        return video.url.lastPathComponent
    }

    private func searchableText(for video: LocalVideo) -> String {
        let relative = relativePath(for: video)
        guard let folder else { return relative }
        return "\(folder.lastPathComponent)/\(relative)"
    }

    private static func sameFolder(_ lhs: URL?, _ rhs: URL?) -> Bool {
        guard let lhs, let rhs else { return false }
        if lhs.standardizedFileURL.path == rhs.standardizedFileURL.path { return true }
        guard let left = try? FileManager.default.attributesOfItem(atPath: lhs.path),
              let right = try? FileManager.default.attributesOfItem(atPath: rhs.path) else { return false }
        return (left[.systemNumber] as? NSNumber) == (right[.systemNumber] as? NSNumber)
            && (left[.systemFileNumber] as? NSNumber) == (right[.systemFileNumber] as? NSNumber)
    }

    private static func sameLocation(_ lhs: URL, _ rhs: URL) -> Bool {
        if lhs.standardizedFileURL.path == rhs.standardizedFileURL.path { return true }
        return lhs.resolvingSymlinksInPath().standardizedFileURL.path
            == rhs.resolvingSymlinksInPath().standardizedFileURL.path
    }

    func clear() {
        restoreTask?.cancel()
        restoreTask = nil
        cancelScan()
        session = UUID()
        folder = nil
        files = []
        current = nil
        skipped = false
        lastPlayedPath = nil
        state.playlist = nil
        store.savePlaylist(nil)
        persistPlayback()
    }

    func removeDeletedFile(at url: URL) {
        let removed = files.indices.filter { Self.sameLocation(files[$0].url, url) }
        let oldCurrent = current
        if let oldCurrent, removed.contains(oldCurrent) {
            current = nil
        }
        for index in removed.reversed() {
            files.remove(at: index)
        }
        if let oldCurrent, !removed.contains(oldCurrent) {
            let removedBefore = removed.filter { $0 < oldCurrent }.count
            if removedBefore > 0 {
                let adjusted = oldCurrent - removedBefore
                current = files.indices.contains(adjusted) ? adjusted : nil
            }
        }
        let progressKeys = state.progress.keys.filter {
            Self.sameLocation(URL(filePath: $0), url)
        }
        for key in progressKeys {
            state.progress.removeValue(forKey: key)
        }
        let currentPath = current.flatMap {
            files.indices.contains($0) ? files[$0].url.path : nil
        }
        let lastPlayedChanged = lastPlayedPath.map {
            Self.sameLocation(URL(filePath: $0), url)
        } ?? false
        if lastPlayedChanged {
            lastPlayedPath = currentPath
        }
        guard !removed.isEmpty || !progressKeys.isEmpty || lastPlayedChanged else { return }
        if !removed.isEmpty {
            persistIndex()
        }
        persistPlayback()
        if let folder, loading != nil {
            scan(folder)
        }
    }

    func deletePermanently(_ video: LocalVideo) throws {
        let url = video.url.standardizedFileURL
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw LocalVideoDeleteError.missing
        }
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else {
            throw LocalVideoDeleteError.notRegularFile
        }
        guard let identity = LocalFileIdentity.read(url),
              identity.size == video.identity.size,
              abs(identity.modifiedAt - video.identity.modifiedAt) < 0.001 else {
            throw LocalVideoDeleteError.changed
        }
        try FileManager.default.removeItem(at: url)
        removeDeletedFile(at: url)
    }

    func progress(for url: URL) -> LocalVideoProgress? {
        state.progress[url.standardizedFileURL.path]
    }

    func progressEntries() -> [(url: URL, progress: LocalVideoProgress)] {
        state.progress.compactMap { path, saved in
            let url = URL(filePath: path, directoryHint: .notDirectory)
            guard let identity = LocalFileIdentity.read(url),
                  identity.size == saved.size,
                  abs(identity.modifiedAt - saved.modifiedAt) < 0.001 else { return nil }
            return (url, saved)
        }
    }

    private func validatedProgress(for url: URL) -> LocalVideoProgress? {
        let key = url.standardizedFileURL.path
        guard let saved = state.progress[key], let identity = LocalFileIdentity.read(url) else { return nil }
        guard saved.size == identity.size, abs(saved.modifiedAt - identity.modifiedAt) < 0.001 else {
            state.progress.removeValue(forKey: key)
            store.savePlayback(state)
            return nil
        }
        return saved
    }

    func resumePosition(for url: URL, duration: Double) -> Double? {
        guard duration > 5, let progress = validatedProgress(for: url), !progress.completed,
              progress.seconds > 1, progress.seconds + 5 < duration else { return nil }
        return progress.seconds
    }

    func record(
        _ url: URL,
        seconds: Double,
        duration: Double,
        completed: Bool = false,
        updatedAt: Date = .now
    ) {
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
        let updated = LocalVideoProgress(
            path: key, size: identity.size, modifiedAt: identity.modifiedAt,
            seconds: position, duration: total, completed: isCompleted, updatedAt: updatedAt
        )
        state.progress[key] = updated
        if state.progress.count > 500 {
            let keep = state.progress.sorted { $0.value.updatedAt > $1.value.updatedAt }.prefix(500)
            state.progress = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
        }
        store.savePlayback(state)
        progressDidChange?(url, updated)
    }

    private func persistIndex() {
        let snapshot = LocalPlaylistSnapshot(
            folderPath: folder?.path,
            filePaths: files.map { $0.url.path }
        )
        state.playlist = snapshot
        store.savePlaylist(snapshot)
    }

    private func persistPlayback() {
        state.lastPlayedPath = lastPlayedPath
        store.savePlayback(state)
    }

    private func cancelScan() {
        loading?.cancel()
        loading = nil
        scanToken = nil
    }

    // The picker and directory enumerator may spell the same file using
    // /var and /private/var. Match the same identity used by progress(for:).
    private func restoreLastPlayedPath() {
        guard let lastPlayedPath else { return }
        let id = URL(filePath: lastPlayedPath).standardizedFileURL.path
        self.lastPlayedPath = files.first { $0.id == id }?.url.path
    }

    private func scan(_ folder: URL, restoring: Bool = false) {
        loading?.cancel()
        let token = UUID()
        let session = session
        let directory = VideoDirectory(root: folder)
        scanToken = token
        loading = Task { [weak self] in
            let result: VideoDirectory.Scan?
            do {
                result = try await directory.scanAll()
            } catch {
                guard !Task.isCancelled else { return }
                result = nil
            }
            guard let self, !Task.isCancelled, self.scanToken == token, self.session == session else { return }
            if let result {
                let activePath = current.flatMap { files.indices.contains($0) ? files[$0].url.path : nil }
                files = result.files
                skipped = result.skipped
                if let activePath {
                    current = result.files.firstIndex { $0.url.path == activePath }
                } else {
                    current = nil
                }
                if restoring {
                    restoreLastPlayedPath()
                    persistPlayback()
                } else if let lastPlayedPath, !result.files.contains(where: { $0.url.path == lastPlayedPath }) {
                    self.lastPlayedPath = nil
                    persistPlayback()
                }
                persistIndex()
            } else {
                skipped = true
            }
            loading = nil
            scanToken = nil
        }
    }

    private struct RestoredPlaylist: Sendable {
        let folder: URL?
        let files: [LocalVideo]
        let lastPlayedPath: String?
        let progress: [String: LocalVideoProgress]
        let progressChanged: Bool
        let cleaned: Bool
    }

    private func restore(_ snapshot: LocalPlaylistSnapshot) async {
        let savedProgress = state.progress
        let savedLastPlayed = state.lastPlayedPath ?? snapshot.lastPlayedPath
        let validation = Task.detached(priority: .utility) { () throws -> RestoredPlaylist in
            let manager = FileManager.default
            var folder: URL?
            if let path = snapshot.folderPath {
                try Task.checkCancellation()
                var isDirectory: ObjCBool = false
                if manager.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue {
                    folder = URL(filePath: path, directoryHint: .isDirectory)
                        .resolvingSymlinksInPath().standardizedFileURL
                }
            }
            var seen = Set<String>()
            var files: [LocalVideo] = []
            for path in snapshot.filePaths {
                try Task.checkCancellation()
                var isDirectory: ObjCBool = false
                guard manager.fileExists(atPath: path, isDirectory: &isDirectory), !isDirectory.boolValue,
                      let identity = LocalFileIdentity.read(URL(filePath: path, directoryHint: .notDirectory)) else { continue }
                let url = URL(filePath: path, directoryHint: .notDirectory)
                if seen.insert(url.standardizedFileURL.path).inserted {
                    files.append(LocalVideo(url: url, identity: identity))
                }
            }
            let lastPlayed = savedLastPlayed.flatMap { path in
                files.first { $0.url.path == path }?.url.path
            }
            let cleaned = folder?.path != snapshot.folderPath
                || files.count != snapshot.filePaths.count
                || lastPlayed != savedLastPlayed
            var progress: [String: LocalVideoProgress] = [:]
            for (key, saved) in savedProgress {
                try Task.checkCancellation()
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
        }
        let restored: RestoredPlaylist
        do {
            restored = try await withTaskCancellationHandler {
                try await validation.value
            } onCancel: {
                validation.cancel()
            }
        } catch {
            return
        }
        guard !Task.isCancelled else { return }
        restoreTask = nil
        folder = restored.folder
        files = restored.files
        lastPlayedPath = restored.lastPlayedPath
        if restored.progressChanged { state.progress = restored.progress }
        if restored.cleaned {
            persistIndex()
            persistPlayback()
        } else if restored.progressChanged {
            store.savePlayback(state)
        }
        if let folder { scan(folder) }
    }
}
