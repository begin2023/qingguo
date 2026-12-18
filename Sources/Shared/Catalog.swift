import Foundation
import Observation
import Openhongguo

extension Album {
    var libraryID: String { id.isEmpty ? seasons.first?.seriesId ?? title : id }
}

struct Drama: Identifiable, Codable, Equatable {
    let id: String
    let title: String
    var cover: String
    let count: Int
    var score = ""
    var synopsis = ""
}

struct ProgressRecord: Codable, Equatable {
    let drama: Drama
    var episode: Int
    var seconds: Double
    var duration: Double
    var completedEpisodes: Set<Int>
    var furthestEpisode: Int
    var updatedAt: Date

    enum CodingKeys: String, CodingKey {
        case drama, episode, seconds, duration, completedEpisodes, furthestEpisode, updatedAt
    }

    init(drama: Drama, episode: Int, seconds: Double, duration: Double = 0,
         completedEpisodes: Set<Int> = [], furthestEpisode: Int? = nil, updatedAt: Date = .now) {
        self.drama = drama
        self.episode = episode
        self.seconds = max(0, seconds)
        self.duration = max(0, duration)
        self.completedEpisodes = completedEpisodes
        self.furthestEpisode = max(furthestEpisode ?? episode, episode)
        self.updatedAt = updatedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        drama = try container.decode(Drama.self, forKey: .drama)
        episode = try container.decode(Int.self, forKey: .episode)
        seconds = max(0, try container.decodeIfPresent(Double.self, forKey: .seconds) ?? 0)
        duration = max(0, try container.decodeIfPresent(Double.self, forKey: .duration) ?? 0)
        completedEpisodes = try container.decodeIfPresent(Set<Int>.self, forKey: .completedEpisodes) ?? []
        furthestEpisode = max(episode, try container.decodeIfPresent(Int.self, forKey: .furthestEpisode) ?? episode)
        updatedAt = try container.decodeIfPresent(Date.self, forKey: .updatedAt) ?? .distantPast
    }
}

enum SectionID: String, CaseIterable {
    case home = "精选", charts = "排行榜", saved = "我的收藏", collections = "我的系列", recent = "观看历史"
    case local = "本地播放"
}

enum Chart: String, CaseIterable {
    case hot = "热播榜", new = "新剧榜", searches = "热搜榜", saved = "收藏榜", picks = "推荐榜"

    var board: String {
        switch self {
        case .hot: "ranklist_hot_play_sc"
        case .new: "ranklist_new_rank_sc"
        case .searches: "ranklist_hot_search_sc"
        case .saved: "ranklist_followed"
        case .picks: "ranklist_hot_sc"
        }
    }
}

enum Feed: Hashable {
    case chart(Chart), search(String)
}

@MainActor @Observable
final class Library {
    let client: OpenhongguoClient
    var selected: Drama?
    var favorites: [Drama] = []
    var history: [ProgressRecord] = []
    private(set) var follows: [Album] = []

    private let defaults: UserDefaults

    init(client: OpenhongguoClient, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.client = client
        if let data = defaults.data(forKey: "followedAlbums") {
            do { follows = try JSONDecoder().decode([Album].self, from: data) }
            catch {
                backup(data, forKey: "followedAlbums")
                Diagnostics.record("albums.decode.failed", error: error)
            }
        }
        if let data = defaults.data(forKey: "favorites") {
            do { favorites = try JSONDecoder().decode([Drama].self, from: data) }
            catch {
                backup(data, forKey: "favorites")
                Diagnostics.record("favorites.decode.failed", error: error)
            }
        }
        if let data = defaults.data(forKey: "history") {
            do { history = try JSONDecoder().decode([ProgressRecord].self, from: data) }
            catch {
                backup(data, forKey: "history")
                Diagnostics.record("history.decode.failed", error: error)
            }
        }
    }

    private func backup(_ data: Data, forKey key: String) {
        let recoveryKey = key + ".recovery"
        if defaults.data(forKey: recoveryKey) == nil {
            defaults.set(data, forKey: recoveryKey)
        }
    }

    func isSaved(_ drama: Drama) -> Bool { favorites.contains { $0.id == drama.id } }

    func setFollowed(_ album: Album, enabled: Bool) {
        var updated = follows
        if let index = updated.firstIndex(where: { $0.libraryID == album.libraryID }) {
            if enabled { updated[index] = album }
            else { updated.remove(at: index) }
        } else if enabled { updated.insert(album, at: 0) }
        do {
            defaults.set(try JSONEncoder().encode(updated), forKey: "followedAlbums")
            follows = updated
        } catch { Diagnostics.record("albums.save.failed", error: error) }
    }

    func toggle(_ drama: Drama) {
        if isSaved(drama) { favorites.removeAll { $0.id == drama.id } }
        else { favorites.insert(drama, at: 0) }
        do { defaults.set(try JSONEncoder().encode(favorites), forKey: "favorites") }
        catch { Diagnostics.record("favorites.save.failed", error: error) }
    }

    func progress(_ drama: Drama) -> ProgressRecord? { history.first { $0.drama.id == drama.id } }

    func record(_ drama: Drama, episode: Int, seconds: Double, duration: Double = 0) {
        let existing = progress(drama)
        let position = max(0, seconds)
        let total = max(0, duration)
        var completed = existing?.completedEpisodes ?? []
        if total > 0 {
            if position >= total - 2 { completed.insert(episode) }
            else if position > 1 && position < total - 2 { completed.remove(episode) }
        }
        let updated = ProgressRecord(
            drama: drama, episode: episode, seconds: position, duration: total,
            completedEpisodes: completed, furthestEpisode: max(existing?.furthestEpisode ?? episode, episode)
        )
        history.removeAll { $0.drama.id == drama.id }
        history.insert(updated, at: 0)
        history = Array(history.prefix(100))
        saveHistory()
    }

    func markCompleted(_ drama: Drama, episode: Int, duration: Double = 0) {
        let existing = progress(drama)
        var completed = existing?.completedEpisodes ?? []
        completed.insert(episode)
        let sameEpisode = existing?.episode == episode ? existing : nil
        let total = duration.isFinite && duration > 0 ? duration : (sameEpisode?.duration ?? 0)
        let position = total > 0 ? total : (sameEpisode?.seconds ?? 0)
        let updated = ProgressRecord(
            drama: drama, episode: episode, seconds: position, duration: total,
            completedEpisodes: completed, furthestEpisode: max(existing?.furthestEpisode ?? episode, episode)
        )
        history.removeAll { $0.drama.id == drama.id }
        history.insert(updated, at: 0)
        history = Array(history.prefix(100))
        saveHistory()
    }

    func resumeEpisode(in episodes: [Episode], for drama: Drama) -> Episode? {
        let playable = episodes.filter(\.playable)
        guard !playable.isEmpty else { return nil }
        guard let record = progress(drama) else { return playable.first }
        let completed = record.completedEpisodes
        if let current = playable.first(where: { $0.number == record.episode }),
           !completed.contains(current.number) {
            return current
        }
        if let next = playable.first(where: { $0.number > record.episode && !completed.contains($0.number) }) {
            return next
        }
        if let beyond = playable.first(where: { $0.number > record.furthestEpisode && !completed.contains($0.number) }) {
            return beyond
        }
        if let unfinished = playable.first(where: { !completed.contains($0.number) }) {
            return unfinished
        }
        return playable.first(where: { $0.number == record.episode }) ?? playable.first
    }

    func clearHistory() -> [ProgressRecord] {
        let snapshot = history
        history = []
        saveHistory()
        return snapshot
    }

    func restoreHistory(_ snapshot: [ProgressRecord]) {
        var seen = Set(history.map(\.drama.id))
        let merged = history + snapshot.filter { seen.insert($0.drama.id).inserted }
        history = Array(merged.prefix(100))
        saveHistory()
    }

    func saveHistory() {
        do { defaults.set(try JSONEncoder().encode(history), forKey: "history") }
        catch { Diagnostics.record("history.save.failed", error: error) }
    }
}

@MainActor @Observable
final class Catalog {
    var items: [Drama] = []
    var loading = false
    var failure: String?
    var cursor: String?

    func load(_ feed: Feed, from client: OpenhongguoClient) async {
        guard !loading else { return }
        loading = true
        failure = nil
        defer { loading = false }
        let source = switch feed {
        case .chart(let chart): chart.board
        case .search: "search"
        }
        let started = ContinuousClock.now
        Diagnostics.record("catalog.load", ["source": source, "offset": String(items.count)])
        do {
            let next: String?
            let batch: [Drama]
            switch feed {
            case let .chart(chart):
                let page = try await client.shortRank(.init(content: "all", board: chart.board, cursor: cursor))
                next = page.hasMore ? page.cursor : nil
                batch = page.items.filter { !$0.promoted }.map {
                    Drama(id: $0.seriesId, title: $0.title, cover: $0.coverUrl, count: $0.episodeCount, score: $0.score)
                }
            case let .search(keyword):
                let page = try await client.search(keyword, options: .init(cursor: cursor, tab: "剧集"))
                next = page.hasMore ? page.cursor : nil
                batch = page.items.map {
                    Drama(id: $0.id, title: $0.title, cover: $0.coverUrl, count: $0.episodeCount, synopsis: $0.description)
                }.sorted { $0.title.hasPrefix(keyword) && !$1.title.hasPrefix(keyword) }
            }
            try Task.checkCancellation()
            var ids = Set(items.map(\.id))
            items += batch.filter { !$0.id.isEmpty && !$0.title.isEmpty && ids.insert($0.id).inserted }
            cursor = next != cursor && next != "" ? next : nil
            Diagnostics.record("catalog.loaded", ["source": source, "count": String(batch.count),
                "more": String(cursor != nil), "elapsed": started.duration(to: .now).description])
        } catch {
            Diagnostics.record(Task.isCancelled ? "catalog.cancelled" : "catalog.failed", ["source": source], error: error)
            if !Task.isCancelled { failure = "暂时无法获取剧集，请检查网络后重试" }
        }
    }
}
