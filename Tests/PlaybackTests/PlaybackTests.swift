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
        library.recordSearch("  总裁  ")
        library.recordSearch("ios")
        library.recordSearch("IOS")
        #expect(library.searchHistory == ["IOS", "总裁"])
        let withSearchHistory = Library(client: client, defaults: defaults)
        #expect(withSearchHistory.searchHistory == ["IOS", "总裁"])
        withSearchHistory.clearSearchHistory()
        #expect(withSearchHistory.searchHistory.isEmpty)
    }

    @MainActor @Test func librarySyncMergesAndPropagatesDeletion() async throws {
        let macName = "PlaybackTests.mac." + UUID().uuidString
        let phoneName = "PlaybackTests.phone." + UUID().uuidString
        let macDefaults = try #require(UserDefaults(suiteName: macName))
        let phoneDefaults = try #require(UserDefaults(suiteName: phoneName))
        defer {
            macDefaults.removePersistentDomain(forName: macName)
            phoneDefaults.removePersistentDomain(forName: phoneName)
        }
        let client = try OpenhongguoClient.create()
        let mac = Library(client: client, defaults: macDefaults)
        let phone = Library(client: client, defaults: phoneDefaults)
        let drama = Drama(id: "synced-drama", title: "同步短剧", cover: "cover", count: 4)
        let album = Album(id: "album-1", title: "同步系列",
                          seasons: [.init(seriesId: drama.id, title: "第一季", index: 1)])

        mac.toggle(drama)
        mac.setFollowed(album, enabled: true)
        mac.record(drama, episode: 2, seconds: 33, duration: 100)
        mac.recordSearch("总裁")
        phone.applyRemoteSync(mac.syncSnapshot)
        #expect(phone.isSaved(drama))
        #expect(phone.follows.first?.libraryID == album.libraryID)
        #expect(phone.progress(drama)?.seconds == 33)
        #expect(phone.searchHistory == ["总裁"])

        try await Task.sleep(for: .milliseconds(10))
        phone.toggle(drama)
        phone.setFollowed(album, enabled: false)
        _ = phone.clearHistory()
        phone.clearSearchHistory()
        mac.applyRemoteSync(phone.syncSnapshot)
        #expect(!mac.isSaved(drama))
        #expect(mac.follows.isEmpty)
        #expect(mac.history.isEmpty)
        #expect(mac.searchHistory.isEmpty)

        try await Task.sleep(for: .milliseconds(10))
        mac.record(drama, episode: 4, seconds: 12, duration: 80)
        phone.applyRemoteSync(mac.syncSnapshot)
        #expect(phone.progress(drama)?.episode == 4)
        #expect(phone.progress(drama)?.seconds == 12)
    }

    @MainActor @Test func selectiveHistoryDeletionSyncsAndCanBeUndone() async throws {
        let macName = "PlaybackTests.selective.mac." + UUID().uuidString
        let phoneName = "PlaybackTests.selective.phone." + UUID().uuidString
        let macDefaults = try #require(UserDefaults(suiteName: macName))
        let phoneDefaults = try #require(UserDefaults(suiteName: phoneName))
        defer {
            macDefaults.removePersistentDomain(forName: macName)
            phoneDefaults.removePersistentDomain(forName: phoneName)
        }
        let client = try OpenhongguoClient.create()
        let mac = Library(client: client, defaults: macDefaults)
        let phone = Library(client: client, defaults: phoneDefaults)
        let dramas = (1...3).map { Drama(id: "selective-\($0)", title: "\($0)", cover: "", count: 4) }
        for drama in dramas { mac.record(drama, episode: 1, seconds: 3) }
        phone.applyRemoteSync(mac.syncSnapshot)
        try await Task.sleep(for: .milliseconds(10))
        let removed = phone.removeHistory(ids: [dramas[0].id, dramas[1].id])
        #expect(phone.history.map(\.drama.id) == [dramas[2].id])
        mac.applyRemoteSync(phone.syncSnapshot)
        #expect(mac.history.map(\.drama.id) == [dramas[2].id])
        phone.applyRemoteSync(mac.syncSnapshot)
        #expect(phone.history.map(\.drama.id) == [dramas[2].id])
        try await Task.sleep(for: .milliseconds(10))
        phone.restoreHistory(removed)
        mac.applyRemoteSync(phone.syncSnapshot)
        #expect(Set(mac.history.map(\.drama.id)) == Set(dramas.map(\.id)))
    }

    @MainActor @Test func historyGroupsStackSeasonsAndUseLatestSeason() throws {
        let name = "PlaybackTests.historyGroups." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let seasons = (1...20).map { index in
            Season(seriesId: "group-\(index)", title: "长篇 第\(index)季", index: index, episodeCount: 30)
        }
        let album = Album(id: "long-album", title: "长篇", seasons: seasons)
        let records = seasons.map { season in
            ProgressRecord(
                drama: Drama(id: season.seriesId, title: season.title, cover: "", count: season.episodeCount),
                episode: season.index + 1,
                seconds: 12,
                updatedAt: Date(timeIntervalSince1970: Double(100 - season.index))
            )
        }
        let single = ProgressRecord(
            drama: Drama(id: "standalone", title: "单部剧", cover: "", count: 4),
            episode: 2,
            seconds: 8,
            updatedAt: Date(timeIntervalSince1970: 1)
        )
        defaults.set(try JSONEncoder().encode(records + [single]), forKey: "history")
        defaults.set(try JSONEncoder().encode([album]), forKey: "historyAlbums")

        let library = Library(client: try .create(), defaults: defaults)
        let groups = library.historyGroups
        #expect(groups.count == 2)
        let grouped = try #require(groups.first { $0.id == "album:long-album" })
        #expect(grouped.records.count == 20)
        #expect(grouped.latest.drama.id == "group-20")
        #expect(grouped.latest.episode == 21)
        #expect(grouped.records.map(\.drama.id) == seasons.reversed().map(\.seriesId))
        #expect(grouped.title == "长篇")
        #expect(grouped.latestSeasonTitle == "长篇 第20季")
        #expect(groups.first?.id == "album:long-album")
        #expect(groups.last?.id == "series:standalone")
    }

    @Test func historyGroupsPreferCompleteAlbumAndTolerateDuplicateSeasonIDs() {
        let first = Season(seriesId: "same", title: "第一季", index: 1, episodeCount: 10)
        let duplicate = Season(seriesId: "same", title: "重复条目", index: 9, episodeCount: 10)
        let second = Season(seriesId: "second", title: "第二季", index: 2, episodeCount: 10)
        let stale = Album(id: "album", title: "系列", seasons: [first])
        let complete = Album(id: "album", title: "系列", seasons: [first, duplicate, second])
        let records = [
            ProgressRecord(drama: Drama(id: "same", title: "第一季", cover: "", count: 10),
                           episode: 1, seconds: 5, updatedAt: Date(timeIntervalSince1970: 20)),
            ProgressRecord(drama: Drama(id: "second", title: "第二季", cover: "", count: 10),
                           episode: 2, seconds: 5, updatedAt: Date(timeIntervalSince1970: 10)),
        ]

        let group = HistorySeasonGroup.grouped(records, albums: [stale, complete])[0]
        #expect(group.album?.seasons.count == 3)
        #expect(group.latest.drama.id == "second")
        #expect(group.records.map(\.drama.id) == ["second", "same"])
    }

    @Test func legacyEmptySearchDoesNotEraseExistingSearch() {
        let existing = LibrarySyncSnapshot(
            favorites: [],
            follows: [],
            history: [],
            search: LibrarySearchSync(terms: ["总裁"], updatedAt: .distantPast)
        )
        let empty = LibrarySyncSnapshot(
            favorites: [],
            follows: [],
            history: [],
            search: LibrarySearchSync(terms: [], updatedAt: .distantPast)
        )
        #expect(existing.merged(with: empty).search.terms == ["总裁"])
        #expect(empty.merged(with: existing).search.terms == ["总裁"])
    }

    @MainActor @Test func historyCoversSurviveSyncAndCanBeRefreshed() throws {
        let name = "PlaybackTests.covers." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let client = try OpenhongguoClient.create()
        let library = Library(client: client, defaults: defaults)
        let covered = Drama(id: "cover-drama", title: "有封面", cover: "https://example.invalid/cover.jpg", count: 4)
        library.record(covered, episode: 1, seconds: 12, duration: 100)
        let first = try #require(library.progress(covered))

        let newer = ProgressRecord(
            drama: Drama(id: covered.id, title: covered.title, cover: "", count: covered.count),
            episode: 2, seconds: 22, duration: 100,
            updatedAt: first.updatedAt.addingTimeInterval(60)
        )
        let remote = LibrarySyncSnapshot(
            favorites: [], follows: [],
            history: [.init(id: covered.id, value: newer, updatedAt: newer.updatedAt)],
            search: .init(terms: [], updatedAt: .distantPast)
        )
        library.applyRemoteSync(remote)
        let merged = try #require(library.progress(covered))
        #expect(merged.episode == 2)
        #expect(merged.seconds == 22)
        #expect(merged.drama.cover == covered.cover)

        let updatedAt = merged.updatedAt
        library.updateHistoryCover(id: covered.id, cover: "https://example.invalid/fresh.jpg")
        let refreshed = try #require(library.progress(covered))
        #expect(refreshed.drama.cover == "https://example.invalid/fresh.jpg")
        #expect(refreshed.episode == 2)
        #expect(refreshed.seconds == 22)
        #expect(refreshed.updatedAt == updatedAt)
        #expect(library.syncSnapshot.history.first?.value?.drama.cover == refreshed.drama.cover)

        let empty = LibrarySyncSnapshot(
            favorites: [], follows: [],
            history: [.init(id: covered.id, value: newer, updatedAt: newer.updatedAt)],
            search: .init(terms: [], updatedAt: .distantPast)
        )
        let mergedAgain = empty.merged(with: library.syncSnapshot)
        #expect(mergedAgain.history.first?.value?.drama.cover == refreshed.drama.cover)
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
