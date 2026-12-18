import Foundation
import Openhongguo
import Testing
#if os(macOS)
@testable import HongguoMac
#endif

struct PlaybackTests {
    private let url = "https://example.invalid/movie"

    @Test func selectStream() {
        let playback = Playback(streams: [
            .init(definition: "2160p", url: url, dash: true),
            .init(definition: "1440p", url: url, hls: true, protected: true),
            .init(definition: "1080p", url: url),
            .init(definition: "720p", url: url, protected: true),
            .init(width: 1280, height: 720, url: url),
            .init(definition: "480p", url: url)
        ])
        #expect(playback.resolutions == [1080, 720, 480])
        #expect(playback.preferredStream(0)?.resolution == 1080)
        #expect(playback.preferredStream(900)?.resolution == 720)
        #expect(playback.preferredStream(360)?.resolution == 480)
        #expect(Playback(protected: true, streams: [.init(url: url, hls: true)]).preferredStream(0) == nil)
        #expect(Playback(streams: [.init()]).preferredStream(0) == nil)
    }

    @Test func episodePages() async throws {
        let one = Episode(id: "1", number: 1)
        let two = Episode(id: "2", number: 2)
        let three = Episode(id: "3", number: 3)
        var pages = 0
        let episodes = try await EpisodeList.all { cursor in
            pages += 1
            return Page(items: cursor == nil ? [two, one] : [two, three, Episode()], cursor: "again", hasMore: true)
        }
        #expect(episodes == [one, two, three])
        #expect(pages == 2)
    }

    @Test func rateAndMemory() {
        #expect(PlaybackRate.resolve(4) == .quadruple)
        #expect(PlaybackRate.resolve(0) == .half)
        #expect(PlaybackRate.resolve(1.24) == .oneAndQuarter)
        let cache = CoverMemoryBudget.split(totalMB: Limits.memory)
        #expect(cache.local + cache.poster == Limits.memory)
    }

    @Test func backwardCompatibleHistory() throws {
        let data = Data(#"{"drama":{"id":"a","title":"A","cover":"","count":3,"score":"","synopsis":""},"episode":2}"#.utf8)
        let old = try JSONDecoder().decode(ProgressRecord.self, from: data)
        #expect(old.furthestEpisode == 2)
        #expect(old.seconds == 0 && old.completedEpisodes.isEmpty)
        #expect(old.updatedAt == .distantPast)
    }

    @MainActor @Test func changingEpisodesDoesNotCarryDuration() throws {
        let name = "PlaybackTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let library = Library(client: try .create(), defaults: defaults)
        let drama = Drama(id: "progress", title: "A", cover: "", count: 3)
        library.record(drama, episode: 1, seconds: 21, duration: 90)
        library.markCompleted(drama, episode: 2, duration: 50)
        #expect(library.progress(drama)?.duration == 50)
        #expect(library.progress(drama)?.seconds == 50)
        library.markCompleted(drama, episode: 2)
        #expect(library.progress(drama)?.duration == 50)
        library.markCompleted(drama, episode: 3)
        #expect(library.progress(drama)?.duration == 0)
        #expect(library.progress(drama)?.seconds == 0)
        #expect(library.progress(drama)?.completedEpisodes == [2, 3])
    }

    @MainActor @Test func personalLibrary() throws {
        let name = "PlaybackTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let client = try OpenhongguoClient.create()
        let library = Library(client: client, defaults: defaults)
        let drama = Drama(id: "abc", title: "A", cover: "", count: 4)
        let episodes = (1...4).map { Episode(id: String($0), number: $0, playable: $0 != 2) }
        #expect(library.resumeEpisode(in: [], for: drama) == nil)
        #expect(library.resumeEpisode(in: episodes, for: drama)?.number == 1)
        library.toggle(drama)
        library.setFollowed(Album(title: "A", seasons: [.init(seriesId: "abc")]), enabled: true)
        library.markCompleted(drama, episode: 1, duration: 50)
        #expect(library.resumeEpisode(in: episodes, for: drama)?.number == 3)
        library.record(drama, episode: 3, seconds: 14, duration: 53)
        let restored = Library(client: client, defaults: defaults)
        #expect(restored.isSaved(drama))
        #expect(restored.follows.first?.libraryID == drama.id)
        #expect(restored.progress(drama)?.seconds == 14)
        #expect(restored.resumeEpisode(in: episodes, for: drama)?.number == 3)
        let snapshot = restored.clearHistory()
        #expect(restored.history.isEmpty)
        restored.record(drama, episode: 4, seconds: 8)
        restored.restoreHistory(snapshot)
        #expect(restored.history.count == 1)
        #expect(restored.progress(drama)?.episode == 4)
    }
}

#if os(iOS)
@MainActor @Test func phoneDismissal() throws {
    let client = try OpenhongguoClient.create()
    let drama = Drama(id: "preview", title: "测试", cover: "", count: 3)
    let session = PhonePlayback(drama: drama, library: Library(client: client))
    session.setActive(false)
    session.stop()
    #expect(!session.ready)
    #expect(session.movie == nil && session.upcoming == nil)
    #expect(session.player.currentItem == nil)
}
#endif
