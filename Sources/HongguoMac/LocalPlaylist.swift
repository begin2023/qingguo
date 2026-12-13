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

    private var directory: VideoDirectory?
    private var loading: Task<Void, Never>?
    private(set) var folder: URL?
    private(set) var files: [URL] = []
    private(set) var skipped = false
    var current: Int?
    var hasMore: Bool { directory != nil }
    var isLoading: Bool { loading != nil }

    func open(files: [URL] = [], folder: URL? = nil) {
        loading?.cancel()
        loading = nil
        skipped = false
        self.folder = folder
        directory = folder.map(VideoDirectory.init)
        self.files = files.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        current = files.indices.first
        loadMore()
    }

    func loadMore() {
        guard let directory, loading == nil else { return }
        loading = Task { [weak self] in
            do {
                let page = try await directory.nextPage()
                guard let self, !Task.isCancelled else { return }
                files.append(contentsOf: page.files)
                skipped = skipped || page.skipped
                if !page.more { self.directory = nil }
            } catch {
                guard let self, !Task.isCancelled else { return }
                skipped = true
                self.directory = nil
            }
            self?.loading = nil
        }
    }
}
