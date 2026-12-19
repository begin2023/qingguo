import Openhongguo

@MainActor
struct OnlinePlaybackCheckpoint {
    enum Resume: Equatable {
        case seek(Double)
        case episode(Episode)
    }

    private var last: (episode: Int, seconds: Double)?

    private func unchanged(episode: Int, seconds: Double) -> Bool {
        guard let last else { return false }
        return last.episode == episode && abs(last.seconds - seconds) < 0.01
    }

    mutating func record(_ library: Library, drama: Drama, episode: Int, seconds: Double, duration: Double) {
        guard seconds.isFinite, seconds >= 0, !unchanged(episode: episode, seconds: seconds) else { return }
        last = (episode, seconds)
        if let saved = library.progress(drama), unchanged(episode: saved.episode, seconds: saved.seconds) { return }
        library.record(drama, episode: episode, seconds: seconds, duration: duration.isFinite ? duration : 0)
    }

    func resume(_ library: Library, drama: Drama, episodes: [Episode], current: Episode?, seconds: Double) -> Resume? {
        guard let current, unchanged(episode: current.number, seconds: seconds),
              let saved = library.progress(drama), !unchanged(episode: saved.episode, seconds: saved.seconds),
              let target = library.resumeEpisode(in: episodes, for: drama) else { return nil }
        if target.id != current.id { return .episode(target) }
        guard saved.episode == current.number, !saved.completedEpisodes.contains(current.number) else { return nil }
        return .seek(saved.seconds)
    }
}
