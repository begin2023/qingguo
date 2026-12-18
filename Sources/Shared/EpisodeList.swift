import Openhongguo

enum EpisodeList {
    // Servers may repeat the last episode of a page or return the same cursor.
    static func all(isolation: isolated (any Actor)? = #isolation, fetch: (String?) async throws -> Page<Episode>) async throws -> [Episode] {
        var seen = Set<String>()
        var cursors = Set<String>()
        var cursor: String?
        var episodes: [Episode] = []
        repeat {
            try Task.checkCancellation()
            let page = try await fetch(cursor)
            try Task.checkCancellation()
            episodes.append(contentsOf: page.items.filter { !$0.id.isEmpty && seen.insert($0.id).inserted })
            guard page.hasMore, !page.cursor.isEmpty, cursors.insert(page.cursor).inserted else { break }
            cursor = page.cursor
        } while true
        return episodes.sorted { $0.number < $1.number }
    }
}
