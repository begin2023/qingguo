import Foundation
import Observation
import Openhongguo

extension Album {
    var libraryID: String { id.isEmpty ? seasons.first?.seriesId ?? title : id }

    func nextPlayableSeason(after seriesID: String) -> Drama? {
        let ordered = seasons.enumerated().sorted {
            $0.element.index == $1.element.index ? $0.offset < $1.offset : $0.element.index < $1.element.index
        }.map(\.element)
        guard let index = ordered.firstIndex(where: { $0.seriesId == seriesID }),
              ordered.indices.contains(index + 1) else { return nil }
        let season = ordered[index + 1]
        if ordered[index].index > 0, season.index <= ordered[index].index { return nil }
        guard !season.seriesId.isEmpty, season.seriesId != seriesID, season.episodeCount > 0 else { return nil }
        return Drama(id: season.seriesId, title: season.title, cover: season.coverUrl, count: season.episodeCount)
    }
}

struct HistorySeasonGroup: Identifiable, Equatable, Sendable {
    let id: String
    let album: Album?
    let records: [ProgressRecord]

    var latest: ProgressRecord { records[0] }
    var canExpand: Bool { records.count > 1 }
    var recordIDs: Set<String> { Set(records.map(\.drama.id)) }

    var title: String {
        guard let album, !album.title.isEmpty else { return latest.drama.title }
        return album.title
    }

    var latestSeasonTitle: String {
        guard let album else { return latest.drama.title }
        return seasonTitle(for: latest, in: album)
    }

    func seasonTitle(for record: ProgressRecord) -> String {
        guard let album else { return record.drama.title }
        return seasonTitle(for: record, in: album)
    }

    private func seasonTitle(for record: ProgressRecord, in album: Album) -> String {
        guard let season = album.seasons.first(where: { $0.seriesId == record.drama.id }) else {
            return record.drama.title
        }
        if !season.title.isEmpty {
            if season.title == album.title, season.index > 0 { return "第 \(season.index) 季" }
            return season.title
        }
        return season.index > 0 ? "第 \(season.index) 季" : record.drama.title
    }

    static func grouped(_ history: [ProgressRecord], albums: [Album]) -> [HistorySeasonGroup] {
        var albumBySeries: [String: Album] = [:]
        for album in albums {
            guard album.seasons.count > 1 else { continue }
            for season in album.seasons where !season.seriesId.isEmpty {
                if let existing = albumBySeries[season.seriesId],
                   existing.seasons.count > album.seasons.count {
                    continue
                }
                albumBySeries[season.seriesId] = album
            }
        }
        var groupedRecords: [String: (album: Album?, records: [ProgressRecord])] = [:]
        for record in history {
            let album = albumBySeries[record.drama.id]
            let key = album.map { "album:" + $0.libraryID } ?? "series:" + record.drama.id
            groupedRecords[key, default: (album, [])].records.append(record)
        }
        return groupedRecords.map { key, value in
            var seasonOrder: [String: Int] = [:]
            for season in value.album?.seasons ?? [] where seasonOrder[season.seriesId] == nil {
                seasonOrder[season.seriesId] = season.index
            }
            let records = value.records.sorted {
                let left = seasonOrder[$0.drama.id] ?? 0
                let right = seasonOrder[$1.drama.id] ?? 0
                if left != right { return left > right }
                if $0.updatedAt != $1.updatedAt { return $0.updatedAt > $1.updatedAt }
                return $0.drama.id < $1.drama.id
            }
            return HistorySeasonGroup(id: key, album: value.album, records: records)
        }
        .sorted {
            let left = $0.records.map(\.updatedAt).max() ?? .distantPast
            let right = $1.records.map(\.updatedAt).max() ?? .distantPast
            if left != right { return left > right }
            return $0.id < $1.id
        }
    }
}

struct Drama: Identifiable, Codable, Equatable, Sendable {
    let id: String
    let title: String
    var cover: String
    let count: Int
    var score = ""
    var synopsis = ""
}

struct ProgressRecord: Codable, Equatable, Sendable {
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

extension ProgressRecord {
    func replacingCover(_ cover: String) -> ProgressRecord {
        guard !cover.isEmpty, drama.cover != cover else { return self }
        var updatedDrama = drama
        updatedDrama.cover = cover
        return ProgressRecord(
            drama: updatedDrama,
            episode: episode,
            seconds: seconds,
            duration: duration,
            completedEpisodes: completedEpisodes,
            furthestEpisode: furthestEpisode,
            updatedAt: updatedAt
        )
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
    // A one-shot request to start a season from its first episode, ignoring saved progress.
    var autoplayStartFromBeginning: String?
    var autoplayControlsVisible: Bool?
    var phonePlayerLockRawValue = 0
    var phonePlayerLockContinuation: String?
    var favorites: [Drama] = []
    var history: [ProgressRecord] = []
    private(set) var follows: [Album] = []
    private(set) var historyAlbums: [Album] = []
    private(set) var searchHistory: [String] = []
    var syncDidChange: (() -> Void)?

    private let defaults: UserDefaults
    private var syncState = LibrarySyncSnapshot.empty
    private let syncStateKey = "librarySyncState"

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
        if let data = defaults.data(forKey: "historyAlbums") {
            do { historyAlbums = try JSONDecoder().decode([Album].self, from: data) }
            catch { Diagnostics.record("history.albums.decode.failed", error: error) }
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
        searchHistory = defaults.stringArray(forKey: "searchHistory") ?? []
        if let data = defaults.data(forKey: syncStateKey),
           let saved = try? JSONDecoder().decode(LibrarySyncSnapshot.self, from: data) {
            syncState = saved
            reconcileLegacyState()
        } else {
            rebuildSyncState()
            persistSyncState()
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
        absorbHistoryAlbums([album])
        var updated = follows
        if let index = updated.firstIndex(where: { $0.libraryID == album.libraryID }) {
            if enabled { updated[index] = album }
            else { updated.remove(at: index) }
        } else if enabled { updated.insert(album, at: 0) }
        do {
            defaults.set(try JSONEncoder().encode(updated), forKey: "followedAlbums")
            follows = updated
            upsertSyncEntry(
                keyPath: \.follows,
                id: album.libraryID,
                value: enabled ? album : nil,
                updatedAt: .now
            )
            persistSyncState()
            notifySyncChange()
        } catch { Diagnostics.record("albums.save.failed", error: error) }
    }

    func toggle(_ drama: Drama) {
        let saved = !isSaved(drama)
        if saved { favorites.insert(drama, at: 0) }
        else { favorites.removeAll { $0.id == drama.id } }
        do { defaults.set(try JSONEncoder().encode(favorites), forKey: "favorites") }
        catch { Diagnostics.record("favorites.save.failed", error: error) }
        upsertSyncEntry(
            keyPath: \.favorites,
            id: drama.id,
            value: saved ? drama : nil,
            updatedAt: .now
        )
        persistSyncState()
        notifySyncChange()
    }

    func progress(_ drama: Drama) -> ProgressRecord? { history.first { $0.drama.id == drama.id } }

    var historyGroups: [HistorySeasonGroup] {
        HistorySeasonGroup.grouped(history, albums: historyAlbums + follows)
    }

    func discoverHistoryAlbums() async {
        var attempted = Set<String>()
        while !Task.isCancelled {
            let known = Set((historyAlbums + follows).flatMap { album in
                album.seasons.map(\.seriesId)
            })
            guard let seriesID = history.first(where: {
                !$0.drama.id.isEmpty && !known.contains($0.drama.id) && !attempted.contains($0.drama.id)
            })?.drama.id else { return }
            attempted.insert(seriesID)
            guard let album = try? await client.seasons(seriesID),
                  album.seasons.contains(where: { $0.seriesId == seriesID }) else { continue }
            rememberHistoryAlbum(album)
        }
    }

    func rememberHistoryAlbum(_ album: Album) {
        guard !album.seasons.isEmpty else { return }
        absorbHistoryAlbums([album])
    }

    private func absorbHistoryAlbums(_ albums: [Album]) {
        var updated = historyAlbums
        var changed = false
        for album in albums.reversed() where !album.seasons.isEmpty {
            updated.removeAll { $0.libraryID == album.libraryID }
            updated.insert(album, at: 0)
            changed = true
        }
        guard changed else { return }
        historyAlbums = Array(updated.prefix(200))
        do {
            defaults.set(try JSONEncoder().encode(historyAlbums), forKey: "historyAlbums")
        } catch {
            Diagnostics.record("history.albums.save.failed", error: error)
        }
    }

    func record(_ drama: Drama, episode: Int, seconds: Double, duration: Double = 0) {
        let resolved = resolvedDrama(drama)
        let existing = progress(resolved)
        let position = max(0, seconds)
        let total = max(0, duration)
        var completed = existing?.completedEpisodes ?? []
        if total > 0 {
            if position >= total - 2 { completed.insert(episode) }
            else if position > 1 && position < total - 2 { completed.remove(episode) }
        }
        let updated = ProgressRecord(
            drama: resolved, episode: episode, seconds: position, duration: total,
            completedEpisodes: completed, furthestEpisode: max(existing?.furthestEpisode ?? episode, episode)
        )
        history.removeAll { $0.drama.id == resolved.id }
        history.insert(updated, at: 0)
        history = Array(history.prefix(100))
        saveHistory()
        upsertSyncEntry(
            keyPath: \.history,
            id: resolved.id,
            value: updated,
            updatedAt: updated.updatedAt
        )
        persistSyncState()
        notifySyncChange()
    }

    func markCompleted(_ drama: Drama, episode: Int, duration: Double = 0) {
        let resolved = resolvedDrama(drama)
        let existing = progress(resolved)
        var completed = existing?.completedEpisodes ?? []
        completed.insert(episode)
        let sameEpisode = existing?.episode == episode ? existing : nil
        let total = duration.isFinite && duration > 0 ? duration : (sameEpisode?.duration ?? 0)
        let position = total > 0 ? total : (sameEpisode?.seconds ?? 0)
        let updated = ProgressRecord(
            drama: resolved, episode: episode, seconds: position, duration: total,
            completedEpisodes: completed, furthestEpisode: max(existing?.furthestEpisode ?? episode, episode)
        )
        history.removeAll { $0.drama.id == resolved.id }
        history.insert(updated, at: 0)
        history = Array(history.prefix(100))
        saveHistory()
        upsertSyncEntry(
            keyPath: \.history,
            id: resolved.id,
            value: updated,
            updatedAt: updated.updatedAt
        )
        persistSyncState()
        notifySyncChange()
    }

    func updateHistoryCover(id: String, cover: String) {
        guard !id.isEmpty, !cover.isEmpty else { return }
        var changed = false
        if let index = history.firstIndex(where: { $0.drama.id == id }),
           history[index].drama.cover != cover {
            history[index] = history[index].replacingCover(cover)
            changed = true
        }
        if let index = favorites.firstIndex(where: { $0.id == id }),
           favorites[index].cover != cover {
            favorites[index].cover = cover
            changed = true
        }
        for index in syncState.history.indices {
            guard let record = syncState.history[index].value,
                  record.drama.id == id, record.drama.cover != cover else { continue }
            syncState.history[index].value = record.replacingCover(cover)
            changed = true
        }
        for index in syncState.favorites.indices {
            guard var drama = syncState.favorites[index].value,
                  drama.id == id, drama.cover != cover else { continue }
            drama.cover = cover
            syncState.favorites[index].value = drama
            changed = true
        }
        guard changed else { return }
        persistLocalValues()
        persistSyncState()
        notifySyncChange()
    }

    private func resolvedDrama(_ drama: Drama) -> Drama {
        guard drama.cover.isEmpty, let cover = knownCover(for: drama.id) else { return drama }
        var resolved = drama
        resolved.cover = cover
        return resolved
    }

    private func knownCover(for id: String) -> String? {
        if let cover = history.first(where: { $0.drama.id == id })?.drama.cover, !cover.isEmpty {
            return cover
        }
        if let cover = favorites.first(where: { $0.id == id })?.cover, !cover.isEmpty {
            return cover
        }
        for album in follows {
            if album.id == id, !album.coverUrl.isEmpty { return album.coverUrl }
            if let cover = album.seasons.first(where: { $0.seriesId == id && !$0.coverUrl.isEmpty })?.coverUrl {
                return cover
            }
        }
        return nil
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

    @discardableResult
    func removeHistory(ids: Set<String>) -> [ProgressRecord] {
        let snapshot = history.filter { ids.contains($0.drama.id) }
        guard !snapshot.isEmpty else { return [] }
        history.removeAll { ids.contains($0.drama.id) }
        saveHistory()
        let now = Date.now
        for record in snapshot {
            upsertSyncEntry(keyPath: \.history, id: record.drama.id, value: nil, updatedAt: now)
        }
        persistSyncState()
        notifySyncChange()
        return snapshot
    }

    func clearHistory() -> [ProgressRecord] {
        removeHistory(ids: Set(history.map(\.drama.id)))
    }

    func restoreHistory(_ snapshot: [ProgressRecord]) {
        var seen = Set(history.map(\.drama.id))
        let restored = snapshot.filter { seen.insert($0.drama.id).inserted }
        let merged = history + restored
        history = Array(merged.prefix(100))
        saveHistory()
        let now = Date.now
        for record in restored {
            upsertSyncEntry(keyPath: \.history, id: record.drama.id, value: record, updatedAt: now)
        }
        persistSyncState()
        notifySyncChange()
    }

    func recordSearch(_ query: String) {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return }
        searchHistory.removeAll { $0.localizedCaseInsensitiveCompare(term) == .orderedSame }
        searchHistory.insert(term, at: 0)
        searchHistory = Array(searchHistory.prefix(8))
        defaults.set(searchHistory, forKey: "searchHistory")
        syncState.search = LibrarySearchSync(terms: searchHistory, updatedAt: .now)
        persistSyncState()
        notifySyncChange()
    }

    func clearSearchHistory() {
        guard !searchHistory.isEmpty else { return }
        searchHistory = []
        defaults.removeObject(forKey: "searchHistory")
        syncState.search = LibrarySearchSync(terms: [], updatedAt: .now)
        persistSyncState()
        notifySyncChange()
    }

    func saveHistory() {
        do { defaults.set(try JSONEncoder().encode(history), forKey: "history") }
        catch { Diagnostics.record("history.save.failed", error: error) }
    }

    var syncSnapshot: LibrarySyncSnapshot {
        syncState
    }

    /// Applies the merged server state without echoing it back to the server.
    /// Per-item timestamps and tombstones make removals on either device win
    /// over stale copies while keeping unrelated changes from both sides.
    func applyRemoteSync(_ remote: LibrarySyncSnapshot) {
        syncState = syncState.merged(with: remote)
        applySyncStateToLegacyValues()
        persistLocalValues()
        persistSyncState()
    }

    private func reconcileLegacyState() {
        let now = Date.distantPast
        for (index, drama) in favorites.enumerated() where !syncState.favorites.contains(where: { $0.id == drama.id }) {
            syncState.favorites.append(
                .init(id: drama.id, value: drama, updatedAt: now.addingTimeInterval(-Double(index)))
            )
        }
        for (index, album) in follows.enumerated() where !syncState.follows.contains(where: { $0.id == album.libraryID }) {
            syncState.follows.append(
                .init(id: album.libraryID, value: album, updatedAt: now.addingTimeInterval(-Double(index)))
            )
        }
        for record in history where !syncState.history.contains(where: { $0.id == record.drama.id }) {
            syncState.history.append(.init(id: record.drama.id, value: record, updatedAt: record.updatedAt))
        }
        if syncState.search.updatedAt == .distantPast, searchHistory != syncState.search.terms {
            syncState.search = LibrarySearchSync(terms: searchHistory, updatedAt: .distantPast)
        }
        applySyncStateToLegacyValues()
        persistLocalValues()
        persistSyncState()
    }

    private func rebuildSyncState() {
        let epoch = Date.distantPast
        syncState = LibrarySyncSnapshot(
            favorites: favorites.enumerated().map {
                .init(id: $0.element.id, value: $0.element,
                      updatedAt: epoch.addingTimeInterval(-Double($0.offset)))
            },
            follows: follows.enumerated().map {
                .init(id: $0.element.libraryID, value: $0.element,
                      updatedAt: epoch.addingTimeInterval(-Double($0.offset)))
            },
            history: history.map {
                .init(id: $0.drama.id, value: $0, updatedAt: $0.updatedAt)
            },
            search: LibrarySearchSync(terms: searchHistory, updatedAt: epoch)
        )
    }

    private func applySyncStateToLegacyValues() {
        favorites = syncState.favorites.compactMap { entry in
            entry.deleted ? nil : entry.value
        }
        follows = syncState.follows.compactMap { entry in
            entry.deleted ? nil : entry.value
        }
        history = syncState.history.compactMap { entry in
            entry.deleted ? nil : entry.value
        }
        .sorted { $0.updatedAt > $1.updatedAt }
        history = Array(history.prefix(100))
        searchHistory = Array(syncState.search.terms.prefix(8))
    }

    private func upsertSyncEntry<Value>(
        keyPath: WritableKeyPath<LibrarySyncSnapshot, [LibrarySyncEntry<Value>]>,
        id: String,
        value: Value?,
        updatedAt: Date
    ) {
        var entries = syncState[keyPath: keyPath]
        entries.removeAll { $0.id == id }
        entries.append(.init(id: id, value: value, updatedAt: updatedAt))
        syncState[keyPath: keyPath] = entries
    }

    private func notifySyncChange() {
        syncDidChange?()
    }

    private func persistSyncState() {
        do { defaults.set(try JSONEncoder().encode(syncState), forKey: syncStateKey) }
        catch { Diagnostics.record("library.sync.save.failed", error: error) }
    }

    private func persistLocalValues() {
        do {
            defaults.set(try JSONEncoder().encode(favorites), forKey: "favorites")
            defaults.set(try JSONEncoder().encode(follows), forKey: "followedAlbums")
            defaults.set(try JSONEncoder().encode(history), forKey: "history")
        } catch {
            Diagnostics.record("library.local.save.failed", error: error)
        }
        if searchHistory.isEmpty { defaults.removeObject(forKey: "searchHistory") }
        else { defaults.set(searchHistory, forKey: "searchHistory") }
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
