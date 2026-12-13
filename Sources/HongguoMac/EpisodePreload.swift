import AVFoundation
import Openhongguo

extension Playback {
    var resolutions: [Int] { Set(compatible.map(\.resolution).filter { $0 > 0 }).sorted(by: >) }
}

@MainActor @Observable
final class EpisodePreload {
    struct Prepared: Sendable {
        let movie: Movie
        let resolutions: [Int]
        let duration: Int
    }

    let episode: Episode
    let quality: Int
    let disk: Int
    let attempt = UUID()
    private(set) var status = "正在预载下一集"
    private var task: Task<Prepared?, Never>?

    init(client: OpenhongguoClient, episode: Episode, quality: Int, disk: Int, parent: UUID) {
        self.episode = episode
        self.quality = quality
        self.disk = disk
        task = Task(priority: .utility) { [weak self, attempt] in
            Diagnostics.record("preload.start", attempt: attempt, ["parent": parent.uuidString,
                "episode": episode.id, "number": String(episode.number), "quality": String(quality)])
            do {
                let result = try await client.resolvePlayback(episode.id)
                try Task.checkCancellation()
                let movie = try await Media.shared.load(result, quality: quality, budget: disk * Limits.mb,
                                                        attempt: attempt, prefetch: true)
                if Task.isCancelled {
                    movie.removeTemporaryFile(attempt: attempt)
                    return nil
                }
                self?.status = movie.url.isFileURL ? "下一集已缓存" : "下一集已解析"
                Diagnostics.record("preload.ready", attempt: attempt, ["local": String(movie.url.isFileURL)])
                return Prepared(movie: movie, resolutions: result.playback.resolutions, duration: result.playback.durationSeconds)
            } catch {
                self?.status = ""
                Diagnostics.record(Task.isCancelled ? "preload.cancelled" : "preload.failed", attempt: attempt, error: error)
                return nil
            }
        }
    }

    // The player takes ownership even if the download is still in flight.
    func take() async -> Prepared? {
        guard let task else { return nil }
        self.task = nil
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: { task.cancel() }
    }

    func discard() {
        guard let task else { return }
        self.task = nil
        task.cancel()
        Task { [attempt] in
            let prepared = await task.value
            prepared?.movie.removeTemporaryFile(attempt: attempt)
        }
    }
}
