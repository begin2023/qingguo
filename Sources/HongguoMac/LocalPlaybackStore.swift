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
    var lastPlayedPath: String? = nil
}

struct LocalPlaybackState: Codable {
    var version = 2
    var playlist: LocalPlaylistSnapshot?
    var progress: [String: LocalVideoProgress] = [:]
    var lastPlayedPath: String?

    init(playlist: LocalPlaylistSnapshot? = nil, progress: [String: LocalVideoProgress] = [:],
         lastPlayedPath: String? = nil) {
        self.playlist = playlist
        self.progress = progress
        self.lastPlayedPath = lastPlayedPath
    }

    enum CodingKeys: String, CodingKey {
        case version, playlist, progress, lastPlayedPath
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decodeIfPresent(Int.self, forKey: .version) ?? 1
        playlist = try container.decodeIfPresent(LocalPlaylistSnapshot.self, forKey: .playlist)
        progress = try container.decodeIfPresent([String: LocalVideoProgress].self, forKey: .progress) ?? [:]
        lastPlayedPath = try container.decodeIfPresent(String.self, forKey: .lastPlayedPath)
    }
}

struct LocalPlaybackStore {
    let url: URL
    let playlistURL: URL

    init(directory: URL) {
        url = directory.appending(path: "local-playback.json")
        playlistURL = directory.appending(path: "local-playlist.json")
    }

    init(fileManager: FileManager = .default) {
        let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL.homeDirectory.appending(path: "Library/Application Support", directoryHint: .isDirectory)
        self.init(directory: base.appending(path: "果果", directoryHint: .isDirectory))
    }

    func load() -> LocalPlaybackState {
        let playback = read(LocalPlaybackState.self, from: url) ?? LocalPlaybackState()
        let index = read(LocalPlaylistSnapshot.self, from: playlistURL)
        let playlist = index ?? playback.playlist
        let lastPlayed = playback.lastPlayedPath ?? playlist?.lastPlayedPath ?? playback.playlist?.lastPlayedPath
        if let legacy = playback.playlist {
            if index == nil { savePlaylist(legacy) }
            savePlayback(LocalPlaybackState(progress: playback.progress, lastPlayedPath: lastPlayed))
        }
        return LocalPlaybackState(
            playlist: playlist,
            progress: playback.progress,
            lastPlayedPath: lastPlayed
        )
    }

    func savePlayback(_ state: LocalPlaybackState) {
        write(LocalPlaybackState(progress: state.progress, lastPlayedPath: state.lastPlayedPath), to: url)
    }

    func savePlaylist(_ snapshot: LocalPlaylistSnapshot?) {
        guard let snapshot else {
            do { try FileManager.default.removeItem(at: playlistURL) }
            catch CocoaError.fileNoSuchFile { }
            catch { Diagnostics.record("local.playlist.remove.failed", error: error) }
            return
        }
        write(LocalPlaylistSnapshot(folderPath: snapshot.folderPath, filePaths: snapshot.filePaths), to: playlistURL)
    }

    private func read<Value: Decodable>(_ type: Value.Type, from url: URL) -> Value? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            let recovery = url.deletingPathExtension().appendingPathExtension("recovery.json")
            if !FileManager.default.fileExists(atPath: recovery.path) {
                try? data.write(to: recovery, options: .atomic)
            }
            Diagnostics.record("local.state.decode.failed", ["file": url.lastPathComponent], error: error)
            return nil
        }
    }

    private func write<Value: Encodable>(_ value: Value, to url: URL) {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(value)
            try data.write(to: url, options: .atomic)
        } catch {
            Diagnostics.record("local.state.save.failed", ["file": url.lastPathComponent], error: error)
        }
    }
}

struct LocalFileIdentity: Equatable, Sendable {
    let size: Int64
    let modifiedAt: TimeInterval

    static func read(_ url: URL) -> LocalFileIdentity? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              attributes[.type] as? FileAttributeType == .typeRegular else { return nil }
        return LocalFileIdentity(size: (attributes[.size] as? NSNumber)?.int64Value ?? 0,
                                 modifiedAt: (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)
    }
}

struct LocalVideo: Identifiable, Equatable, Sendable {
    let url: URL
    let identity: LocalFileIdentity

    var id: String { url.standardizedFileURL.path }
    var thumbnailID: String {
        "v2|\(id)|\(identity.size)|\(Int64((identity.modifiedAt * 1000).rounded()))"
    }
}
