import Foundation
import Openhongguo

struct LibrarySyncEntry<Value: Codable & Equatable & Sendable>: Codable, Equatable, Sendable {
    let id: String
    var value: Value?
    var updatedAt: Date

    var deleted: Bool { value == nil }
}

struct LibrarySearchSync: Codable, Equatable, Sendable {
    var terms: [String]
    var updatedAt: Date
}

struct LibrarySyncSnapshot: Codable, Equatable, Sendable {
    var favorites: [LibrarySyncEntry<Drama>]
    var follows: [LibrarySyncEntry<Album>]
    var history: [LibrarySyncEntry<ProgressRecord>]
    var search: LibrarySearchSync

    static let empty = LibrarySyncSnapshot(
        favorites: [],
        follows: [],
        history: [],
        search: LibrarySearchSync(terms: [], updatedAt: .distantPast)
    )

    func merged(with incoming: LibrarySyncSnapshot) -> LibrarySyncSnapshot {
        let mergedFavorites = Self.merge(favorites, incoming.favorites)
        let mergedFollows = Self.merge(follows, incoming.follows)
        let mergedHistory = Self.merge(history, incoming.history)
        let covers = Self.coverLookup(
            favorites: favorites + incoming.favorites,
            follows: follows + incoming.follows,
            history: history + incoming.history
        )
        return LibrarySyncSnapshot(
            favorites: Self.fillCovers(mergedFavorites, covers: covers),
            follows: mergedFollows,
            history: Self.fillCovers(mergedHistory, covers: covers),
            search: Self.mergeSearch(search, incoming.search)
        )
    }

    private static func coverLookup(
        favorites: [LibrarySyncEntry<Drama>],
        follows: [LibrarySyncEntry<Album>],
        history: [LibrarySyncEntry<ProgressRecord>]
    ) -> [String: String] {
        var covers: [String: String] = [:]
        func add(_ id: String, _ cover: String) {
            guard !id.isEmpty, !cover.isEmpty, covers[id] == nil else { return }
            covers[id] = cover
        }
        for entry in favorites {
            if let drama = entry.value { add(drama.id, drama.cover) }
        }
        for entry in follows {
            guard let album = entry.value else { continue }
            add(album.id, album.coverUrl)
            for season in album.seasons {
                add(season.seriesId, season.coverUrl)
            }
        }
        for entry in history {
            if let record = entry.value { add(record.drama.id, record.drama.cover) }
        }
        return covers
    }

    private static func fillCovers(
        _ entries: [LibrarySyncEntry<Drama>],
        covers: [String: String]
    ) -> [LibrarySyncEntry<Drama>] {
        entries.map { entry in
            guard var drama = entry.value, drama.cover.isEmpty,
                  let cover = covers[drama.id] else { return entry }
            drama.cover = cover
            var updated = entry
            updated.value = drama
            return updated
        }
    }

    private static func fillCovers(
        _ entries: [LibrarySyncEntry<ProgressRecord>],
        covers: [String: String]
    ) -> [LibrarySyncEntry<ProgressRecord>] {
        entries.map { entry in
            guard let record = entry.value, record.drama.cover.isEmpty,
                  let cover = covers[record.drama.id] else { return entry }
            var updated = entry
            updated.value = record.replacingCover(cover)
            return updated
        }
    }

    private static func mergeSearch(
        _ current: LibrarySearchSync,
        _ incoming: LibrarySearchSync
    ) -> LibrarySearchSync {
        if current.updatedAt == .distantPast, incoming.updatedAt == .distantPast {
            if current.terms.isEmpty { return incoming }
            return current
        }
        return incoming.updatedAt >= current.updatedAt ? incoming : current
    }

    private static func merge<Value>(
        _ current: [LibrarySyncEntry<Value>],
        _ incoming: [LibrarySyncEntry<Value>]
    ) -> [LibrarySyncEntry<Value>] {
        var entries = Dictionary(uniqueKeysWithValues: current.map { ($0.id, $0) })
        for entry in incoming {
            if let existing = entries[entry.id] {
                if existing.updatedAt > entry.updatedAt { continue }
                if existing.updatedAt == entry.updatedAt,
                   existing.deleted, !entry.deleted {
                    continue
                }
            }
            entries[entry.id] = entry
        }
        return entries.values.sorted {
            if $0.updatedAt != $1.updatedAt { return $0.updatedAt > $1.updatedAt }
            return $0.id < $1.id
        }
    }
}
