import AVFoundation
import Observation
import Openhongguo

#if os(iOS)
@MainActor
enum PhonePlaybackAudio {
    static func configure() {
        let session = AVAudioSession.sharedInstance()
        guard session.category != .playback || session.mode != .default else { return }
        do {
            // Respect media volume in Silent Mode without adding movie audio processing.
            // AVPlayer activates the session when playback starts.
            try session.setCategory(.playback, mode: .default)
        } catch {
            Diagnostics.record("phone.audio.configure.failed", error: error)
        }
    }
}
#endif

/// One instance per series. The screen owns the async playback task and calls
/// stop() on dismissal. Requests can overlap during a swipe or quality change.
@MainActor @Observable
final class PhonePlayback {
    let drama: Drama
    let library: Library
    private(set) var player = AVPlayer()
    private(set) var episodes: [Episode] = []
    private(set) var current: Episode?
    private(set) var movie: Movie?
    private(set) var resolutions: [Int] = []
    private(set) var ready = false
    private(set) var download = 0.0
    private(set) var upcoming: EpisodePreload?
    private var request = UUID()
    private var durationHint = 0
    private var ended = false
    private var active = true
    private var checkpoint = OnlinePlaybackCheckpoint()

    var next: Episode? {
        guard let current else { return nil }
        return episodes.first { $0.playable && $0.number > current.number }
    }

    var previous: Episode? {
        guard let current else { return nil }
        return episodes.last { $0.playable && $0.number < current.number }
    }

    init(drama: Drama, library: Library) {
        self.drama = drama
        self.library = library
    }

    func play(_ target: Episode? = nil, quality: Int, diskMB: Int, rate: PlaybackRate, paused: Bool = false) async throws {
        if let latest = try await prepare(target, quality: quality, diskMB: diskMB, rate: rate, paused: paused) {
            _ = try await prepare(latest, quality: quality, diskMB: diskMB, rate: rate, paused: paused)
        }
    }

    private func prepare(_ target: Episode?, quality: Int, diskMB: Int, rate: PlaybackRate, paused: Bool) async throws -> Episode? {
        try Task.checkCancellation()
        let startFromBeginning = library.autoplayStartFromBeginning == drama.id &&
            (target == nil || target?.id == episodes.first(where: \.playable)?.id)
        if let target, !target.playable || !episodes.contains(where: { $0.id == target.id }) {
            throw PlayerError.unavailable
        }
        if let upcoming, upcoming.episode.id != target?.id || upcoming.quality != quality || upcoming.disk != diskMB {
            discardPreload()
        }
        releaseMovie()
        let id = UUID()
        request = id
        current = target
        resolutions = []
        do {
            if episodes.isEmpty {
                let seriesID = drama.id
                let client = library.client
                let list = try await EpisodeList.all { cursor in
                    try await client.listEpisodes(seriesID, options: .init(cursor: cursor))
                }
                try check(id)
                episodes = list
            }
            guard let episode = target ?? (startFromBeginning ? episodes.first(where: \.playable) : library.resumeEpisode(in: episodes, for: drama)) else {
                throw PlayerError.unavailable
            }
            current = episode
            let preload = upcoming
            upcoming = nil
            let loaded: Movie
            if let prepared = await preload?.take() {
                if request == id {
                    resolutions = prepared.resolutions
                    durationHint = prepared.duration
                }
                loaded = prepared.movie
            } else {
                try check(id)
                let result = try await library.client.resolvePlayback(episode.id)
                try check(id)
                resolutions = result.playback.resolutions
                durationHint = result.playback.durationSeconds
                loaded = try await Media.shared.load(result, quality: quality, budget: diskMB * Limits.mb, attempt: id) { [weak self] fraction in
                    Task { @MainActor [weak self] in
                        guard let self, request == id, movie == nil else { return }
                        download = fraction
                    }
                }
            }
            guard !Task.isCancelled, request == id else {
                loaded.removeTemporaryFile(attempt: id)
                throw CancellationError()
            }
            movie = loaded
            let item = AVPlayerItem(url: loaded.url)
            if player.status == .failed { player = AVPlayer() }
            player.replaceCurrentItem(with: item)
            let deadline = ContinuousClock.now + .seconds(30)
            while item.status == .unknown {
                guard ContinuousClock.now < deadline else { throw PlayerError.timeout }
                try await Task.sleep(for: .milliseconds(50))
                try check(id)
            }
            guard item.status == .readyToPlay else { throw item.error ?? PlayerError.invalidVideo }
            if target == nil, !startFromBeginning, let latest = library.resumeEpisode(in: episodes, for: drama), latest.id != episode.id {
                return latest
            }
            if !startFromBeginning, let record = library.progress(drama), record.episode == episode.number,
               !record.completedEpisodes.contains(episode.number), record.seconds > 1,
               duration <= 0 || record.seconds + 2 < duration {
                let time = CMTime(seconds: record.seconds, preferredTimescale: 600)
                _ = await player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
                try check(id)
            }
            player.applyPlaybackRate(rate)
            ready = true
            if startFromBeginning, library.autoplayStartFromBeginning == drama.id { library.autoplayStartFromBeginning = nil }
            if active && !paused { player.play() }
            else { save() }
            return nil
        } catch {
            // A replaced task can still receive a network failure after the new
            // episode has started. It no longer owns the player or error UI.
            guard id == request else { throw CancellationError() }
            stop()
            try Task.checkCancellation()
            if !(error is CancellationError) {
                Diagnostics.record("phone.play.failed", attempt: id, error: error)
            }
            throw error
        }
    }

    private func check(_ id: UUID) throws {
        try Task.checkCancellation()
        guard request == id else { throw CancellationError() }
    }

    private var duration: Double {
        let seconds = player.currentItem?.duration.seconds ?? 0
        return seconds.isFinite && seconds > 0 ? seconds : Double(durationHint)
    }

    func updatePreload(enabled: Bool, quality: Int, diskMB: Int) {
        if !enabled || upcoming?.quality != quality || upcoming?.disk != diskMB { discardPreload() }
        guard enabled, active, ready, !ended, upcoming == nil, let next,
              player.timeControlStatus == .playing, player.currentTime().seconds >= 2 else { return }
        upcoming = EpisodePreload(client: library.client, episode: next, quality: quality, disk: diskMB, parent: request)
    }

    private func discardPreload() {
        upcoming?.discard()
        upcoming = nil
    }

    func resumeTarget() -> OnlinePlaybackCheckpoint.Resume? {
        checkpoint.resume(library, drama: drama, episodes: episodes, current: current, seconds: player.currentTime().seconds)
    }

    func save() {
        guard ready, let current, player.currentItem?.status == .readyToPlay else { return }
        let seconds = player.currentTime().seconds
        if ended && duration > 0 && seconds + 2 >= duration { return }
        ended = false
        checkpoint.record(library, drama: drama, episode: current.number, seconds: seconds, duration: duration)
    }

    func finished(_ item: AVPlayerItem, autoplay: Bool) -> Episode? {
        guard ready, item === player.currentItem, let current else { return nil }
        ended = true
        library.markCompleted(drama, episode: current.number, duration: duration)
        return autoplay && active ? next : nil
    }

    func setActive(_ active: Bool) {
        self.active = active
        if !active {
            player.pause()
            save()
            discardPreload()
        }
    }

    func stop() {
        discardPreload()
        releaseMovie()
        request = UUID()
    }

    private func releaseMovie() {
        player.pause()
        save()
        checkpoint = OnlinePlaybackCheckpoint()
        player.currentItem?.cancelPendingSeeks()
        player.replaceCurrentItem(with: nil)
        movie?.removeTemporaryFile(attempt: request)
        movie = nil
        ready = false
        ended = false
        download = 0
    }
}
