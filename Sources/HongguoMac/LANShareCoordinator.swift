import Foundation

@MainActor
final class LANShareCoordinator {
    private let handler: LANServerRequestHandler
    private let server: LANServer
    private weak var playlist: LocalPlaylist?
    private weak var library: Library?
    private var isApplyingRemoteProgress = false
    private var sharingActivity: NSObjectProtocol?
    private(set) var isRunning = false

    convenience init(deviceName: String = Host.current().localizedName ?? "轻果 Mac") {
        self.init(handler: LANServerRequestHandler(deviceName: deviceName, requiresApproval: false))
    }

    init(handler: LANServerRequestHandler) {
        self.handler = handler
        server = LANServer(handler: handler)
    }

    func backend() -> LANShareBackend {
        LANShareBackend(
            start: { [weak self] roots in
                guard let self else { throw CancellationError() }
                self.handler.replaceRoots(roots)
                if !self.isRunning {
                    do {
                        try self.server.start()
                        _ = try await self.server.waitUntilReady()
                    } catch {
                        self.server.stop()
                        throw error
                    }
                    self.isRunning = true
                    self.sharingActivity = ProcessInfo.processInfo.beginActivity(
                        options: [.userInitiated, .idleSystemSleepDisabled],
                        reason: "轻果正在局域网共享视频"
                    )
                }
                return self.snapshot()
            },
            stop: { [weak self] in
                guard let self else { return }
                self.server.stop()
                self.isRunning = false
                if let activity = self.sharingActivity {
                    ProcessInfo.processInfo.endActivity(activity)
                    self.sharingActivity = nil
                }
            },
            snapshot: { [weak self] in
                self?.snapshot() ?? .stopped
            },
            rotatePairing: { [weak self] in
                self?.snapshot() ?? .stopped
            },
            revoke: { [weak self] id in
                guard let self else { throw CancellationError() }
                self.handler.revokeDevice(id: id)
                self.server.disconnect(deviceID: id)
                return self.snapshot()
            },
            approve: { [weak self] id in
                guard let self else { throw CancellationError() }
                guard self.handler.approvePending(id: id) != nil else {
                    throw CancellationError()
                }
                return self.snapshot()
            },
            reject: { [weak self] id in
                guard let self else { throw CancellationError() }
                self.handler.rejectPending(id: id)
                return self.snapshot()
            },
            updateRoots: { [weak self] roots in
                self?.handler.replaceRoots(roots)
            }
        )
    }

    func bind(library: Library, playlist: LocalPlaylist) {
        let playlistChanged = self.playlist !== playlist
        let libraryChanged = self.library !== library
        self.playlist = playlist
        self.library = library
        if playlistChanged {
            handler.setProgressDidChange { [weak self] mediaID, progress in
                Task { @MainActor [weak self] in
                    self?.applyRemoteProgress(mediaID: mediaID, progress: progress)
                }
            }
            handler.setMediaDidDelete { [weak self] mediaID, url in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.server.disconnect(mediaID: mediaID)
                    self.playlist?.removeDeletedFile(at: url)
                }
            }
            playlist.progressDidChange = { [weak self] url, progress in
                self?.pushLocalProgress(url: url, progress: progress)
            }
            for remote in handler.progressRecords where remote.updatedBy != "mac" {
                applyRemoteProgress(mediaID: remote.mediaID, progress: remote)
            }
            for (url, progress) in playlist.progressEntries() {
                pushLocalProgress(url: url, progress: progress)
            }
        }
        if libraryChanged {
            handler.setLibraryDidChange { [weak self] snapshot in
                Task { @MainActor [weak self] in
                    self?.applyRemoteLibrary(snapshot)
                }
            }
            library.syncDidChange = { [weak self] in
                self?.pushLibrary()
            }
            _ = handler.mergeLibrary(library.syncSnapshot)
        }
    }

    func deleteLocalFile(_ video: LocalVideo, from playlist: LocalPlaylist) throws {
        let canonical = video.url.resolvingSymlinksInPath().standardizedFileURL
        let mediaID = handler.fileMediaID(for: canonical)
        try playlist.deletePermanently(video)
        guard let mediaID else { return }
        handler.didDeleteMediaLocally(mediaID: mediaID, url: canonical)
        server.disconnect(mediaID: mediaID)
    }

    func stop() {
        server.stop()
        isRunning = false
        if let activity = sharingActivity {
            ProcessInfo.processInfo.endActivity(activity)
            sharingActivity = nil
        }
    }

    private func snapshot() -> LANShareSnapshot {
        let devices = handler.pairedDevices.map {
            LANShareDevice(id: $0.id, name: $0.name, pairedAt: $0.pairedAt)
        }
        return LANShareSnapshot(
            isRunning: isRunning,
            pairing: nil,
            devices: devices,
            pending: [],
            sharedMediaCount: handler.sharedMediaCount
        )
    }

    private func pushLibrary() {
        guard let library else { return }
        _ = handler.mergeLibrary(library.syncSnapshot)
    }

    private func applyRemoteLibrary(_ snapshot: LibrarySyncSnapshot) {
        library?.applyRemoteSync(snapshot)
    }

    private func pushLocalProgress(url: URL, progress: LocalVideoProgress) {
        guard !isApplyingRemoteProgress, let mediaID = handler.mediaID(for: url) else { return }
        if let current = handler.progressRecords.first(where: { $0.mediaID == mediaID }),
           current.updatedBy != "mac", current.updatedAt >= progress.updatedAt {
            return
        }
        _ = handler.upsertLocalProgress(
            mediaID: mediaID,
            seconds: progress.seconds,
            duration: progress.duration,
            completed: progress.completed,
            now: progress.updatedAt
        )
    }

    private func applyRemoteProgress(mediaID: String, progress: LANServerProgress) {
        guard let playlist, let url = handler.mediaURL(forMediaID: mediaID) else { return }
        guard progress.updatedBy != "mac" else { return }
        if let local = playlist.progress(for: url), local.updatedAt > progress.updatedAt { return }
        isApplyingRemoteProgress = true
        defer { isApplyingRemoteProgress = false }
        playlist.record(
            url,
            seconds: progress.seconds,
            duration: progress.duration,
            completed: progress.completed,
            updatedAt: progress.updatedAt
        )
    }
}
