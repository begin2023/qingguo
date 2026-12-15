import Foundation

struct LocalVideoProgress: Codable, Equatable, Sendable {
    let path: String
    let size: Int64
    let modifiedAt: TimeInterval
    var seconds: Double
    var duration: Double
    var completed: Bool
    var updatedAt: Date
}

struct LocalPlaylistSnapshot: Codable, Equatable, Sendable {
    var folderPath: String?
    var filePaths: [String]
    var lastPlayedPath: String?
}

struct LocalPlaybackState: Codable {
    var version = 1
    var playlist: LocalPlaylistSnapshot?
    var progress: [String: LocalVideoProgress] = [:]

    init(playlist: LocalPlaylistSnapshot? = nil, progress: [String: LocalVideoProgress] = [:]) {
        self.playlist = playlist
        self.progress = progress
    }

    enum CodingKeys: String, CodingKey {
        case version, playlist, progress
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decodeIfPresent(Int.self, forKey: .version) ?? 1
        playlist = try container.decodeIfPresent(LocalPlaylistSnapshot.self, forKey: .playlist)
        progress = try container.decodeIfPresent([String: LocalVideoProgress].self, forKey: .progress) ?? [:]
    }
}

struct LocalPlaybackStore {
    let url: URL

    init(fileManager: FileManager = .default) {
        let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL.homeDirectory.appending(path: "Library/Application Support", directoryHint: .isDirectory)
        url = base.appending(path: "果果", directoryHint: .isDirectory).appending(path: "local-playback.json")
    }

    func load() -> LocalPlaybackState {
        guard let data = try? Data(contentsOf: url) else { return LocalPlaybackState() }
        do {
            return try JSONDecoder().decode(LocalPlaybackState.self, from: data)
        } catch {
            let recovery = url.deletingPathExtension().appendingPathExtension("recovery.json")
            if !FileManager.default.fileExists(atPath: recovery.path) {
                try? data.write(to: recovery, options: .atomic)
            }
            Diagnostics.record("local.state.decode.failed", error: error)
            return LocalPlaybackState()
        }
    }

    func save(_ state: LocalPlaybackState) {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(state)
            try data.write(to: url, options: .atomic)
        } catch {
            Diagnostics.record("local.state.save.failed", error: error)
        }
    }
}

struct LocalFileIdentity: Equatable {
    let size: Int64
    let modifiedAt: TimeInterval

    static func read(_ url: URL) -> LocalFileIdentity? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              attributes[.type] as? FileAttributeType == .typeRegular else { return nil }
        return LocalFileIdentity(size: (attributes[.size] as? NSNumber)?.int64Value ?? 0,
                                 modifiedAt: (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)
    }
}
