import Foundation
import SQLite3

// A temporary, disk-backed queue keeps filenames in Finder order even across pages.
// Files come before subfolders, so we only scan a subfolder when we reach it.
private final class DirectoryQueue {
    private var database: OpaquePointer?
    private var insert: OpaquePointer?
    private var pop: OpaquePointer?

    init() throws {
        let schema = """
            PRAGMA cache_size = -1024;
            CREATE TABLE entries (folder INTEGER, path TEXT COLLATE finder);
            CREATE INDEX playback_order ON entries(folder, path);
            BEGIN;
            """
        let takeFirst = """
            DELETE FROM entries WHERE rowid = (
                SELECT rowid FROM entries ORDER BY folder, path LIMIT 1
            ) RETURNING path, folder
            """
        // An empty filename gives this connection a private auto-deleted temporary database.
        guard sqlite3_open("", &database) == SQLITE_OK else { throw CocoaError(.fileWriteUnknown) }
        let collation = sqlite3_create_collation(database, "finder", SQLITE_UTF8, nil) { _, leftSize, left, rightSize, right in
            let lhs = String(decoding: UnsafeRawBufferPointer(start: left, count: Int(leftSize)), as: UTF8.self)
            let rhs = String(decoding: UnsafeRawBufferPointer(start: right, count: Int(rightSize)), as: UTF8.self)
            return Int32(lhs.localizedStandardCompare(rhs).rawValue)
        }
        guard collation == SQLITE_OK,
              sqlite3_exec(database, schema, nil, nil, nil) == SQLITE_OK,
              sqlite3_prepare_v2(database, "INSERT INTO entries VALUES (?, ?)", -1, &insert, nil) == SQLITE_OK,
              sqlite3_prepare_v2(database, takeFirst, -1, &pop, nil) == SQLITE_OK else {
            throw CocoaError(.fileWriteUnknown)
        }
    }

    deinit {
        sqlite3_finalize(insert)
        sqlite3_finalize(pop)
        sqlite3_close(database)
    }

    func add(_ url: URL, folder: Bool) throws {
        try url.path.withCString { path in
            defer {
                sqlite3_reset(insert)
                sqlite3_clear_bindings(insert)
            }
            guard sqlite3_bind_int(insert, 1, folder ? 1 : 0) == SQLITE_OK,
                  sqlite3_bind_text(insert, 2, path, -1, nil) == SQLITE_OK,
                  sqlite3_step(insert) == SQLITE_DONE else { throw CocoaError(.fileWriteUnknown) }
        }
    }

    func takeFirst() throws -> (url: URL, folder: Bool)? {
        defer { sqlite3_reset(pop) }
        let result = sqlite3_step(pop)
        if result == SQLITE_DONE { return nil }
        guard result == SQLITE_ROW, let path = sqlite3_column_text(pop, 0) else { throw CocoaError(.fileReadUnknown) }
        let folder = sqlite3_column_int(pop, 1) != 0
        return (URL(filePath: String(cString: path), directoryHint: folder ? .isDirectory : .notDirectory), folder)
    }
}

actor VideoDirectory {
    private let root: URL
    private var queue: DirectoryQueue?
    private static let extensions = Set(LocalPlaylist.videoTypes.flatMap { $0.tags[.filenameExtension] ?? [] })

    init(root: URL) { self.root = root }

    func nextPage() throws -> (files: [URL], more: Bool, skipped: Bool) {
        let queue = try self.queue ?? DirectoryQueue()
        if self.queue == nil { try queue.add(root, folder: true) }
        self.queue = queue
        var files: [URL] = []
        var skipped = false
        while files.count < 100 {
            try Task.checkCancellation()
            guard let entry = try queue.takeFirst() else { return (files, false, skipped) }
            if entry.folder {
                if try !scan(entry.url, into: queue) { skipped = true }
            } else {
                files.append(entry.url)
            }
        }
        return (files, true, skipped)
    }

    private func scan(_ folder: URL, into queue: DirectoryQueue) throws -> Bool {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isPackageKey, .isRegularFileKey, .isSymbolicLinkKey]
        var complete = true
        guard let entries = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: Array(keys),
                options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants], errorHandler: { _, _ in
                    complete = false
                    return true
                }) else { return false }
        while true {
            try Task.checkCancellation()
            guard let file = autoreleasepool(invoking: { entries.nextObject() as? URL }) else { return complete }
            try autoreleasepool {
                guard let values = try? file.resourceValues(forKeys: keys) else { complete = false; return }
                if values.isSymbolicLink == true { return }
                if values.isDirectory == true && values.isPackage != true {
                    try queue.add(file, folder: true)
                } else if values.isRegularFile == true && Self.extensions.contains(file.pathExtension.lowercased()) {
                    try queue.add(file, folder: false)
                }
            }
        }
    }
}
