import Foundation
import Openhongguo
import Testing
#if os(macOS)
@testable import HongguoMac
#endif

@MainActor
struct OnlinePlaybackCheckpointTests {
    private let drama = Drama(id: "online-handoff", title: "跨设备续播", cover: "", count: 3)
    private let episodes = (1...3).map { Episode(id: String($0), number: $0, playable: true) }

    @Test func pausedPlayerPreservesIncomingPositionAndEpisodeOnExit() throws {
        let name = "OnlinePlayback.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let library = Library(client: try .create(), defaults: defaults)
        var checkpoint = OnlinePlaybackCheckpoint()
        var writes = 0
        library.syncDidChange = { writes += 1 }
        checkpoint.record(library, drama: drama, episode: 1, seconds: 15, duration: 90)
        let saved = try #require(library.progress(drama))
        for number in [1, 2] {
            let newer = ProgressRecord(drama: drama, episode: number, seconds: 28, duration: 90,
                                       updatedAt: saved.updatedAt.addingTimeInterval(Double(number)))
            var remote = LibrarySyncSnapshot.empty
            remote.history = [.init(id: drama.id, value: newer, updatedAt: newer.updatedAt)]
            library.applyRemoteSync(remote)
            checkpoint.record(library, drama: drama, episode: 1, seconds: 15.001, duration: 90)
            #expect(writes == 1)
            #expect(library.progress(drama) == newer)
            let action = checkpoint.resume(library, drama: drama, episodes: episodes, current: episodes[0], seconds: 15)
            #expect(action == (number == 1 ? .seek(28) : .episode(episodes[1])))
        }
        #expect(checkpoint.resume(library, drama: drama, episodes: episodes, current: episodes[0], seconds: 9) == nil)
        checkpoint.record(library, drama: drama, episode: 1, seconds: 9, duration: 90)
        #expect(library.progress(drama)?.seconds == 9)
        #expect(writes == 2)
    }

    @Test func pausedPlayerFollowsCompletedEpisodeAndHonorsClearedHistory() throws {
        let name = "OnlinePlayback.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let library = Library(client: try .create(), defaults: defaults)
        var checkpoint = OnlinePlaybackCheckpoint()
        checkpoint.record(library, drama: drama, episode: 1, seconds: 12, duration: 60)
        library.markCompleted(drama, episode: 1, duration: 60)
        let next = checkpoint.resume(library, drama: drama, episodes: episodes, current: episodes[0], seconds: 12)
        #expect(next == .episode(episodes[1]))
        _ = library.clearHistory()
        checkpoint.record(library, drama: drama, episode: 1, seconds: 12, duration: 60)
        #expect(library.history.isEmpty)
        #expect(checkpoint.resume(library, drama: drama, episodes: episodes, current: episodes[0], seconds: 12) == nil)
    }
}
