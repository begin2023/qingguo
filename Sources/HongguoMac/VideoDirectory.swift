import Foundation

actor VideoDirectory {
    struct Scan: Sendable {
        let files: [LocalVideo]
        let skipped: Bool
    }

    private let root: URL
    private static let extensions = Set(LocalPlaylist.videoTypes.flatMap { $0.tags[.filenameExtension] ?? [] })

    init(root: URL) { self.root = root }

    func scanAll() throws -> Scan {
        let keys: Set<URLResourceKey> = [
            .isDirectoryKey, .isPackageKey, .isRegularFileKey, .isSymbolicLinkKey,
            .fileSizeKey, .contentModificationDateKey
        ]
        var complete = true
        guard let entries = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles],
            errorHandler: { _, _ in
                complete = false
                return true
            }
        ) else { return Scan(files: [], skipped: true) }

        var files: [LocalVideo] = []
        var seen = Set<String>()
        while let file = autoreleasepool(invoking: { entries.nextObject() as? URL }) {
            try Task.checkCancellation()
            guard let values = try? file.resourceValues(forKeys: keys) else {
                complete = false
                continue
            }
            if values.isSymbolicLink == true {
                if values.isDirectory == true { entries.skipDescendants() }
                continue
            }
            if values.isDirectory == true {
                if values.isPackage == true { entries.skipDescendants() }
                continue
            }
            guard values.isRegularFile == true,
                  Self.extensions.contains(file.pathExtension.lowercased()) else { continue }
            let path = file.standardizedFileURL.path
            guard seen.insert(path).inserted else { continue }
            let identity: LocalFileIdentity
            if let size = values.fileSize, let modified = values.contentModificationDate {
                identity = LocalFileIdentity(size: Int64(size), modifiedAt: modified.timeIntervalSince1970)
            } else if let saved = LocalFileIdentity.read(file) {
                identity = saved
            } else {
                complete = false
                continue
            }
            files.append(LocalVideo(url: file, identity: identity))
        }
        files.sort { $0.url.path.localizedStandardCompare($1.url.path) == .orderedAscending }
        return Scan(files: files, skipped: !complete)
    }
}
