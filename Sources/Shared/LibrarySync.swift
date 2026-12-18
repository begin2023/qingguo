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
        LibrarySyncSnapshot(
            favorites: Self.merge(favorites, incoming.favorites),
            follows: Self.merge(follows, incoming.follows),
            history: Self.merge(history, incoming.history),
            search: Self.mergeSearch(search, incoming.search)
        )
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
